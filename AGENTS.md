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

## 4. 布局与面板

- `KeyOverlayLayout` 承载全部几何计算。
- grouped 面板尺寸**固定**（宽 = 屏幕可用宽度 × 占比；高 = 4 个气泡槽位），气泡底部对齐，旧气泡原地淡出、剩余气泡不动。
- grouped 动画只用 `.opacity`；"上浮"由 VStack 布局产生，不用 `.move(edge:.top)`（会瞬移到顶部）。
- keycaps 立体效果：两层完整圆角矩形（上层矮 `depth`），底部露出月牙；**不用矩形条**（圆角不匹配会像一根棍子）。开启立体效果时不画外投影（会盖住月牙）。
- keycaps 主题 `KeycapTheme`：`bodyFill` / `sidewallFill` / `textColor` / `strokeColor` / `shadowColor`。仅 keycaps 支持，stage/grouped 固定深色。

---

## 5. 多显示器

- 配置 `overlay.screenTarget`：`.followMouse`（默认）/ `.screen(displayID:)`。
- 统一入口 `KeyOverlayLayout.resolveScreen(target:mouseLocation:)`，所有屏幕相关计算都走它；未命中/屏幕断开回退主显示器（`frame.origin == .zero`）。
- 用鼠标位置而非其它 App 窗口位置：无需额外权限。
- 标识用 `CGDirectDisplayID`（`NSScreen.displayID` 扩展）；UI 显示为 `显示器 N · 硬件名`。

---

## 5b. 首选字体菜单

- 数据由 `FontFamilyCatalog`（`KeyLabel.swift`）分组：**推荐字体**（`KeyOverlayFont.fallbackFamilies` 名字关键字命中的常见中文字体 + 已安装内置字体，PingFang SC 置顶）、**中文字体**（其余**字形覆盖常用汉字**的家族）、**其它字体**（按首字母二级菜单，非拉丁/数字归 `#` 放最后）。
- "中文字体"按 `CTFontGetGlyphsForCharacters` 探测字形，**不要退回家族名关键字**：`Hannotate SC`、`HarmonyOS Sans SC` 名字里没有提示词，而 `Noto Sans Batak` 沾了 "noto" 却不是中文字体。
- 全量探测约 1 秒：`FontFamilyCatalog` 只在设置窗口 `onAppear` 和 `NSFont.fontSetChangedNotification`（经 `AppDelegate` 转发为 `FontFamilyMonitor.didChange`）时重建，**不要在 body / 每次重绘里构造**。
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
- 模式/配置切换用 `scheduleUpdate(..., force: true)` 跳过 16ms 节流，立即生效。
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
- grouped 宽度缓存 `groupWidthCache: [UUID: CGFloat]`：按键时用「缓存宽度 + 新键宽度 + 间距」估算，追加后重测一次写回。失效：字符模式 / 字体 / 模式切换 / 停止监听 / 气泡过期。
- `KeyOverlayFont.badgeNSFont(size:weight:)`：`×N` 徽章字体走缓存。
- 字体缓存有上限 `maxCacheEntries = 32`：拖动字号滑杆会产生大量组合，超过即清空重建。
- 内存基线：Release 常驻约 50MB（phys_footprint，峰值 ~74MB），几乎全是 SwiftUI/AppKit 运行时开销；实测长时间运行与频繁操作不增长，无泄漏。未创建浮层面板时约 10MB。
- **UserDefaults 通知需过滤**：`didChangeNotification` 也会因系统写入（窗口 frame 等）触发，`refreshFromDefaultsIfConfigurationChanged()` 比对配置签名后才刷新，避免无谓的强制重绘。
- 实测空闲 CPU 0.0–0.1%，Energy Impact Low。
- 面板更新节流 33ms（30fps）：按键显示不需要 60fps，重绘次数减半后 grouped 从 38% 降到 23% 单核。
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
| `StatusBarController.swift` | 菜单栏图标与菜单 |

项目使用 `project.pbxproj`（**Xcode 27 项目格式，`objectVersion = 110`**），源目录采用 `PBXFileSystemSynchronizedRootGroup`（`path = kkvis`）同步，新增 `.swift` 无需修改项目文件。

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
