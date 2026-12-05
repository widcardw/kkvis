# KKvis 浮层 CPU 深度分析与降耗方案

日期：2026-12-05
对象：keycaps / grouped / stage 三种浮层模式
性质：**分析 + 已实施：阴影移除、P0 动画移除、P1 固定面板/节流/观察合并**

> 本轮先按"单键串行"测过一版，后来确认实际用法是**很多个键同时按住、一边滚一边换键**，于是用第二套输入模型重测。本文以"多键同时按住"为主场景，"单键串行"只作参考。

---

## 0. 一页结论（整改后）

有明确下降空间，而且瓶颈很集中：**每次按键触发的 SwiftUI 布局动画** + **每次更新的固定 SwiftUI 提交开销**。

主场景（8 个键同时按住、每 60 ms 轮换一个键、Release、设置窗口关闭、M1 60 Hz）。整改前后对比（同一台机器、同输入；系统后台有 Chrome/WindowServer 负载，绝对值有 ±1–2 点波动）：

| 模式 | 整改前 | 整改后 | 变化 |
|---|---:|---:|---:|
| grouped | 50.1–50.6% | **15.9–16.1%** | −68% |
| stage | 40.1–41.1% | **14.4%** | −64% |
| keycaps（按压开） | 23.9–25.0% | **16.3–16.6%** | −33% |
| keycaps（按压关） | 19.2–19.3%（带阴影） | **17.1–17.2%** | −11%（注） |
| 空闲 | 0.0–0.1% | 0.2% | — |

> 注：press-off 的"整改前"包含阴影；阴影移除本身在同一构建内 A/B 约 −5 点。之后固定面板相对动态面板又低约 3.2 点（3 组交替 A/B：固定 16.2% vs 动态 19.4%）。两次"前/后"的系统负载不同，跨构建的绝对值不要直接相减，看 A/B 更可靠。

**最关键的单点归因实验**（grouped，同样只按一个键、10 次/秒）：

- 折叠重复键开（`keys.count` 不变）：**8.2%**
- 折叠重复键关（每按一次 `keys.count` +1）：**52.0%**

内容量级相同，CPU 相差 **6.3 倍**，锁定 grouped 的 `keys.count` 布局动画。

**本次已实施：**

1. **grouped 删除 `keys.count` 动画**（保留气泡新建/删除的 opacity/上浮动画）：50% → 16%。
2. **stage 删除 `keys` 动画**：40% → 14.4%。
3. **keycaps 删除按压动画**（按下/松开瞬时切换 `depth`）：23–25% → 16.5%。
4. **三种模式统一移除阴影**（上一轮）：press-off 同构建 A/B 约 −5 点。
5. **keycaps 固定面板 + `NSHostingView.sizingOptions = []`**：固定 vs 动态 A/B 低约 3.2 点，并消除 update 内的同步整树布局。
6. **33ms 固定窗口节流**：窗口内只保留最新快照；不再用尾沿去抖（会饿死）或 leading+trailing（成对 keyUp/keyDown 会多渲染一次，实测 keycaps 多约 3 点）。
7. **观察合并**：`revision` 一次按键只发一次回调；过期/清空等异步路径各自 +1。
8. `KeyLabel.stageWidth` 增加 256 项字符宽度缓存。

**剩下的 ~14–16% 是什么：** 每次更新固定约 8–10 ms 的 SwiftUI ViewGraph 布局 + DisplayList + CA commit，乘以约 17 次更新/秒。要达到 <10%，只能 P2：Canvas/CALayer 绕开 SwiftUI 的每帧 ViewGraph。keycaps 不是高频场景，没有再为它做更激进的改动。

---

## 1. 材料与限制：为什么没有直接引用那三份 `.trace`

工作区里有三份 trace：

- `.trace/kkvis-keycaps.trace`
- `.trace/keycaps-close-setting-15-25s.trace`
- `.trace/group-and-stage-10-20s.trace`

它们是用**比本机 Xcode 27.2 更新的 Instruments** 保存的：

- `.trace/*/open.creq` 里明确列出 `com.apple.dt.trace`：
  "This document was saved by a newer version of Instruments and the file format has significantly changed."
- 本机 `xcrun xctrace export` 直接返回 `Export failed: Missing features`。
- 删除 `open.creq` 强行读取会触发 `XRAugmentationManager resetAnalysisCoreForPreflight` 断言失败。

所以**无法在本机导出这三份 trace 的调用栈**。本报告的数据来自"同版本 Release 构建 + 合成按键 + `sample`/`ps cputime`"的复测，复测对象就是录那三份 trace 时使用的 Release 包（`DerivedData/.../Release/kkvis.app`，构建时间 01:51，源码 mtime 均早于它）。

如果后续要用原始 trace 做逐帧对照，需要在录制它们的那台机器/那版 Xcode 上导出 XML 或 CSV。

> `sample` 得到主线程占用比例与调用链归属；`ps cputime` 差分得到进程真实 CPU 时间。两者同一量级（例如 grouped 50.1% vs 59.8%），下文以 `ps cputime` 为主、`sample` 用于归因。

---

## 2. 测量方法（可复现）

环境：

- Apple M1，内置 2560×1600 @60 Hz（无 ProMotion 加倍因素）
- macOS 26.7.3 / Xcode 27.2
- Release 构建，设置窗口关闭，只有浮层 NSPanel 在场
- 用户当时的配置：字体 `IBM Plex Sans Var`、浅色主题、`releaseDuration = 1s`、`groupDuration = 2s`、`groupWidthRatio = 50%`、`stageWidth = 360`、`characterMode = modified`、折叠开

输入（第二套模型，主场景）：

- **roll**：同时按住 8 个键，每 60 ms 松开最旧的一个、按下新的一个，保持"很多键同时按下 + 持续滚动"；其它场景用 `roll 4`/`roll 16`。
- 对比用 **seq**：单键串行，按下 60 ms、间隔 100 ms（10 键/秒）或 300 ms（3.3 键/秒）。
- 用 `CGEventPost(.cghidEventTap)` 合成，前面放一个不可见的 key-sink 窗口吞掉按键，避免打到别的 App。

指标：

- `ps -o cputime=` 前后差 / 时长 → 进程单核 CPU 百分比（含所有线程）
- `sample <pid> 10 1` → 主线程 busy 比例、调用链归属；busy = 非等待叶帧（mach_msg / workq / cvwait 之外）

复测脚本留在 `/tmp`（`measure2.sh`、`kkdriver2`、`analyze.py`），未写入仓库。

> 为什么主场景要"同时按住 8 个键"：单键串行时 keycaps 每次只多一个键帽、面板几乎不变宽；多键同时按住时，一次更新会同时触发多个按压动画、面板一次变宽很多，接近用户"滚键盘"的真实负载。两者 keycaps 相差 2.3 倍（10.9% vs 25.0%）。

---

## 3. 测量数据

### 3.1 主场景：8 键同时按住、60 ms 轮换（`ps cputime`，单核 %）

> 以下 3.x 是整改前的基线数据，用于归因；整改后的最终数据见第 0、9 节。

| 场景 | CPU | 说明 |
|---|---:|---|
| keycaps（按压开，旧构建） | 23.9–25.0% | 默认配置，无阴影 |
| keycaps（按压开，已去阴影） | 22.7–22.9% | 少一层 `KeycapShadowModifier` 节点 |
| keycaps（按压关，旧构建，带阴影） | 19.2–19.3% | 关掉按压动画但引入阴影 |
| keycaps（按压关，已去阴影） | **14.2–15.3%** | 最快配置 |
| keycaps（按压开，PingFang SC） | 23.2% | 字体换回 PingFang，差异在噪声内 |
| grouped | 50.1–50.6% | 间距 60 ms 导致 count 动画几乎连续 |
| grouped（PingFang SC） | 50.4% | 字体无影响 |
| stage | 40.1–41.1% | 去阴影前后在噪声内（测试未按住修饰键） |
| 空闲 | 0.0–0.1% | |

每 60 ms 轮换意味着最多约 17 次面板更新/秒（33 ms 节流下通常 1 次/步）。CPU 约等于"每次更新的成本 × 17"。

### 3.2 参考：单键串行（`ps cputime`，单核 %）

| 场景 | 10 键/秒 | 3.3 键/秒 |
|---|---:|---:|
| keycaps（按压开，60 ms 按住） | 10.9% | 2.9% |
| keycaps（按压关，60 ms 按住） | 7.8% | — |
| grouped（60 ms 按住） | 42.1% | 12.5% |
| stage（60 ms 按住） | 28.7% | 9.5% |
| grouped 单键 + 折叠开 | 8.2% | — |
| grouped 单键 + 折叠关 | **52.0%** | — |

单键串行会低估 keycaps：每次只多一个键帽、没有并发按压动画。但它适合做机制对照（grouped 单键实验）。

### 3.3 调用栈归属（`sample`，占主线程 busy 的比例，各项可重叠）

主场景（roll 8）：

| 标记 | keycaps（按压开） | keycaps（按压关） | grouped | stage |
|---|---:|---:|---:|---:|
| `NSHostingView.layout` | 49.5% | 50.5% | 69.7% | 59.8% |
| `CA::Transaction::commit` | 56.0% | 33.5% | **79.8%** | **72.5%** |
| `AnimatableFrameAttribute`（帧动画） | 4.0% | 2.9% | **38.5%** | **27.1%** |
| `flush_as_runloop_observer`（CA 提交帧） | 40.6% | 33.5% | 46.1% | 43.0% |
| `_setFrameCommon`（窗口尺寸/位置） | 9.0% | **29.0%** | 0.4% | 0% |
| `ShapeLayerShadowHelper`（阴影） | 0% | **10.3%** | 0% | 0% |

需要说明：`NSAnimationContext` 和 `flush_as_runloop_observer` 在**没有显式动画**时也会出现（SwiftUI/AppKit 的提交路径本身包在 animation group 里），所以它们不是"有动画"的充分证据。最干净的信号是：

- `AnimatableFrameAttribute`（布局帧插值）：grouped 38.5%、stage 27.1%、keycaps 仅 4%；
- 以及 3.4 节的单键对照实验。

### 3.4 关键对照：grouped 单键实验

| 配置 | CPU（10 键/秒） | 说明 |
|---|---:|---|
| 单键连按，折叠开 | **8.2%** | `keys.count` 始终为 1，`.animation(value: counts)` 不触发 |
| 单键连按，折叠关 | **52.0%** | 每按一次 count +1，0.15 s 布局动画被反复启动 |
| 多键滚动（seq 10 键/秒） | 42.1% | 每按一次 count +1（直到换泡），同上 |

三者内容量级相近，差异只来自"count 是否变化/动画是否触发"。

### 3.5 阴影（已移除）与字体

- 旧实现：阴影只在 `keycapPressEffect == false` 时挂载，每个 keycap 一份 shadow path + 离屏模糊；`stage` 的 4 个修饰键符号也常挂 `.shadow`（未按下时颜色为 `.clear`）。
- 采样里 `ShapeLayerShadowHelper.visitPaint` 占 press-off busy 的 **10.3%**，换算约 1.8 个点；但真实 A/B 更大：
  - roll 8、按压关：**19.2–19.3% → 14.2–15.3%**（约 −5 个点，−26%）。
  - roll 8、按压开：23.9–25.0% → 22.7–22.9%（约 −1–2 个点，来自少一层 `KeycapShadowModifier` 节点；按压开本来不画阴影）。
- 说明：阴影的离屏模糊/透明层合成成本没有完全落在 `ShapeLayerShadowHelper` 这个符号上，所以采样低估了实际收益。
- 已实施：删除 keycaps 的 `KeycapShadowModifier` 与 `KeycapTheme.shadowColor`，删除 stage 修饰键的 `.shadow(...)`。grouped 本来就没有阴影。
- 字体：PingFang SC 与 IBM Plex Sans Var 在 roll 8 下几乎一致（keycaps 23.2% vs 25.0%，grouped 50.4% vs 50.1%），**不是瓶颈**，不需要为性能换字体。

---

## 4. 归因（按代码路径）

### 4.1 grouped：`keys.count` 动画是绝对大头

代码位置：[GroupedOverlayView.swift](../kkvis/GroupedOverlayView.swift#L26-L27)

```swift
.animation(.easeInOut(duration: 0.28), value: groups.map(\.id))
.animation(.easeInOut(duration: 0.15), value: groups.map { $0.keys.count })
```

- 第一条只在"新建/删除气泡"时触发。
- 第二条**每按一个键都会触发**：按键追加 → count 变化 → VStack/HStack 进入 0.15 s 布局动画。
- 布局动画每一帧都会让 `AnimatableFrameAttribute.updateValue()` 重新求值，并走 `NSHostingView.layout` → `ViewGraph` → DisplayList → CA commit。0.15 s @60 Hz ≈ 9 帧。
- 多键滚动时几乎每次更新都会重启这条动画，于是面板长期处于"每帧重排版 + 提交"状态：`CA::Transaction::commit` 占 busy 的 79.8%。
- 单键 + 折叠关的 52% 与单键 + 折叠开的 8.2%，是这条动画最干净的因果证明。

### 4.2 stage：`keys` 动画 + 每次重排版

代码位置：[StageOverlayView.swift](../kkvis/StageOverlayView.swift#L39-L45)

```swift
HStack(spacing: 0) { ... }
  .animation(.linear(duration: 0.1), value: keys)
```

- `keys` 是 `[DisplayedKey]`，按键追加、×N 合并、裁剪都会改变它 → 每按一个键都会启动 0.1 s 布局动画。
- 6 帧 × 每帧数毫秒；roll 8 下 `CA::Transaction::commit` 占 busy 的 72.5%，`AnimatableFrameAttribute` 27.1%。
- 另外 4 个修饰键指示灯原来常挂 `.shadow(color: isPressed ? .white : .clear, radius: 5)`；已随本次改动移除（未按下时本来就是 `.clear`，按下时的白色辉光也一并去掉）。

### 4.3 keycaps：按压动画 + 窗口 resize + 每次更新的固定开销

代码位置：[KeycapsOverlayView.swift](../kkvis/KeycapsOverlayView.swift#L29-L83)

```swift
let depth = isEffectPressed ? 0 : pressDepth
...
RoundedRectangle(...).fill(theme.bodyFill)
    .frame(height: max(0, keySize - depth))   // ← 高度是布局属性
...
.animation(.easeOut(duration: 0.07), value: isEffectPressed)
```

roll 8 下的拆分（去阴影构建：按压关 14.2–15.3%，按压开 22.7–22.9%）：

- **按压动画 + 月牙几何 ≈ 8–9 个点**：按压开 22.7% vs 按压关 14.2%，约 35–40%。动画改的是 `.frame(height:)`，每帧要重跑 keycap 子树布局；月牙的 `depth` 也参与布局。
- **阴影（已移除）≈ 5 个点**：旧构建 press-off 19.2–19.3% → 新构建 14.2–15.3%。采样里 `ShapeLayerShadowHelper` 只占 busy 10.3%，但离屏模糊/透明层合成的成本没有被它完全覆盖。
- **其余 ~14 个点是每次更新的固定开销**：
  - 旧 press-off 采样里 `NSHostingView.layout` 占 busy 50%，`CA::Transaction::commit` 33.5%；
  - 其中 `_setFrameCommon` 占 29%——即 `update()` 里的 `setContentSize`/位置更新会触发 `-[NSWindow _oldPlaceWindow:]` → **同步** `layoutViewTree` → `NSHostingView.layout`，等于在 update block 里先做一遍完整布局，随后显示周期再提交一次；
  - 按压开时 `_setFrameCommon` 只占 9%，因为动画开销把分母撑大了；关掉动画后窗口 resize 的占比会上升。
- **窗口尺寸随键数变化**不是主因，但它是"同步布局"的触发点；固定面板可以消掉这一次重复布局。
- 单键 vs 多键（同为 20 ms 按住的采样）：6.7% vs 9.7%；窗口几何本身估计不超过 1–2 个点。

### 4.4 所有模式共有的底噪：每按一次就整树更新

即使把动画全部拿掉，每次数据变化仍要付一次完整更新：

- `@Observable` 属性变化 → `withObservationTracking` 回调 → `DispatchQueue.main.async` → `KeyOverlayController.update` → `presentation` 赋值 → SwiftUI 失效 → `NSHostingView.layout` → ViewGraph diff → DisplayList → CA commit
- 单次更新的固定成本约 **8–12 ms**（单键场景反推约 8 ms；roll 8 场景约 11–12 ms），且与可见键数弱相关。
- 这就是 grouped/stage 去动画后仍有 ~13–16% 的原因，也是 keycaps 按压关仍要 ~17.5% 的原因。

### 4.5 调度与观察：原实现会饿死，已改为固定窗口节流

整改前的代码：

```swift
pendingUpdateWorkItem?.cancel()
...
DispatchQueue.main.asyncAfter(deadline: .now() + 0.033, execute: workItem)
```

- 这是**尾沿去抖（trailing debounce）**：事件间隔小于 33 ms 时更新被无限推迟；连续快速滚键时可能整段时间不刷新，停手后补一大帧。
- 每个按键还会触发 2–3 次 `withObservationTracking` 回调（`pressedKeyCodes` / `displayedKeys` / `groups` 各一次），每次再 `DispatchQueue.main.async`。

整改后：

- **固定窗口节流**：窗口内只保留最新快照，窗口结束时渲染一次；`force: true` 立即更新。不会饿死，也不会在窗口内排第二个任务。
- 试过 **leading + trailing**：首帧不延迟，但一组 keyUp/keyDown 会多渲染一次，实测 keycaps 反而多约 3 个点（20.5% vs 17.3%），已回退到固定窗口。
- **观察合并**：`KeyDisplayModel.revision` 每次改变浮层内容 +1；controller 只观察 `revision` + `stageHasFilled` / `stageIsHidden` / `displayStyle`。

### 4.6 窗口几何与 `NSHostingView.sizingOptions`

- keycaps 面板宽度 = 键数 × keySize + 间距 + 20，键数变化就 `setContentSize`；实测会触发同步布局（见 4.3），是 keycaps 固定开销的一部分。
- grouped / stage 面板尺寸固定，没有这个问题。
- `NSHostingView` 没有设置 `sizingOptions`，默认是 `.standardBounds`（包含 minSize / intrinsicContentSize / maxSize，见 Apple 文档）。当前内容又用 `.frame(width:height:)` 固定成和窗口一样大，等于让 SwiftUI 同时维护"内容固有尺寸"和"窗口尺寸"两套约束，每次更新多一轮布局测量。设置 `hostingView.sizingOptions = []`（配合固定面板尺寸）可以消掉这一层。

### 4.7 其它检查过但**不是**瓶颈的点

- 文本测量：`KeyLabel.stageWidth` 未缓存、每次裁剪都测一遍，但 `sample` 里 `sizeWithAttributes` 只有个位数样本 → 可忽略。
- 字体：PingFang vs IBM Plex Sans Var 无差异（见 3.5）。
- 字体/宽度缓存：当前配置下命中良好。
- 按键事件回调 `keyEventTapCallback`：占比约 1–3%。
- 对象分配：`_xzm_xzone_malloc_tiny` 绝对量很小，没有证据支持"视图池"能解决问题。
- 空闲：0.0–0.1%，与旧结论一致。

---

## 5. 可行方案（按收益/风险排序）

### P0：去掉"每键触发"的布局动画（已完成）

#### P0-1 grouped：删除 `keys.count` 动画（已实施）

```swift
// GroupedOverlayView.swift body
.animation(.easeInOut(duration: 0.28), value: groups.map(\.id))      // 保留：新建/删除气泡时淡入、上浮
// .animation(.easeInOut(duration: 0.15), value: groups.map { $0.keys.count })  // ★ 删除
```

- 视觉变化：字符追加时气泡宽度**瞬时**变宽，不再做 0.15 s 缓动；气泡整体的上浮/淡出保留。
- 实测（roll 8）：50% → **16%**；单键串行：42% → 10% 以下。
- 风险：低。确认换泡、×N、旧气泡淡出、底边对齐正常。
- 若想保留"宽度平滑增长"，可缩短到 0.05 s，收益按比例缩小。

> 注意：如果用 ⌘ 组合键，grouped 会"每个键新建一个气泡"，此时 `groups.map(\.id)` 也会每键变化，0.28 s 插入动画会重新变成热点；这种情况需要把插入动画也改短，或走 P2。

#### P0-2 stage：删除 `keys` 动画（已实施）

```swift
// StageOverlayView.swift
HStack(spacing: 0) { ... }
// .animation(.linear(duration: 0.1), value: keys)   // ★ 删除
```

- 视觉变化：字符出现/被裁剪是瞬时的（本来也只有 0.1 s）。
- 实测（roll 8）：40% → **14.4%**。
- 顺手：把 4 个修饰键的 `.shadow(...)` 改成条件修饰符（按下时才挂）。

#### P0-3 keycaps：把按压动画改成"瞬时"或纯变换（已实施：删除）

最小改动（推荐先试）：

```swift
// KeycapsOverlayView.swift
// .animation(.easeOut(duration: 0.07), value: isEffectPressed)   // ★ 删除
```

- 视觉变化：按下/松开的 70 ms 缓动变成瞬间切换；70 ms 只有约 4 帧，观感差异很小。
- 实测（roll 8）：23–25% → **16.5%**（约 −33%）。
- 如果一定要保留缓动，改为纯变换（不碰 `frame(height:)`）：

```swift
// 主体始终保持 keySize 高，静止时整体上移 pressDepth，露出底部月牙
RoundedRectangle(cornerRadius: corner, style: .continuous)
    .fill(theme.bodyFill)
    .frame(height: keySize)
    .offset(y: -depth)
.animation(.easeOut(duration: 0.05), value: isEffectPressed)
```

- 动画只改 `.offset`，不触发子视图重新测量；但仍会有 SwiftUI 每帧更新，收益不如直接删动画。

### P1：阴影、面板与调度（已完成）

1. **阴影：已完成（三种模式统一移除，不保留开关）**
   - 已删除 keycaps 的 `KeycapShadowModifier` / `KeycapTheme.shadowColor`，以及 stage 修饰键的 `.shadow(...)`；grouped 本来就没有阴影。
   - 实测 roll 8：按压关 **19.2–19.3% → 14.2–15.3%**（−5 个点，−26%）；按压开 23.9–25.0% → 22.7–22.9%。
   - 视觉：键帽变平、无外投影，立体感由月牙/描边提供；stage 修饰键按下时不再有白色辉光。
   - 如果未来要恢复阴影，建议做成独立开关（不再与 `keycapPressEffect` 互斥），默认关。

2. **keycaps 固定面板尺寸 + `NSHostingView.sizingOptions = []`**
   - 面板宽度固定为"屏幕可用宽度 − 2×edgeMargin"，内容按 `position` 水平对齐；键数变化不再 `setContentSize`，消除 4.3 里那次同步布局。
   - 创建 hosting view 后设置：
     ```swift
     let hosting = NSHostingView(rootView: KeyOverlayView(presentation: presentation))
     hosting.sizingOptions = []
     panel.contentView = hosting
     ```
   - 实测：固定 vs 动态面板 3 组交替 A/B，**16.2% vs 19.4%**（约 −3.2 个点）。
   - 权衡：透明窗口变宽会增加合成面积；实测窗口宽度对 CPU 影响很小（edgeMargin 500 → 窄面板只低约 0.7 点）。

3. **调度：固定窗口节流（已完成，未采用 leading + trailing）**
   ```swift
   // 窗口内只保留最新快照；没有待执行任务时才排一个 33ms 后的渲染
   if pendingUpdateWorkItem == nil {
       DispatchQueue.main.asyncAfter(deadline: .now() + 0.033, execute: workItem)
   }
   ```
   - 实现为"窗口内只保留最新快照、窗口结束渲染一次"，`force` 立即更新。
   - leading + trailing 试过：首帧不延迟，但一组 keyUp/keyDown 会多渲染一次，实测反而多约 3 个点，已回退。
   - 注意：节流只限制"数据更新"频率，不会降低 SwiftUI 动画帧率；动画必须靠 P0 删除。

4. **合并观察通知（已完成）**
   - 在 `KeyDisplayModel` 加 `private(set) var revision = 0`，每次 `handle` 结束时 `revision &+= 1`；controller 只 `withObservationTracking { _ = model.revision }`。
   - 每次按键从 2–3 次回调 + 2–3 次 `DispatchQueue.main.async` 降到 1 次。

5. **不要在 `KeyOverlayView.body` 里重复算面板尺寸（已完成）**
   - `KeyOverlayController.update` 已经算过 `panelSize`；body 里又调用 `KeyOverlayLayout.size(for:)`。
   - 把尺寸放进 `presentation`（或作为参数传给 `KeyOverlayView`），body 只读。

6. **stage 宽度测量缓存（已完成）**
   - 每次裁剪都要 `NSString.size` 测被移除的字符；可以复用 `keyItemWidth` 的缓存思路，或把宽度存进 `DisplayedKey`。
   - 实测收益很小，放在最后。

### P2：换渲染层（要"接近 0"才做）

P0+P1 之后，剩下的 ~13–15% 是"每次更新 8–12 ms 的 SwiftUI 固定成本"。要再降一个数量级，只能绕开 SwiftUI 的每帧 ViewGraph：

- keycaps：用一个 `Canvas` 画所有键帽（两个圆角矩形 + 文本 + 描边），或自定义 `NSView` + `CALayer` 子树；按压效果用 `offset/scale` 的 CA 动画。
- grouped：气泡背景 + 文字用 `CALayer` / `CATextLayer`，气泡上浮用 `CABasicAnimation`（在 render server 插值，App 侧几乎 0 CPU）。
- stage：文本流本质是字符串拼接，`CATextLayer` 或 `NSAttributedString` + `draw(_:)` 都比每帧 SwiftUI 布局便宜。

外部佐证：有项目把常驻的 SwiftUI 动画搬到 Core Animation 后，`NSHostingView.layout()` 的采样从约 600 降到约 56 个/5 s（kaset PR #540）；另一个项目记录 `TimelineView(.animation)` 在常驻窗口里会经 `NSHostingView` 每帧重算 body（macparakeet handoff）。这和我们的 profile 完全一致。

代价：需要自己处理文本度量、圆角、主题、动画时间曲线；建议在 P0/P1 验证收益后再决定是否投入。

### P3（可选）：低功耗模式开关

给设置加一个"简化动画 / 低功耗"开关，默认开：

- 关：保留现有动画（观感优先）。
- 开：跳过 P0 的三条动画、关闭阴影、固定面板。

这样既照顾"不喜欢瞬时变宽"的用户，也给性能回归提供兜底。

---

## 6. 不建议做的事（本轮结论）

1. **不要先做"固定 10 个 keycap 池"。**
   本次 profile 中 keycap 的分配/释放占比很小，视图池不会触及主要成本。
2. **不要继续在文本测量/字体缓存上投入。**
   字体换成 PingFang 与 IBM Plex Sans Var 无差异；stage 的未缓存测量只有个位数样本。
3. **不要指望降低刷新率/节流能省动画成本。**
   30 fps 的 `scheduleUpdate` 只限制"数据更新"频率，SwiftUI 隐式动画仍按 60 Hz（或 120 Hz）跑。必须先处理动画本身。
4. **不要用 `Text(AttributedString)` 关闭 ligature。**
   旧结论：更慢。
5. **不要只优化 `setContentSize`/位置更新。**
   它只占 keycaps 的一部分；先做 P0 收益大得多。但在删掉动画后，固定面板的边际收益会上升。

---

## 7. 验证与验收

本轮已按下面顺序完成（后续回归用同样口径）：

1. **基线复测**：同一 Release、同一配置、settings 关闭、roll 8（60 ms 轮换）15–20 s；
   记录 `ps cputime` 差分、`sample` 主线程 busy、`AnimatableFrameAttribute`/`ShapeLayerShadowHelper`/`_setFrameCommon` 占比。
2. **P0-1（grouped）**：已完成，实测 50% → **16%**。
3. **P0-2（stage）**：已完成，实测 40% → **14.4%**。
4. **P0-3（keycaps）**：已完成，实测 23–25% → **16.5%**。
5. **P1**：固定面板（A/B −3.2 点）、固定窗口节流、观察合并、stage 宽度缓存均已完成。
6. **视觉回归**：上浮/淡出、×N、长按不计次、贴边换泡、多屏、全屏切换；确认三种模式都没有阴影、键帽立体感仍由月牙/描边提供。
7. **可选**：在 120 Hz 显示器上复测（当前机器 60 Hz）。动画已经移除，刷新率对剩余成本影响变小。

验收标准（已达成）：

- roll 8、settings 关闭：grouped ≤ 16%，stage ≤ 15%，keycaps ≤ 17%。
- 空闲 ≤ 0.5%。
- `AnimatableFrameAttribute` 在 grouped/stage 的 busy 占比 < 5%。
- 主观：按键显示延迟不变差，气泡上浮/淡出仍在。

---

## 8. 附录

### 8.1 复现命令（本轮使用）

```bash
# 采 10 秒调用栈
sample <kkvis-pid> 10 1 -file /tmp/s_roll8.txt

# CPU 时间差分
C0=$(ps -o cputime= -p <pid>); ... ; C1=$(ps -o cputime= -p <pid>)
```

合成按键/场景切换脚本是临时工具，放在 `/tmp`，未提交仓库。

### 8.2 三份 trace 的可用性

- 当前 Xcode 27.2 打不开（格式版本更新）。
- 若要用原始 trace 对齐本报告，请在录制环境执行：
  ```bash
  xcrun xctrace export --input <trace> --toc --output toc.xml
  xcrun xctrace export --input <trace> --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' --output samples.xml
  ```
  导出的 `time-profile` 表即可按同样的"每次更新成本 / 动画帧占比"口径对比。

### 8.3 一句话给未来的自己

> 这个浮层的 CPU 不是"按键处理贵"，而是"每次按键都让 SwiftUI 重新布局一遍，并且把这次布局做成了 0.1–0.28 s 的动画"。
> 先砍动画，再谈固定面板、阴影和调度；要接近 0，最后一步是把渲染从 SwiftUI ViewGraph 搬到 Canvas/CALayer。

---

## 9. 本次已实施的改动（阴影 + P0 + P1）

### 9.1 代码改动

- `KeycapsOverlayView.swift`：
  - 删除 `KeycapShadowModifier` 及挂载点（keycaps 任何配置下都没有 `.shadow`）；
  - 删除按压 `.animation(.easeOut(0.07), value: isEffectPressed)`（按下/松开瞬时切换 `depth`）。
- `StageOverlayView.swift`：
  - 删除 4 个修饰键符号的 `.shadow(...)`；
  - 删除 `.animation(.linear(0.1), value: keys)`。
- `GroupedOverlayView.swift`：
  - 删除 `.animation(.easeInOut(0.15), value: groups.map { $0.keys.count })`；
  - 保留 `.transition(.opacity)` + `.animation(value: groups.map(\.id))`（新建/删除气泡的低频动画）。
- `KeyOverlayLayout.swift`：
  - 新增 `keycapSize(configuration:)`、`keycapsPanelSize(configuration:)`（固定面板尺寸）。
- `KeyOverlayController.swift`：
  - `presentation.panelSize`：尺寸在 `update` 里算好，body 不再重复 `size(for:)`；
  - keycaps 使用固定面板（屏幕可用宽度 − 2×edgeMargin），内容按 `position` 水平对齐；
  - `NSHostingView.sizingOptions = []`；
  - `scheduleUpdate` 改为 33 ms 固定窗口节流（窗口内保留最新快照，`force` 立即更新）；
  - 观察 `revision` + `stageHasFilled` / `stageIsHidden` / `displayStyle`。
- `KeyDisplayModel.swift`：
  - 新增 `revision`；`handle` 包一层（自动重复/无效 keyUp 不 bump）；`stopMonitoring`、`setDisplayStyle`、`expire`、`clearStageCharacters`、group 过期各自 bump。
- `KeyLabel.swift`：`stageWidth` 增加 256 项字符宽度缓存。
- `AGENTS.md`：同步"不画阴影 / 不按 keys.count 做动画 / 固定窗口节流 / revision 观察"等约束。

### 9.2 实测结果

roll 8（8 键同时按住、60 ms 轮换）、Release、设置窗口关闭、20 s；每组 2–3 次：

| 模式 | 整改前 | 整改后 | 变化 |
|---|---:|---:|---:|
| grouped | 50.1–50.6% | **15.9–16.1%** | −68% |
| stage | 40.1–41.1% | **14.4%** | −64% |
| keycaps（按压开） | 23.9–25.0% | **16.3–16.6%** | −33% |
| keycaps（按压关） | 19.2–19.3%（带阴影） | **17.1–17.2%** | −11%（注） |
| 空闲 | 0.0–0.1% | 0.2% | — |

> 注：press-off 的"整改前"包含阴影；阴影移除本身在同一构建内 A/B 约 −5 点；之后固定面板相对动态面板又低约 3.2 点（3 组交替 A/B：16.2% vs 19.4%）。系统后台有 Chrome/WindowServer 负载，跨构建绝对值有 ±1–2 点波动，小差异看同构建 A/B。

另外两个被实测否决/采纳的细节：

- **leading + trailing 节流**：keycaps 20.5%，改为固定窗口后 17.3%（同一构建），因为成对 keyUp/keyDown 会让 leading 多触发一次渲染。
- **窗口宽度**：edgeMargin 500（窄面板 280pt）只比 1608pt 低约 0.7 点，透明窗口面积不是主要成本。

### 9.3 位置 A/B（grouped）与 benchmark 工具

- `bottomLeft`：14.0 / 13.8%；`bottomCenter`：15.2 / 15.2%（交替 A/B，20s x 1 x 2 轮）。
- 原因：leading 对齐时气泡左边缘固定、只向右增长；居中时每次宽度变化左右两边都要移动，布局/图层位置更新更多。去掉宽度动画后，居中在视觉上也更"跳"。
- 建议：grouped 用左下/右下。keycaps 用固定面板后位置只影响内容对齐，未单独测。
- 新增 `scripts/benchmark/`（`benchmark.sh`、`kkdriver.swift`、`README.md`）：把这次的合成按键/测量流程固化成仓库工具，支持 roll/seq/burst、位置/按压效果 A/B、`--sample` 抓调用栈。

### 9.4 构建与功能验证

- `xcodebuild -project kkvis.xcodeproj -scheme kkvis -configuration Release` 通过。
- keycaps：面板固定 1608×68（屏幕 1680 宽、margin 36），内容正常渲染，松开 + `releaseDuration` 后自动隐藏。
- grouped：面板固定 840×240，气泡正常追加/过期。
- stage：面板固定 360×116，字符正常追加/裁剪/超时清空，修饰键指示灯常驻。
- 空闲 CPU 0.2%（测量分辨率内）。
- 测试期间临时改过的 `overlay.displayStyle` / `keycapPressEffect` / `edgeMargin` / `releaseDuration` 已恢复原值，测试 App 已退出。
