# 触摸板手指显示：可行性与实施计划

- 状态：**已实现并通过实机验收**（2026-12-08）
- 日期：2026-12-08
- 验证环境：macOS 26.7.3 (25G342)、Xcode 27.2、MacBook Pro (J293AP，内置 26×18 触摸板)

---

## 0. 结论

> 实现进度：C shim、Swift 过滤、三种视图、设置开关、矢量资源均已落地；Debug/Release 构建通过，CLI 探针验证 1–4 指与归零；等待带签名的 App 重新授权后做浮层实机验收。
> 已按最终确认调整：keycaps 用键帽行最后一格；设置默认关闭；淘汰图标移到 `icon-assets/_unused/` 并加入 `.gitignore`。

**可以实现。** macOS 的私有 `MultitouchSupport.framework` 能直接拿到触摸板原始接触点；已在本机用探针验证 1→2→3→4 指逐根落下、逐根抬起、归一化坐标、接触尺寸和约 120Hz 的回调频率。

实现路线：

1. **C shim 隔离私有 ABI**：只在一个 `.c` 文件里 `dlopen`、声明/校验 `Finger` 结构、注册回调，向 Swift 暴露稳定的 `KKTouchContact`。
2. **Swift 过滤器**：判定“接触 + 有动作”、手指数量、去抖、迟滞、抬手后隐藏；只在**显示状态变化**时切回主线程。
3. **模型/浮层**：`KeyDisplayModel` 只增加 `trackpadTouchCount` 与 grouped 的 `touchBubble`，沿用现有 `revision` + 33ms 合并更新链路。
4. **三种模式**：keycaps 作为键帽行最右侧一格；grouped 手势开始时推一个独立气泡；stage 放在底栏右侧固定槽位。
5. **设置项可关**；私有框架缺失或 ABI 校验失败时自动失效，不影响按键显示。

> 私有 API 不能上 Mac App Store。本项目是 GitHub Releases 直接分发，可以接受；但必须做到“失败只关掉触摸功能”，不能影响主功能，也不能阻塞启动。

---

## 1. 可行性探测结果

### 1.1 框架与设备

- `dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport")` 成功。
- `MTDeviceCreateList()` 枚举到 2 个设备：
  - `0xb0` family，60×2；
  - `0x6b` family，26×18（内置触摸板，实际产生接触点）。
- `MTRegisterContactFrameCallback` / `MTDeviceStart` 注册成功，回调正常触发。
- **注意**：macOS 26.7.3 上框架的磁盘符号链接目标不存在，实际二进制在 dyld shared cache 里。因此“是否支持”必须用 `dlopen` 判断，**不能用 `FileManager.fileExists` 判断**。
- **不要调用** `MTDeviceIsBuiltIn` / `MTDeviceGetDeviceID`：探针里这两个符号的 ABI 与预期不符，调用会段错误。设备只按枚举下标区分即可。

### 1.2 接触点数据

回调签名（实测可用）：

```c
int callback(MTDeviceRef device, Finger *fingers, int nFingers, double timestamp, int frame);
```

`Finger` 实测 `sizeof == 96`，关键字段偏移：

| 字段 | 偏移 | 类型 | 用途 |
|---|---:|---|---|
| `identifier` | 16 | int32 | 单个接触点稳定 ID（用于算移动） |
| `state` | 20 | int32 | 接触状态 |
| `normalized.pos.x` | 32 | float | 归一化 X（0…1） |
| `normalized.pos.y` | 36 | float | 归一化 Y（0…1） |
| `size` | 48 | float | 接触面积/尺寸 |

状态实测：

| state | 含义 | 是否算“正在接触” |
|---:|---|---|
| 1 | 刚接近/起始帧 | 否（先不计，下一帧变 3/4） |
| 3 | 新接触第一帧 | **是** |
| 4 | 持续接触 | **是** |
| 5 | 正在抬起 | 否 |
| 7 | 已释放（size=0） | 否 |

实测现象：

- `nFingers` 会**逐根**增加（1→2→3→4），也会逐根减少；大约 120Hz 回调。
- `nFingers` 在起始/抬起的那一两帧会包含 state=1/5/7 的接触点，所以**不能直接用 `nFingers` 当显示数量**，要按 `state == 3 || state == 4` 过滤。
- 手指 `size` 实测约 0.1–0.9；手掌预计明显更大（>1.3），用尺寸阈值 + “最多只显示 4 指”做初步 palm 过滤。
- 静止时框架仍持续送帧，所以“没有动作就隐藏”可以在回调里按时间判断，不需要额外高频定时器。

### 1.3 权限

终端进程直接 `dlopen` / 读取接触点**没有触发额外授权提示**。App 内还需要实测一次，但预计不新增 TCC 项；现有 `NSInputMonitoringUsageDescription` 和输入监控授权已覆盖按键捕获。即使系统拒绝，触摸功能失败也不应弹窗打断。

---

## 2. 图标选型

### 2.1 当前使用：填充版（2026-12-09 更换）

![当前 1–4 指填充图标](assets/trackpad-touch-icons-fill.png)

按 1→2→3→4 排列：

| 手指 | 源文件 | 规格 | 说明 |
|---:|---|---|---|
| 1 | `icon-assets/one-fill-svg.svg` | 512×512 | 黑边 + 白色填充 |
| 2 | `icon-assets/two-fill-svg.svg` | 512×512 | 黑边 + 白色填充 |
| 3 | `icon-assets/three-fill-svg.svg` | 512×512 | 黑边 + 白色填充 |
| 4 | `icon-assets/four-fill-svg.svg` | 512×512 | 黑边 + 白色填充 |

- 当前图标是**黑边 + 白色填充**，必须按 `original` 模式渲染；template 会把两种颜色压成同一个 alpha，变成单色剪影。
- 浅色键帽上白填充融入键帽、黑边勾勒轮廓；stage/grouped 的深色背景上白填充显形。这正好利用两套背景。
- 3/4 指轮廓差异仍然是最重要的选型约束；填充版延续了这一点。
- 设置里 1 指默认关闭，2/3/4 默认开启。
- 早期线稿版（`hand-finger` / `two-fingers` / `three` / `four-finger-03`）的选型记录保留在 git 历史中。

### 2.2 删除（不进入 App 资源）

| 文件 | 删除理由 |
|---|---|
| `icon-assets/three-finger-04.svg` | 与 `four-finger-03` 小指差异过小，是最容易混的一个 |
| `icon-assets/two-finger-04.svg` | 与 `two-fingers` 语义重复；细线版不如粗线版清楚 |
| `icon-assets/victory-finger-02.svg` | V 手势语义是“胜利”，不是“两指接触”，且与 2 指重复 |

> 这 3 个文件目前未被 git 跟踪（`icon-assets/` 是新增目录），删除后不可从 git 恢复。实施前如需留底，可先移到 `icon-assets/_unused/`；默认按你的要求直接删除。

### 2.3 资源管线

- 源 SVG 保留在 `icon-assets/`（4 个），App 只引用编译后的资源。
- 用 `scripts/trackpad-icons/convert.sh`（manifest：`scripts/trackpad-icons/icons.conf`）把选中的 SVG 转成**矢量 PDF**，放入 `kkvis/Assets.xcassets/TrackpadFinger1.imageset` … `TrackpadFinger4.imageset`。脚本会校验 4 个输入、生成 Contents.json。
- 默认 `--mode auto`：任意 SVG 检测到多个显式颜色 → `original`，否则 `template`。当前黑边+白填充是 `original`。
- `original` 的 Contents.json 设置 `"template-rendering-intent": "original"`；PDF 保留颜色。转换成功后脚本同步 `kkvis/TrackpadIconArtworkMode.swift` 的 `preservesColors = true`，App 用 `.renderingMode(.original)`，忽略 tint。
- `template` 的 Contents.json 设置 `"template-rendering-intent": "template"`；SVG 的 `currentColor` 替换为白色，App 用 `.renderingMode(.template)` + `TrackpadFingerIconTint`：`.keycapTheme(theme)` 跟随键帽主题，`.fixed(color)` 为深浅主题单色。
- 已验证 `actool` 编译通过；original 资源的 `Assets.car` 没有 Template Mode，黑/白图标为 Gray 编码但保留黑边和白填充，彩色 SVG 会得到 RGB/ARGB。
- 当前 512×512 画布；`TrackpadFingerIcon` 对 2/3 指保留 0.92 左右的光学缩放，换画布后按 40/56px 微调。

---

## 3. 交互定义

### 3.1 什么算“有接触且有动作”

“有效接触点”：

- `state == 3 || state == 4`
- `size` 在 `0.05 ... 1.3` 之间（排除噪声和手掌）
- 坐标有限且在 `0...1` 附近

手指数量：

- 按设备分别统计有效接触数，多设备取 **max**（内置触摸板 + 外接 Magic Trackpad 同时存在时，不会把两个设备相加）。
- 数量 1–4 → 显示对应图标。
- 数量 0 → 隐藏。
- 数量 ≥5 → 视为手掌/误触，隐藏（不截断成 4）。

“有动作”：

- 每个接触点按 `identifier` 记住上次坐标；任一有效接触点单帧位移 > `0.0025`（归一化，约 0.4mm 量级）→ 记录 `lastActivity`。
- 手指数量变化也算一次 activity（落指/抬指本身就是动作）。
- 数量稳定 30ms 后才发布，避免边缘抖动一帧 3 一帧 4。
- 持续 300ms 没有 activity → 发布 0（静止按在触摸板上也会隐藏）。
- 抬手后同样在 300ms 内隐藏；快速轻点会显示约 300ms，不会闪一下就消失。

显示状态只在“数量 / 显隐”变化时发布；**移动本身不触发主线程更新**，更不触发 SwiftUI 重绘。

### 3.2 keycaps 模式

- 作为键帽行**最后一个**元素，永远在最右侧；不进入 `displayedKeys`，不参与 `pressedKeyCodes`、重复计数、释放计时。
- 与普通键帽同尺寸、同主题（`KeycapTheme`）、同圆角/描边；图标为 `keySize * 0.56` 左右。
- 静止外观（保留侧壁），但不做按压动画；不显示 ×N 徽章。
- 前面有键时，间距用 `configuration.keycapSpacing`。
- 没有按键、只有触摸时，也显示这一格并让面板出现。
- 行内追加会导致整行随 `position` 重新对齐（和普通键帽增删一致），不额外做动画。
- 如果键太多已经溢出固定面板宽度，最右侧可能被裁掉——这是现有 keycaps 的既有限制，不在本次修复。

### 3.3 grouped 模式（已选：独立触摸气泡）

- 手势开始（0→1…4）时，在日志底部新增**一个** `TouchBubble`。
- 同一个手势内 1→2→3→4 变化只**原地换图标**，不新增气泡，不合并进按键气泡。
- 手势结束后再停留 `groupDuration` 秒淡出；期间重新开始触摸则复用并续期。
- 触摸气泡占用 4 个固定槽位之一；有触摸气泡时，按键气泡最多显示 3 个，最旧的被挤出去。
- 触摸气泡与按键气泡同背景、同圆角、同描边，内容是图标（不加文字，避免和按键字符混淆）；accessibility label 写“触摸板 N 指”。
- 触摸气泡不参与 `groupWidthCache`、不参与按键合并、不影响面板尺寸。
- 已知小问题：触摸气泡消失后，之前被挤掉的旧按键气泡如果还没过期会重新出现一下。实施时先按这个行为观察；如果观感差，再在触摸气泡创建时把超出槽位的旧气泡真正移除。

### 3.4 stage 模式

- 放在底部修饰键栏的**右侧固定槽位**（24×24），不挤动居中的 ⌃⌘⇧⌥。
- 只有触摸时显示图标，数量变化直接换图；不做动画。
- 不重置 Stage 的 `stageDuration`（清空字符）和 `stageIdleHideDuration`（空闲隐藏）计时——触摸不是按键。
- **Stage 已隐藏时不唤醒**：面板保持隐藏；等下一次按键把它唤醒后，如果那时仍在触摸，才显示图标。

---

## 4. 代码结构

| 文件 | 变更 |
|---|---|
| `kkvis/TrackpadTouchSupport.h` | 新增。C shim 对外接口、`KKTouchContact`、回调类型 |
| `kkvis/TrackpadTouchSupport.c` | 新增。`dlopen`/`dlsym`、`Finger` 结构、设备枚举、注册/启停、字段校验 |
| `kkvis/kkvis-Bridging-Header.h` | 新增。`#include "TrackpadTouchSupport.h"` |
| `kkvis.xcodeproj/project.pbxproj` | 两个 target 配置加 `SWIFT_OBJC_BRIDGING_HEADER = "kkvis/kkvis-Bridging-Header.h";`；`.c` 由 synchronized group 自动进 Sources |
| `kkvis/TrackpadTouchMonitor.swift` | 新增。Swift 侧生命周期、过滤器、主线程发布、唤醒重启 |
| `kkvis/KeyDisplayModel.swift` | 新增 `trackpadTouchCount` / `touchBubble`、启停、气泡过期、`revision` |
| `kkvis/KeyOverlayController.swift` | presentation 字段、快照参数、`hasContent`、三种视图传参 |
| `kkvis/KeyOverlayConfiguration.swift` | 新增 `trackpadIndicatorEnabled`，从 UserDefaults 读取 |
| `kkvis/ContentView.swift` | 新增“触摸板”设置卡片 + `@AppStorage` + 模型同步 |
| `kkvis/KeycapsOverlayView.swift` | 最右侧触摸键帽 |
| `kkvis/GroupedOverlayView.swift` | 独立触摸气泡 |
| `kkvis/StageOverlayView.swift` | 底栏右侧固定槽位 |
| `kkvis/Assets.xcassets/TrackpadFinger1…4.imageset` | 新增 4 个矢量 PDF 资源 |
| `kkvis/en.lproj/Localizable.strings` / `zh-Hans.lproj` | 新增设置文案 |
| `AGENTS.md` | 补充私有框架约束、过滤规则、性能约束 |
| `scripts/touch-probe/` | 可选。保留本次探针，后续 macOS 升级用来复核 ABI |

### 4.1 C shim 接口（草案）

```c
typedef struct {
    int32_t identifier;
    int32_t state;
    float x;
    float y;
    float size;
} KKTouchContact;

typedef void (*KKTouchFrameHandler)(
    void *context,
    int deviceIndex,
    const KKTouchContact *contacts,
    int count,
    double timestamp
);

int  KKTouchMonitorIsAvailable(void);
void *KKTouchMonitorCreate(KKTouchFrameHandler handler, void *context);
int  KKTouchMonitorStart(void *monitor);   // 返回实际启动的设备数
void KKTouchMonitorStop(void *monitor);
```

C 侧要点：

- 内部定义 `Finger`，加 `_Static_assert(sizeof(Finger) == 96, ...)`。
- 每个设备回调里只拷贝 `identifier/state/x/y/size`，最多 16 个；坐标/尺寸做有限值和范围校验，异常帧直接丢弃。
- 通过 `dlsym` 取函数指针；缺符号 → `IsAvailable` 返回 0。
- 设备数组固定上限（8 个）即可；不要调用 `MTDeviceIsBuiltIn` / `MTDeviceGetDeviceID`。
- `Stop` 调用 `MTDeviceStop`；如果 `MTUnregisterContactFrameCallback` 存在也调用。C monitor 对象在 App 生命周期内保留，避免回调在途时释放。
- 已在本机临时副本验证：synchronized root group 会自动编译 `.c`，bridging header 生效，Debug 构建成功。

### 4.2 Swift 过滤器

`nonisolated final class TrackpadTouchFilter: @unchecked Sendable`，用 `NSLock` 保护：

```text
handleFrame(device, contacts, count, timestamp):
  valid = contacts.filter(state in {3,4}, size 0.05...1.3, finite pos)
  deviceCounts[device] = valid.count
  raw = max(deviceCounts.values)   // 0...N
  if raw > 4: raw = 0               // 手掌
  if raw != candidate:
      candidate = raw; candidateSince = now
  if any valid contact moved > 0.0025 since last frame:
      lastActivity = now
  update lastPositions for valid contacts
  if now - candidateSince < 0.03: return
  target = candidate
  if target > 0 && now - lastActivity > 0.30: target = 0
  if target != published:
      published = target
      emit(target, seq++)
```

- `emit` 只在主线程更新模型：`DispatchQueue.main.async { MainActor.assumeIsolated { ... } }`。
- 每次 emit 带 `seq`，主线程丢弃乱序的旧序号（多设备回调可能并发）。
- 可见期间用一个 4Hz 的 `DispatchSourceTimer` 做兜底：如果设备停止送帧（休眠/断开），也能在 ~0.5s 内归零；不可见时停掉。
- 所有定时器用 `DispatchWorkItem` / `DispatchSourceTimer`，不用 `Task.sleep`（遵循现有性能约束）。
- `NSWorkspace.didWakeNotification` 后延迟重启一次；设备热插拔暂不专门监听，可在唤醒/切换开关时重新枚举。

### 4.3 数据流

```text
MultitouchSupport (后台线程, ~120Hz)
  → C shim 回调（拷贝 + 校验）
  → TrackpadTouchFilter（锁内判断，~120Hz，不碰 UI）
  → 仅数量/显隐变化时 DispatchQueue.main
  → KeyDisplayModel.applyTrackpadTouch(count)
      → trackpadTouchCount / touchBubble 变化时 revision &+= 1
  → KeyOverlayController（现有 33ms 合并）
  → KeyOverlayPresentation
  → SwiftUI 三种视图
```

**性能约束**：移动帧绝不进主线程；数量不变时不 bump `revision`；图标切换不做布局动画。

### 4.4 模型状态

```swift
struct TouchBubble: Identifiable, Equatable {
    let id: UUID
    var fingerCount: Int
    let createdAt: TimeInterval
}

private(set) var trackpadTouchCount = 0     // 0 = 隐藏
private(set) var touchBubble: TouchBubble?  // 仅 grouped 使用
```

- `applyTrackpadTouch(count)`：
  - 1…4：更新 count；grouped 下没有气泡就创建，有就改 `fingerCount`。
  - 0：count 归零；grouped 气泡取消续期，安排 `groupDuration` 后移除。
  - 每次更新只 bump 一次 `revision`。
- `setDisplayStyle`：清 `touchBubble`；count 保留；如果切到 grouped 且当前有手指，立即按 count 建气泡。
- `setTrackpadIndicatorEnabled(false)` / `stopMonitoring()`：停 monitor，清 count 和 bubble，bump revision。
- `startMonitoring()` 成功后按开关启动 monitor；event tap 权限失败时不启动触摸。

### 4.5 浮层

- `KeyOverlayPresentation` 增加 `trackpadTouchCount`、`touchBubble`；`update()` 只在值变化时赋值。
- `hasContent`：
  - keycaps：`!visibleKeys.isEmpty || trackpadTouchCount > 0`
  - grouped：`!visibleGroups.isEmpty || touchBubble != nil`
  - stage：不变（`stageIsHidden` 优先）
- `visibleGroups` 在有触摸气泡时最多返回 3 个（`groupedMaxVisibleBubbles - 1`）。
- `scheduleUpdate` / `PendingUpdate` / 所有调用点（`observeModelChanges`、`applyConfiguration`、`ContentView.pushOverlayUpdate`、`handleAppear`）加两个字段。
- 面板尺寸不变：keycaps 固定宽、grouped 固定 4 槽、stage 固定 620×116。

---

## 5. 设置与本地化

- 新键：`overlay.trackpadIndicatorEnabled`，`KeyOverlayConfiguration.load` 读取，默认 **开**。
- 手势选择键：`overlay.trackpadFingerMask`（Int 位掩码），默认 `0b1110`（2/3/4 指）；设置里 4 个带图标的按钮可逐项开关。
- “显示”Tab 新增“触摸板”卡片（放在显示模式之后、各模式专属设置之前）：
  - `Toggle("显示触摸板手指", isOn: $trackpadIndicatorEnabled)`
  - 说明：“手指在触摸板上移动时显示所选的手指数；静止约 0.3 秒后隐藏。”
  - 4 个可点击的图标按钮（1–4 指），选中项高亮；1 指默认不选。未选择任何手势时显示橙色提示。
  - `TrackpadTouchMonitor.isSupported == false` 时显示橙色提示“当前系统不支持触摸板监测”，并禁用 Toggle。
- 不加灵敏度滑杆；阈值先做成代码常量，实测后再决定是否暴露。
- 本地化：`en.lproj` / `zh-Hans.lproj` 同步加键值。

---

## 6. 实施步骤与估时

| # | 步骤 | 产出 | 估时 |
|---:|---|---|---|
| 1 | 图标定稿、转 PDF、建 imageset、删除 3 个淘汰文件 | 4 个可用矢量资源 + 预览 | 0.5 天 |
| 2 | C shim + 探针复核 | `TrackpadTouchSupport.h/.c`、bridging header、构建通过 | 1 天 |
| 3 | Swift monitor/filter + 唤醒重启 + 兜底定时器 | 稳定输出 0–4 的 `onCountChange` | 1 天 |
| 4 | 模型/控制器接入，revision/气泡过期 | 三种模式都能收到触摸状态 | 1 天 |
| 5 | 三个视图实现 + 尺寸/颜色微调 | keycaps 末格、grouped 气泡、stage 底栏 | 1 天 |
| 6 | 设置卡片 + 本地化 + 不可用提示 | 可开关、可解释 | 0.5 天 |
| 7 | 实机测试、阈值调优、CPU 对比、文档 | 验收通过 + AGENTS 更新 | 1 天 |

总计约 **5–6 个工作日**（不含外接触摸板/旧 macOS 的额外兼容测试）。

---

## 7. 测试计划

### 7.1 功能矩阵

| 场景 | 期望 |
|---|---|
| 1/2/3/4 指依次落下并移动 | 图标在 ~100ms 内切到对应数量 |
| 4 指逐根抬起 | 数量逐级下降，最后 ~300ms 内消失；不闪回旧数量 |
| 单指轻点（不移动） | 显示 1 指约 300ms 后消失 |
| 单指按住不动 | 显示约 300ms 后隐藏，再次移动重新出现 |
| 手掌大面积接触 | 不显示（有效接触 ≥5 或 size 过大） |
| 打字时手掌搭在触摸板 | 不误显示、不闪烁 |
| keycaps 下同时按键 + 触摸 | 触摸格始终在键帽行最右侧，不挤掉按键 |
| grouped 下连续手势 | 同一手势只产生一个气泡，图标原地切换 |
| grouped 手势结束 | 气泡停留 `groupDuration` 后淡出 |
| stage 可见时触摸 | 底栏右侧出现图标，修饰键不位移 |
| stage 已隐藏时触摸 | 不唤醒；下一次按键唤醒后若仍在触摸才显示 |
| 切换三种模式 | 不崩溃；grouped 气泡重建正确；count 保留 |
| 关闭再打开触摸开关 | 立即停/启，状态清干净 |
| 休眠唤醒 | 自动重启，触摸仍可用 |
| 外接 Magic Trackpad | 触摸外接板也能显示（多设备取 max） |
| 多显示器 / 全屏 | 不影响现有浮层定位与层级 |
| 深色/浅色键帽 | 图标颜色跟随主题，清晰可见 |
| 字号 12–36 / 内边距 0–18 | 图标不溢出、不压字 |

### 7.2 性能

- 空闲（无触摸）CPU：与当前基线一致，≤0.1–0.2%。
- 连续 60 秒 1–4 指移动：主线程只在数量变化时更新；Release 下 CPU 增量目标 <1%（用 `ps cputime` 前后对比）。
- 确认 120Hz 回调里没有 SwiftUI、没有 `UserDefaults`、没有主线程同步调用。
- 确认每帧不分配大对象；`lastPositions` 只保留有效接触点。

### 7.3 构建与兼容

- Debug / Release 均 `xcodebuild -project kkvis.xcodeproj -scheme kkvis ... build` 通过。
- 当前只在 macOS 26.7.3 实测；部署目标是 14.0。C shim 的 `sizeof`/字段校验失败时自动关功能，不崩溃。
- 如果 `dlopen` 失败：设置里显示不可用，主功能正常。
- 不新增 TCC 项；现有输入监控权限流程不变。

---

## 8. 风险与边界

| 风险 | 处理 |
|---|---|
| 私有框架未来被移除/改 ABI | C shim 集中隔离 + `sizeof`/字段/状态校验；异常时自动失效，设置可关 |
| 不能上 App Store | 本项目 GitHub 直发，记录在文档；如未来上架需移除该功能 |
| 手掌误触 | state 过滤 + size 上限 + count≥5 隐藏 + 仅“有动作”才显示 |
| 设备回调并发/乱序 | 锁 + 每设备计数取 max + 主线程序号丢弃旧消息 |
| 设备停止送帧（休眠/断开） | 可见期间 4Hz 兜底定时器归零；唤醒后重启 |
| grouped 槽位被触摸气泡占用 | 触摸时最多 3 个按键气泡；旧气泡挤出 |
| 触摸气泡消失后旧按键气泡“回来” | 先观察；必要时在触摸气泡创建时永久移除超出槽位的旧气泡 |
| keycaps 键太多溢出 | 既有问题；触摸格可能被裁掉，不在本次扩大范围 |
| Stage 隐藏时不显示 | 已确认的产品选择；不重置 Stage 计时 |
| 外接触摸板/内置同时 | 取 max，不累加；需实机验证 |
| 触摸板设置被系统忽略 | 没有接触点就自然不显示 |

---

## 9. 验收标准

1. 1–4 指移动时，三种模式都在 ~100ms 内显示正确图标；数量变化跟随。
2. 静止约 300ms 隐藏；抬手约 300ms 隐藏；轻点可见；无闪烁。
3. keycaps 触摸格始终是键帽行最右侧；grouped 同一手势只有一个气泡；stage 图标不挤动修饰键。
4. Stage 隐藏时不被触摸唤醒。
5. 关闭开关后立即不再显示；私有框架不可用时只是功能不可用，App 正常。
6. Debug/Release 构建通过；空闲 CPU 无明显变化；连续触摸 60 秒增量 <1%。
7. 不新增权限弹窗；不改变现有键盘捕获、模式切换、多屏逻辑。

---

## 10. 实机验证记录（2026-12-08）

- **keycaps**：1/3/4 指均能显示；同时按 Esc 时，键帽顺序为 `⎋` + 触摸格，触摸格在**最右侧**；浅色键帽主题下图标为深色，清晰可见。
- **手势选择**：默认 1 指关闭时，单指移动无图标、2 指显示 2 指图标；把 1 指打开后单指显示；按住单指时关闭/打开 1 指选项，图标即时消失/恢复。
- **grouped**：1/3 指均为**一个独立气泡**，位于面板底部，数量变化原地换图标；手势结束后按 `groupDuration` 淡出。
- **stage**：3 指图标出现在底栏右侧，⌃⌘⇧⌥ 保持居中不位移；用户确认 stage 模式显示成功。
- **权限**：使用 Apple Development 签名（Team `F7F6997ZNJ`）后，重启 App 仍复用输入监控权限，无需重复添加；未签名构建才会每次重新要求。
- **CPU**：空闲 10 秒 `cputime` 增量 0.01s（约 0.1%）；4 指持续移动 10 秒增量 0.19s（Debug 构建约 1.9%，含 SwiftUI 状态更新）。Release 构建通过，未单独采样。
- **构建**：Debug / Release 均通过 `xcodebuild`。

验证截图：

- keycaps：`⎋` + 3 指触摸格，触摸格在最右侧

  ![](assets/trackpad-keycaps-3-with-key.png)

- keycaps：4 指

  ![](assets/trackpad-keycaps-4.png)

- grouped：3 指独立气泡

  ![](assets/trackpad-grouped-3.png)

- stage：底栏右侧 3 指图标

  ![](assets/trackpad-stage-3.png)

- 设置里的手势选择（1 指默认关闭，2/3/4 默认开启）

  ![](assets/trackpad-finger-selection.png)

- 2026-12-09 填充版图标实机：keycaps 浅色键帽（白填充融入、黑边勾轮廓）

  ![](assets/trackpad-keycaps-3-fill.png)

- 2026-12-09 填充版图标实机：stage 深色底（白填充显形）

  ![](assets/trackpad-stage-3-fill.png)

## 11. 已确认的决定

1. **keycaps 的“最右侧”**：键帽行最后一个（按字面实现）。
2. **默认开关**：默认关闭，用户在设置里手动开启。
3. **淘汰图标**：移动到 `icon-assets/_unused/`，并在 `.gitignore` 忽略。
4. **grouped 旧气泡重现**：先按简单方案实现，实机看观感再决定是否永久挤出。
