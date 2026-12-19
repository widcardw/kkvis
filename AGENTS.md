# kkvis 架构与维护说明

记录关键实现约束与设计决策。修改 `KeyDisplayModel`、`KeyOverlayLayout`、各 Overlay 视图或浮层控制前，请先读本篇。

---

## 1. 核心数据模型

`KeyDisplayModel`（`@Observable`，全局唯一）持有全部状态：

| 属性 | 说明 |
|---|---|
| `pressedKeyCodes: [UInt16]` | 当前物理按下的按键（真理来源） |
| `displayedKeys: [DisplayedKey]` | keycaps / stage 模式的显示列表 |
| `groups: [KeyGroup]` | grouped 模式的按键气泡列表 |

`DisplayedKey` 字段：`keyCode`、`isModified`、`hasNonShiftModifier`、`pressCount`。

---

## 2. 字符显示规则

`isModified` 与 `hasNonShiftModifier` 语义不同，**不要合并**：

- `isModified`：仅 ⇧ shift / caps lock（`maskShift` / `maskAlphaShift`）。
- `hasNonShiftModifier`：⌘ / ⌃ / ⌥。

`KeyLabel.name(for:mode:)` 优先级：

1. `hasNonShiftModifier` 为真 → 字母大写、其它原样：`⌘1 → 1`、`⌘a → A`、`⌘⇧1 → 1`、`⌘⇧a → A`
2. 仅 shift（`isModified` 且无非 shift 修饰键）→ 上档符号：`⇧1 → !`、`⇧a → A`、`⇧= → +`
3. 无修饰 → 按 `characterMode`（全大写 / 全小写 / 跟随 Modifier）

### 修饰键前缀（勿简化）

- **只有 shift** → 靠字符体现，**不画 ⇧ 图标**
- **含 ⌘/⌃/⌥** → 字符大写原样，shift 无从体现，因此**所有修饰键全量显示**：`⌘⇧A`、`⌃⌥⇧⌘A`

> 曾把前缀简化为"只写非 shift 修饰键"，导致 `⌘⇧A` 显示成 `⌘A`。判据只能是 `hasNonShiftModifier`。

### 同键合并（×N）

合并条件（grouped 与 stage 必须一致）：

1. 与当前气泡/历史末位同 `keyCode`
2. `hasNonShiftModifier` 相同
3. `characterMode == .modified` 时 `isModified` 也需相同

- 仅 shift 不阻止合并：`⇧1` 连按 → `!×N`
- 含 ⌘/⌃/⌥ 不合并：`⌘1` 连按 → 三个独立 `⌘1`
- 受 `collapseRepeatedKeys` 开关控制（默认开）

---

## 3. 三种显示模式

### keycaps
每个键独立气泡；松开后按 `releaseDuration` 移除。全部松开时清空。

### grouped（累积行 / 日志滚屏）
- 气泡是**一行累积缓冲区**，按键持续追加。
- **含 ⌘/⌃/⌥ 的按键一律独立成新气泡**；仅 shift 或普通键正常累积，按宽度换泡。
- 换泡阈值：`屏幕可用宽度 × groupWidthRatioPercent%`，再乘 0.92 安全边距（防渲染略宽导致挤压）。
- 字距：普通字符之间**不加额外间距**（与 stage 一致）；仅修饰键/特殊键保留 6pt，避免 `⌘A` 粘连。
  实测把普通字距从 `fontSize*0.08` 改为 0 对 CPU 无可见影响，属纯观感选择。
- **每次追加都重置该气泡的存活计时**：活跃气泡不会中途消失；停止输入 `groupDuration` 秒后淡出。
- 松开按键不影响已有气泡（历史快照）。

### stage
- 修饰键单独按下不追加；按下普通键时把"当前所有修饰键 + 该键"作为**完整快照**一次性追加。
- 松开任何键都不移除历史，仅由 `stageMaxCharacters` / 宽度推挤 / 超时清空。

### auto-repeat
`handle` 开头的 `guard !pressedKeyCodes.contains(keyCode)` 会挡掉按住不放时的系统重复 keyDown，长按只算一次（两种折叠状态一致）。

---

## 3b. 触摸板手指显示（实验性）

- 设置键 `overlay.trackpadIndicatorEnabled`，**默认关闭**；设置界面可开。另一个键 `overlay.trackpadFingerMask` 用位掩码选择要显示的 1–4 指（bit0..bit3），**默认 0b1110（2/3/4 指，单指默认关闭）**；空集合表示不显示。
- 依赖私有 `MultitouchSupport.framework`，不能上 Mac App Store。C shim（`TrackpadTouchSupport.h/.c`）集中隔离 `Finger` 结构 ABI，Swift 只拿 `KKTouchContact`（identifier/state/x/y/size）。
- C 回调约 120Hz，在框架线程执行；`TrackpadTouchFilter` 在锁内判断，**只在手指数量或显隐变化时**切主线程。移动本身不 bump `revision`、不触发 SwiftUI 重绘。
- 有效接触：`state == 3/4`、`size 0.05...1.3`；数量 1–4 且在选择集合内才显示，≥5 视为手掌忽略。数量去抖 40ms；静止 300ms 或抬手后隐藏；多设备取 max，不累加。模型保留 `trackpadRawFingerCount`，用户切换"显示哪几指"时立即重算，不需要等下一次触摸。
- keycaps：键帽行最后一格，同主题、不参与按压/重复计数。grouped：独立 `TouchBubble`，同一手势只建一个、原地换图标、占 4 个槽位之一（有触摸时按键气泡最多 3 个）。stage：底栏右侧固定槽位，Stage 已隐藏时不被触摸唤醒，也不重置 Stage 计时。
- 失败关闭：`dlopen` / 符号 / 数值校验失败时 `TrackpadTouchMonitor.isSupported == false`，设置禁用，按键主功能不受影响。
- `TrackpadTouchUpdate.sequence` 用于丢弃 stop/start 之间乱序到达的旧回调；`KeyDisplayModel` 只应用比上次更新的序号。
- 图标源在 `icon-assets/`，通过 `scripts/trackpad-icons/convert.sh`（manifest `icons.conf`）转成 PDF。默认 `auto`：多色 SVG → `original`（保留 PDF 自带颜色，同步 `TrackpadIconArtworkMode.preservesColors = true`，App 用 `.renderingMode(.original)` 并忽略 tint）；单色 → `template`，用 `OverlayIconTint` 上色（`.keycapTheme` / `.fixed`）。
- 已知小问题：grouped 触摸气泡把最旧按键气泡挤出后，气泡消失时旧按键气泡若未过期会重新出现；先观察再决定是否永久移除。

## 3c. 鼠标点击显示

- 设置键 `overlay.mouseClickIndicatorEnabled`，**默认关闭**；设置“显示”页“鼠标”卡片可开。与触摸板开关互相独立。
- 复用键盘的 event tap：事件掩码额外监听 `leftMouseDown/Up`、`rightMouseDown/Up`，不新增 TCC，仍依赖现有“输入监控”。监听期间始终跟踪左右键物理状态，即使显示关闭也不丢状态；开关只决定是否写入显示状态。
- 模型：`mouseClickState: MouseClickState?`（nil = 隐藏）与 grouped 用的 `mouseBubble: MouseClickBubble?`。左/右/左右键同时按下分别显示 `.left` / `.right` / `.both`；左右键同时按下使用 `lr-click.svg`。
- 显示节奏：按住时实时更新；全部松开后图标再保留 0.3 秒（`mouseClickLingerDuration`，与触摸板静止约 0.3 秒后隐藏一致）。grouped 气泡在状态归零后再停留 `groupDuration` 秒淡出，状态变化原地换图标；与触摸气泡并存时各占一个气泡槽位（两个都存在时按键气泡最多 2 个）。
- 三种模式：keycaps 键帽行最右侧、触摸格左侧（顺序 `keys → mouse → trackpad`，同主题、不参与按压/重复计数）；grouped 独立气泡放在触摸气泡上方；stage 底栏右侧固定槽位（鼠标在左、触摸在右，两个 24×24 槽位始终占宽，不挤动修饰键）。鼠标点击不重置 Stage 计时，Stage 已隐藏时不唤醒。
- event tap 断档（`invalidateStateAfterTapGap`）会作废左右键状态并清掉显示，避免漏掉 mouseUp 后图标卡住；`stopMonitoring` 与关闭开关同样清状态。grouped 气泡重建遵循 `setDisplayStyle`。
- 图标：`icon-assets/left-click.svg`、`right-click.svg`、`lr-click.svg`（黑色外轮廓 + 白色内部 + 被按下按键的浅蓝色 `#8AB4F8` 填充；不用斜线阴影，旧斜线版备份在 `icon-assets/_unused/mouse-hatch/`）。用 `scripts/mouse-icons/convert.sh`（manifest `icons.conf`）转 PDF 到 `MouseClickLeft/Right/Both.imageset`，并生成 `MouseClickIconArtworkMode.swift`；`MouseClickIcon` 与触摸板一样按 `preservesColors` 选择 original/template，模板模式用 `OverlayIconTint` 上色。
- `KeyOverlayPresentation` / `PendingUpdate` / `scheduleUpdate` / `update` / `ContentView` 的推送与 `handleAppear` 均带 `mouseClickState` 与 `mouseBubble`；始终通过 `revision` 触发更新，不新增单独观察属性。

## 4. 布局与面板

- `KeyOverlayLayout` 承载全部几何计算。
- grouped 面板尺寸**固定**（宽 = 屏幕可用宽度 × 占比；高 = 4 个气泡槽位），气泡底部对齐，旧气泡原地淡出、剩余气泡不动。
- grouped 动画只用 `.opacity`；"上浮"由 VStack 布局产生，不用 `.move(edge:.top)`（会瞬移到顶部）。**不要按 `keys.count` 做动画**：每次按键都会重跑整行布局（见性能要点）。
- grouped 按键气泡的淡出**不用 `.transition(.opacity)`**：最后一个气泡离场时 VStack 容器尺寸会变，SwiftUI 的布局动画会把离场气泡往容器中心带几 pt（左下位置看起来像往屏幕中间漂）。改为两阶段：`KeyGroup.isExpiring` 置 true → 视图用 `.opacity` + `.animation(value: isExpiring)` 原地淡出（气泡仍占位）→ `groupFadeOutDuration` (0.28s) 后 model 才 `groups.remove`。淡出中途又来按键会取消移除计时并复活（`scheduleGroupExpiration` 里把 isExpiring 置回 false）。淡入**不做动画**：新气泡用 `.transition(.identity)` 直接出现（SwiftUI 的淡入会带布局动画，同样产生位移）。`animationIDs` 的 `.animation` 仍保留，用来动画旧气泡上浮（只影响排版位移）。
- keycaps 的 NSPanel 必须 `animationBehavior = .none`：默认窗口动画会让面板重新显示时整个键帽行从容器中间方向滑到最终位置（看起来像淡入位移；居中位置几乎看不出来）。keycaps 键帽的出现/消失本身没有 opacity 动画，设置后就是直接显示 / `releaseDuration` 后直接移除。
- 字体大小 / 内边距**按显示模式隔离**：`keycapsFontSize` / `keycapsPadding`、`groupedFontSize` / `groupedPadding`、`stageFontSize` 各自独立（`fallbackFontFamily` 仍共享）。`KeyOverlayLayout` / 三个 Overlay 视图读对应字段；`KeyDisplayModel` 另有 `groupedFontSize` 专供 grouped 宽度缓存（`setGroupedFont`）。旧版共用的 `overlay.keyFontSize` / `overlay.keyPadding` 只在首次出现时由 `ContentView.migratePerModeFontSettingsIfNeeded()` 复制到新模式键，`KeyOverlayConfiguration.load()` 也以旧值兜底。
- stage 高度可配：`overlay.stageHeight` → `KeyOverlayConfiguration.stageHeight`（`minimumStageHeight` 80 / `maximumStageHeight` 240 / `defaultStageHeight` 116）；`StageOverlayView`、controller 的 frame、`size(for:)` 都读 config，不再用静态 `stageHeight`。stage 最小宽度 `minimumStageWidth` 已降到 280（`stageUsableWidth` 按 config.stageWidth 算）。
- 窄 Stage 的底栏修饰键会撞上右侧两个 24pt 槽位：`stageWidth < stageCompactWidthThreshold` (320) 时修饰键 HStack 间距 24→12、符号字号 20→18（`StageOverlayView`）。否则 280 最窄宽度下 ⌥ 会被鼠标/触摸图标压住。
- 触摸/鼠标指示气泡也用同一套两阶段淡出：`TouchBubble/MouseClickBubble.isExpiring` 置 true → 视图 `.opacity` + `.animation(value: isExpiring)` → `groupFadeOutDuration` 后 model 才置 nil；插入改为 `.transition(.identity)` 直接显示（之前 `.transition(.opacity)` 只有淡入、到期时面板直接被 orderOut 看不到淡出）。淡出中途来了新手势/鼠标按下会复活并取消移除计时。
- keycaps 立体效果：两层完整圆角矩形（上层矮 `depth`），底部露出月牙；**不用矩形条**（圆角不匹配会像一根棍子）。不画外投影（三种模式统一无阴影，性能考虑）。按下/松开**瞬时切换 `depth`，不做缓动动画**。
- keycaps 主题 `KeycapTheme`：`bodyFill` / `sidewallFill` / `textColor` / `strokeColor`。仅 keycaps 支持，stage/grouped 固定深色。

---

## 5. 多显示器

- 配置 `overlay.screenTarget`：`.followMouse`（默认）/ `.screen(displayID:)`。
- 统一入口 `KeyOverlayLayout.resolveScreen(target:mouseLocation:)`，所有屏幕相关计算都走它；未命中/屏幕断开回退主显示器（`frame.origin == .zero`）。
- 用鼠标位置而非其它 App 窗口位置：无需额外权限。
- 标识用 `CGDirectDisplayID`（`NSScreen.displayID` 扩展）；UI 显示为 `显示器 N · 硬件名`。

---

## 5b. 首选字体菜单

- 数据由 `FontFamilyCatalog`（`KeyLabel.swift`）分为**推荐字体**（`KeyOverlayFont.fallbackFamilies` 名字关键字命中的常见中文字体 + 已安装内置字体，PingFang SC 置顶）和**其它字体**（按首字母二级菜单，非拉丁/数字归 `#` 放最后）。
- 未列入推荐的字体均归入"其它字体"，不按语言或字形覆盖能力另行分类。
- `FontFamilyCatalog` 只在设置窗口 `onAppear` 和 `NSFont.fontSetChangedNotification`（经 `AppDelegate` 转发为 `FontFamilyMonitor.didChange`）时重建，**不要在 body / 每次重绘里构造**。
- 菜单用 `Menu` + `Button`（不是 `Picker`）：`NSMenu` 里放 `Text` 即分组标题；Section 在 Menu 里没有可用的初始化器。
- 当前值不在已安装列表里时，标签旁显示 ⚠️ 并提示"字体已失效"（卸载字体后确实无法回退，不能静默）。

## 6. 本地化

- `InterfaceLanguage`（`InterfaceLanguage.swift`）统一承载语言选择，存储键 `app.interfaceLanguage`。
- **SwiftUI 侧**：`.environment(\.locale, ...)`。
- **AppKit 侧（托盘菜单等）**：必须用 `InterfaceLanguage.localized(_:)` / `localizedFormat(_:_:)`，内部显式 `Bundle(path: .lproj)` 查表。
  - 不能用 `String(localized:locale:)`：那个 `locale` 只影响格式化，**不改变查表**。
  - 也不能靠 `Text(String)` 二次本地化：传入 `String` 后不会再查表。

---

## 7. 单例与窗口约束

- 主窗口用 `Window(id: "main")` 而非 `WindowGroup`（后者每次 `openWindow` 可能新建）；去掉 ⌘N。
- 托盘"显示主界面"先聚焦已有窗口（`NSApp.windows` 中 `canBecomeMain && !NSPanel`），找不到才 `openWindow`。
- `applicationShouldTerminateAfterLastWindowClosed → false`：关窗口后驻留菜单栏。
- `KeyDisplayModel` / `KeyOverlayController` 各一份，由 `KKVisApp` 持有；`startMonitoring`（`guard eventTap == nil`）、`makePanelIfNeeded`（`if let panel`）防重入。
- **浮层订阅必须在 App 层建立**：`KeyOverlayController.observe(model:)` 在 `KKVisApp.init()` 里调用。若放在 `ContentView.onAppear`，窗口关闭后无人重建 `withObservationTracking`（one-shot），浮层将不再响应按键。
- **订阅必须包含 `displayStyle`**：切换显示模式时 `displayedKeys`/`groups` 等可能都不变，漏追踪它会导致浮层继续按旧模式渲染（曾出现"切到分组/Stage 仍按 keycaps 显示"）。
- **配置从 UserDefaults 读取**：`KeyOverlayConfiguration.load()` 读取与 `@AppStorage` 同一批键；`KeyOverlayController` 监听 `UserDefaults.didChangeNotification` 刷新浮层，因此配置不依赖设置窗口是否打开。UserDefaults 是显示模式的权威来源，`refreshFromDefaults()` 会把它同步回 `model.setDisplayStyle`（托盘改模式时窗口可能没开）。
- **托盘菜单的 UserDefaults 通知也要过滤**：`StatusBarController.observeChanges()` 只在 `MenuSignature`（`overlay.displayStyle` + `app.interfaceLanguage`）变化时才 `rebuildMenu()`；捕获状态变化由 `observeMonitoring()` 单独驱动。否则拖滑块、系统写窗口 frame 等无关 defaults 通知都会重建整个 NSMenu。
- 模式/配置切换用 `scheduleUpdate(..., force: true)` 跳过 33ms 固定窗口节流，立即生效。
- **event tap 断档要重建，不能只 `tapEnable`**：SIGSTOP / secure input 后旧 port 的 `CGEvent.tapIsEnabled` 会误报 true，实际收不到事件。`reenableEventTap` 先作废断档期间的 pressed 状态（keycaps 同时移除对应显示键），再 teardown + 重建；重建失败按 1s/10s 重试。secure input 不发 disable 回调，用 0.25s 的 `IsSecureEventInputEnabled` 健康检查，结束后延迟 1s 重建。keycaps 另有 1s watchdog 清理“已松开且超过 `releaseDuration`”的显示键，并用连续两次 `CGEventSourceKeyState(.combinedSessionState, key:)` 对账 pressed（Fn 63 跳过）；`setDisplayStyle` 会清 `pressedKeyCodes`。
- **系统快捷键重放要去重**：⌘Space 触发的 Spotlight / Siri 会在原始 keyUp 后约 2–3ms 以**另一个进程**（`eventSourceUnixProcessID` 不同）重放一对 keyDown/keyUp（只对短按触发；长按 600ms 没有）。不过滤的话 group/stage 会把同一个 `⌘␣` 显示两遍（⌘A 等普通组合不会重放）。`handle` 记录每个键最近一次被接受的 keyUp 的事件 `event.timestamp` 与 source PID；100ms 内同 keyCode 的 keyDown 若时间戳在窗口内且来源进程不同 → 直接忽略（后续重放的 keyUp 因 pressed 不含它自然被忽略）。`flagsChanged` 的 `handleModifier` 调用不带时间戳，不参与。
- **NSPanel 不能在 App.init 阶段创建**：`NSApplication` 单例此时尚未就绪，创建 `NSPanel` 会触发
  `More than one NSApplication instance was created` 警告。用 `KeyOverlayController.allowPanelCreation()`
  门控，`makePanelIfNeeded()` 在未放行时返回 nil（`update()` 直接跳过），放行时机为窗口 `onAppear`。
- `observedModel` 用**强引用**（不用 weak）：否则窗口销毁后 model 被释放，订阅链断开。
- 关闭设置窗口 → 隐藏而非销毁：`AppDelegate.installCloseToHide` 用 `WindowDelegateProxy` 转发原 delegate 并拦截 `windowShouldClose`，返回 false + `orderOut`。
- `KeyOverlayController` 在设置窗口首次出现时订阅 `KeyDisplayModel` 的状态变化；浮层刷新不依赖设置窗口持续打开。
- 主窗口**禁止全屏**：`collectionBehavior` 去 `.fullScreenPrimary` 加 `.fullScreenNone`、禁用 zoom 按钮，并删除菜单「进入全屏幕」项。
  - 窗口只配置一次（`configuredWindows` 集合去重）：重复改 `collectionBehavior` / 按钮状态会在布局期触发
    `layoutSubtreeIfNeeded on a view which is already being laid out`。
- **`ENABLE_APP_INTENTS_METADATA_GENERATION = NO`**：App 不使用 App Intents，关掉后启动时不再输出
  `connection to service named com.apple.linkd.autoShortcut` 系列日志。
- `com.apple.controlcenter` / `FBSWorkspaceScenesClient` 相关日志在别的 App 全屏时出现，属系统噪音，与本项目无关。
- `stageMaxCharacters == 30 → 100` 的历史迁移用 `overlay.stageMaxCharactersMigrated` 标记，只执行一次。

---

## 8. 性能要点

- `trimStageCharacters()`：只测一次总宽，循环内累减被移除字符的宽度（O(n²) → O(n)）。
- grouped 宽度缓存 `groupWidthCache: [UUID: CGFloat]`：按键时用「缓存宽度 + 新键宽度 + 间距」估算，追加后增量写回。**增量更新必须知道这次是不是真的合并**（`appendGroupedKey` 传 `mergedFromKey`）：不能只凭「相邻 keyCode 相同」判断合并——`characterMode == .modified` 时 shift/unshift 是独立键，关闭 `collapseRepeatedKeys` 时也不合并，否则会漏算新增键的宽度。`KeyWidthCacheKey.pressCount` 也不能截断（曾截到 99，导致 ×99 / ×100 共用一条宽度缓存）。失效：字符模式 / 字体 / 模式切换 / 停止监听 / 气泡过期。
- `KeyOverlayFont.badgeNSFont(size:weight:)`：`×N` 徽章字体走缓存。
- 字体缓存有上限 `maxCacheEntries = 32`：拖动字号滑杆会产生大量组合，超过即清空重建。
- 内存基线：Release 常驻约 50MB（phys_footprint，峰值 ~74MB），几乎全是 SwiftUI/AppKit 运行时开销；实测长时间运行与频繁操作不增长，无泄漏。未创建浮层面板时约 10MB。
- **UserDefaults 通知需过滤**：`didChangeNotification` 也会因系统写入（窗口 frame 等）触发，`refreshFromDefaultsIfConfigurationChanged()` 比对配置签名后才刷新，避免无谓的强制重绘。
- 实测空闲 CPU 0.0–0.1%，Energy Impact Low。
- 面板更新用 **33ms 固定窗口节流**（最多 30fps）：窗口内只保留最新快照，窗口结束时渲染一次；首次出现/模式切换用 `force: true` 立即更新。**不要用 leading + trailing**：一组 keyUp/keyDown 会多渲染一次，实测 keycaps 反而多约 3 个点。
- **不要给按键追加做 SwiftUI 布局动画**：
  - grouped 的 `.animation(value: groups.map { $0.keys.count })` 让每次按键重跑整行布局，实测 grouped 50% → 16%；
  - stage 的 `.animation(value: keys)` 同理，40% → 14%；
  - 旧气泡上浮仍用 `.animation(value: groups.map(\.id))`（低频，观感需要）；按键气泡的淡入已取消（直接出现），淡出改为手动 opacity 动画（见第 4 节）。
- keycaps 面板尺寸**固定**为「屏幕可用宽度 − 2×edgeMargin」，内容按 `position` 水平对齐；键数变化不再 `setContentSize`，消除 `update` 内 `_oldPlaceWindow` → 同步 `layoutViewTree` 的整树布局（固定 vs 动态面板 A/B：约低 3 个点）。`NSHostingView.sizingOptions = []`。
- **观察合并**：`KeyDisplayModel.revision` 每次改变浮层内容 +1；controller 只观察 `revision` + `stageHasFilled` / `stageIsHidden` / `displayStyle`。不要再逐个观察 `displayedKeys` / `groups` / `pressedKeyCodes`（一次按键 2–3 次回调 + 主队列跳转）。新增会改显示状态的异步路径（过期、清空等）必须 `revision &+= 1`。
- `KeyLabel.stageWidth` 有 256 项字符宽度缓存（stage 追加/裁剪高频测量）。
- **触摸板回调不要直接触发 UI**：`TrackpadTouchFilter` 在 120Hz 回调里完成后台过滤，只有数量/显隐变化才 `DispatchQueue.main.async`；禁止每帧写 `@Observable` / bump `revision` / 调 SwiftUI。
- 性能回归用 `scripts/benchmark/benchmark.sh`（合成按键 + `ps cputime`），见 `scripts/benchmark/README.md`。需要终端「辅助功能」和 App「输入监控」；结果受后台负载影响 ±1–2 点，小差异要在同一会话交替 A/B。grouped 用 leading 对齐（左下/右下）比居中约低 1 个点，且变宽时左边缘固定、观感更稳。
- **浮层三种模式统一不使用外投影（阴影）**：keycaps 曾只在关闭按压效果时挂 shadow，实测 roll 8（8 键同时按住、60ms 轮换）press-off 场景 19.3% → 14.3%，收益约 5 个百分点；`KeycapShadowModifier` / `KeycapTheme.shadowColor` / stage 修饰键 `.shadow` 均已删除。若要恢复，做成独立开关、默认关。
- **不要用 `Text(AttributedString)` 来关闭 ligature**：实测反而更慢（AttributedString 渲染路径开销更大）。
  按键都是单字符，出现连字的概率极低，保持 `Text(String)` 即可。
- **定时器一律用 `DispatchWorkItem` + `asyncAfter`，不要用 `Task` + `Task.sleep`**：
  高频按键时每次事件都会 cancel/新建 Task（释放计时、stage 清空、group 过期、面板节流），
  Swift 并发任务对象有显著分配与调度开销，实测会让 CPU 明显偏高。
  仅"屏幕参数变化合并"这种低频场景保留 Task。
- **不要无条件 `setFrameOrigin`**：全屏切换会改变 `visibleFrame`（菜单栏/Dock 隐藏），
  每次更新都移动会让面板跳一下。`position()` 仅在位置变化 ≥ 0.5pt 时才移动。
- **全屏/Dock 动画期间暂停重定位**：监听 `NSApplication.didChangeScreenParametersNotification`，
  置 `isScreenAnimating = true` 并延迟 0.35s 再统一对齐，避免动画过程中反复跳动。

---

## 9. 代码结构

| 文件 | 职责 |
|---|---|
| `KKVisApp.swift` | App 入口、`AppDelegate`（单窗口、禁全屏、关窗不退出） |
| `ContentView.swift` | 设置界面（多个 `xxxSection` + `SettingsLifecycleModifier` / `PermissionAlertModifier`） |
| `InterfaceLanguage.swift` | 界面语言选择与 AppKit 侧本地化 helper |
| `KeyDisplayModel.swift` | 事件监听、`handle` 分发、grouped/stage 逻辑、Task 调度 |
| `KeyOverlayConfiguration.swift` | 配置结构、枚举、`KeycapTheme` 色板 |
| `KeyOverlayLayout.swift` | 几何计算、屏幕解析 |
| `KeyLabel.swift` | `KeyOverlayFont` + keyCode → 字符映射 |
| `KeyOverlayController.swift` | `KeyOverlayPresentation` + NSPanel 管理 + `KeyOverlayView` |
| `KeycapsOverlayView.swift` / `GroupedOverlayView.swift` / `StageOverlayView.swift` | 三种模式视图 |
| `TrackpadTouchSupport.h/.c` | 私有 MultitouchSupport 的 C 隔离层（dlopen、Finger 结构、设备启停） |
| `TrackpadTouchMonitor.swift` | 触摸监视生命周期、120Hz 后台过滤、主线程发布、唤醒重启 |
| `TrackpadFingerIcon.swift` | 1–4 指矢量图标视图（template tint / original）；`OverlayIconTint` 共享着色类型 |
| `TrackpadIconArtworkMode.swift` | convert.sh 生成的资源模式（preservesColors） |
| `MouseClickIcon.swift` | 鼠标左键/右键/左右键图标视图（template tint / original） |
| `MouseClickIconArtworkMode.swift` | 鼠标 convert.sh 生成的资源模式（preservesColors） |
| `StatusBarController.swift` | 菜单栏图标与菜单 |

项目使用 `project.pbxproj`（**Xcode 27 项目格式，`objectVersion = 110`**），源目录采用 `PBXFileSystemSynchronizedRootGroup`（`path = kkvis`）同步，新增 `.swift` 无需修改项目文件。

性能回归工具在 `scripts/benchmark/`（`benchmark.sh` + `kkdriver.swift`，见该目录 README）。

> **工具链统一为 Xcode 27.2**：本地开发、CI（`runs-on: xcode-27`，arm64 macOS 27 镜像，固定 `/Applications/Xcode_27.2.app`）都是 27.2。
> 不再维护 Xcode 26 兼容：工程格式、`.icon` 编译、CI 命令都按 Xcode 27 走，不要为旧版 Xcode / 旧 macOS 加分支或兜底。
> 工程格式由 Xcode 27.2 管理（`LastUpgradeCheck = 2700`）；不要再手动改成 77 / 2600 之类去迁就旧版 Xcode。
> 需要整体迁移格式时用：`xcodebuild -convert-project "Xcode 27.0" -project kkvis.xcodeproj`。
> （JSON 的 `project.xcproj` 格式只能在 Xcode 27.2+ 的图形界面切换，命令行转换只产出 pbxproj。）

**App 图标**：

- 图标源是 `kkvis/AppIcon.icon`（Icon Composer，macOS 26 Liquid Glass 样式），与 `Assets.xcassets` 一起交给 actool 编译。
  工程所有目标的 `MACOSX_DEPLOYMENT_TARGET = 14.0`，编译时会额外生成 `.icns` 回退，旧系统显示扁平图标。
- `kkvis/Assets.xcassets/AppIcon.appiconset/` 是给旧系统准备的回退图标（`kkvis.icns` + `icon_256.png`），
  `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`。
- 改了 `.icon` 后重新导出回退图标：
  ```bash
  xcrun actool kkvis/AppIcon.icon --compile /tmp/icon-out --app-icon kkvis --platform macosx \
    --minimum-deployment-target 14.0 --output-partial-info-plist /tmp/icon-out/p.plist --errors --warnings
  cp /tmp/icon-out/kkvis.icns kkvis/Assets.xcassets/AppIcon.appiconset/kkvis.icns
  sips -s format png /tmp/icon-out/kkvis.icns --out kkvis/Assets.xcassets/AppIcon.appiconset/icon_256.png
  ```

---

## 10. 已知遗留

1. stage 中同一会话内 ⌘ 按住松开再按住会追加第二个 ⌘ 图标（底部已有修饰键指示灯，冗余）。
2. grouped 单个按键本身超阈值时会略微超宽，无截断。
3. 关闭折叠时，`×N` 语义为"真实敲击次数"，长按不计次（有意保留）。
4. **keycaps 偶发滞留已有兜底**：tap 断档清 pressed + 重建、secure input 0.25s 健康检查、keycaps 1s watchdog + 物理键状态对账、`setDisplayStyle` 清 pressed。残余风险：`CGEventSourceKeyState` 对个别外设/键可能不准（Fn 已跳过）；短于 0.25s 的 secure input 仍可能漏检。详见 `.ai-docs/keycaps-stuck-key-investigation.md`。
5. 锁屏/解锁后浮层可能只在一个桌面显示（NSPanel 的 Space 绑定），未处理；见同一份调研报告。
