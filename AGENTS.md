# kkvis 按键显示维护方案（AGENTS.md）

本文档记录 kkvis 按键可视化工具中“按键显示字符串”的维护策略、已知问题及改进方案。任何对 `KeyDisplayModel`、`KeyOverlayLayout` 及各 Overlay 视图的修改，都应先对照本文档。

---

## 1. 当前维护策略

核心状态都在 `KeyDisplayModel`：

- `pressedKeyCodes: [UInt16]` —— 当前物理按下的按键集合（真理来源）。
- `displayedKeys: [DisplayedKey]` —— 要渲染到界面上的按键列表，每项含 `keyCode`、`isModified`、`pressCount`、`id`。
- `stageLoggedModifierKeyCodes: Set<UInt16>` —— stage 模式下已记录的修饰键（用于去重）。
- 各模式下的定时任务（`releaseTasks`、`groupClearTask`、`stageClearTask` 等）。

### 三种显示模式的当前行为

#### keycaps（独立键帽）
每个按键对应一个独立气泡。按下时追加或更新 `pressCount`；松开后 `releaseDuration` 秒移除该按键；全部松开时清空。相对简单，问题较少。

#### grouped（按键分组）
所有按键收集到同一个气泡。
- 按下**修饰键**：直接 `displayedKeys.append(key)`，把修饰键当普通按键追加。
- 按下**普通按键**：先调用 `appendGroupedModifiers()`，根据当前 `pressedKeyCodes` 中的修饰键，在结尾追加修饰键图标（靠 `suffix` 做去重），再追加普通按键。
- 松开按键：只有**所有按键都松开**后，才 `scheduleGroupClear()` 在 `groupDuration` 秒后清空整个 `displayedKeys`。

#### stage（Stage）
单行滚动缓冲区，新字符推挤旧字符。
- 按下修饰键：`appendStageModifiers()` 追加修饰键，并记录到 `stageLoggedModifierKeyCodes` 去重。
- 松开修饰键：只从 `stageLoggedModifierKeyCodes` 移除，**不会从 `displayedKeys` 移除**。
- 超过 `stageMaxCharacters` 或宽度时，从开头 `removeFirst()` 推挤。
- `stageDuration` 无输入后清空所有。

---

## 2. 已知问题

| # | 模式 | 问题描述 | 根因 |
|---|------|----------|------|
| 1 | grouped | cmd+shift+A 时显示 ⌘ ⇧ A，松开 shift 后 shift 图标残留/消失不一致 | 修饰键松开时，`displayedKeys` 中已追加的修饰键不会被移除或更新 |
| 2 | stage | 与 grouped 相同，修饰键松开后图标残留 | `stageLoggedModifierKeyCodes` 只做去重记录，松开时不同步到 `displayedKeys` |
| 3 | grouped | 按键超出屏幕宽度时，在同一个气泡内直接换行，视觉丑陋 | `KeyOverlayLayout.groupedRows()` 会在超出宽度时换行到同一气泡下一行 |
| 4 | grouped | 修饰键可能被追加两次（按下修饰键时直接 append，按下普通按键时 appendGroupedModifiers 再追加），依赖脆弱的 `suffix` 去重，容易重复或错位 | 两套逻辑并行，没有单一事实来源 |
| 5 | grouped/stage | 修饰键显示与物理按键状态脱节，显示字符串不是“当前按下的按键”的准确反映 | `displayedKeys` 是事件流式追加，松开时不同步移除 |

---

## 3. 设计原则

1. **单一事实来源**：`pressedKeyCodes` 是物理按键状态的唯一来源，`displayedKeys` 是基于此派生的显示状态，两者应保持一致。
2. **修饰键同步**：修饰键（cmd/shift/option/control）按下时显示，松开时应从显示中移除（实时状态模式）；或者明确作为“输入历史快照”保留直到整个气泡/行清空。不能半残留。
3. **模式隔离**：三种显示模式各自维护独立的显示策略，但修饰键的处理逻辑应统一。
4. **分组模式不换行**：超出屏幕宽度时，不允许在同一气泡内换行。
5. **可配置**：溢出处理方式（推挤 / 新气泡上浮）应可通过配置选择。

---

## 4. 改进方案

### 4.1 grouped（按键分组）—— 核心修改（已确定方案 B）

**显示策略**：每次按下**非修饰键**时，以当前 `pressedKeyCodes` 中的修饰键 + 该按键，形成一个独立的 `KeyGroup`（一个气泡）。新的 KeyGroup 作为新气泡出现，旧的气泡往上推移，每个气泡持续 `groupDuration` 秒后淡出消失。

**数据结构**：
- 新增 `KeyGroup: Identifiable, Equatable`，包含 `id: UUID`、`keys: [DisplayedKey]`、`createdAt: TimeInterval`。
- `KeyDisplayModel` 新增 `groups: [KeyGroup]`，用于 grouped 模式的显示。
- 修饰键单独按下**不**创建新气泡，只作为后续普通按键的修饰部分被记录。
- 松开按键时，**不影响**已存在的 KeyGroup（历史快照保留，整个组作为一整块超时清空）。

**溢出处理**：不允许同一气泡内换行。单个气泡内按键水平排列，超出宽度时截断或推挤（单气泡内不换行）。多个气泡垂直堆叠，新的在下方（或上方，视布局决定），旧的往上推移。

**具体修改**：
- 移除 `appendGroupedModifiers()`，改为按下普通按键时基于当前 `pressedKeyCodes` 创建新的 `KeyGroup`。
- 新增 `scheduleGroupExpiration(for:)` 为每个 KeyGroup 设置独立过期定时器。
- `KeyOverlayLayout.groupedRows()` 移除或重构为多气泡垂直堆叠布局。
- `GroupedOverlayView` 支持多个气泡，垂直堆叠，添加上浮动画。

### 4.2 stage（Stage）—— 核心修改

**显示策略**：保持单行滚动缓冲区，新按键推入右侧，旧的从左侧被挤出。修饰键作为输入历史的一部分显示，松开后不立即移除（保留历史），直到被新字符推挤或超时清空。

**具体修改**：
- 松开修饰键时，不再从 `stageLoggedModifierKeyCodes` 单独移除导致显示不一致；改为按下时追加，松开时保留，由推挤机制自然淘汰。
- 保留 `stageMaxCharacters` 和宽度推挤逻辑。

### 4.3 keycaps（独立键帽）—— 保持现状

无重大改动，仅需确保修饰键作为独立键帽时，松开后按 `releaseDuration` 移除。

---

## 5. 文件修改清单（预计）

1. `kkvis/KeyDisplayModel.swift`
   - 重构 `handle(keyCode:isDown:isModified:)` 中的 grouped/stage 分支。
   - 重写或移除 `appendGroupedModifiers()`、`appendStageModifiers()`。
   - 新增基于 `pressedKeyCodes` 重新派生 `displayedKeys` 的方法。
2. `kkvis/KeyOverlayLayout.swift`
   - 修改 `groupedRows()`，去掉换行，改为单行推挤或多气泡。
   - 相应调整 `size(for:configuration:)`。
3. `kkvis/GroupedOverlayView.swift`
   - 如采用方案 B（新气泡上浮），需要重构为多气泡布局并添加动画。
4. `kkvis/KeyOverlayController.swift`
   - 如布局方式改变，可能需要调整面板大小计算和定位。

---

## 6. 验收标准

- [ ] grouped 模式下，cmd+shift+A 按下时显示 ⌘ ⇧ A；松开 shift 后，shift 图标正确移除，只剩 ⌘ A（或按实际按下状态显示）。
- [ ] stage 模式下，修饰键松开后图标不异常残留，与 grouped 行为一致。
- [ ] grouped 模式下，按键超出屏幕宽度时，**不**在同一气泡内换行。
- [ ] 修饰键不会重复追加，显示字符串始终与 `pressedKeyCodes` 一致。
- [ ] 三种模式切换时，`displayedKeys` 被正确重置，无残留。

---

## 7. 已确认决策（2025-11 实施，v2 修正）

1. grouped 模式：**气泡是累积行（日志滚屏）语义**，不是"每个组合键一个气泡"。
2. 触发新气泡的条件：当前气泡内容宽度 ≥ 屏幕可用宽度 × `groupWidthRatioPercent`（可配置百分比）。
3. 满气泡**冻结**并从下方消失/上浮，新建空气泡承接后续按键；旧气泡整体**上浮**（新气泡在下方，旧的往上推）。
4. 修饰键：按 ⌘ 后按 A 显示 `⌘ A`；cmd 仍按着再按 B → `⌘ A B`（同一气泡内累积，不是 `⌘ A` + `⌘ B`）。
5. 每个气泡**每次被追加按键时重置存活计时**：只要还在这个气泡里打字，它就不断续期、不会中途消失；停止输入该气泡 `groupDuration` 秒后才淡出。已冻结的旧气泡不再续期，按最后一次追加时刻计时。
6. 同键连续按下保留 `A×3` 计数徽章。
7. 动画：新气泡从底部淡入，旧气泡上浮 + 淡出。

## 8. 实际实现（当前代码，v2）

### 8.1 KeyDisplayModel
- `KeyGroup { id, keys: [DisplayedKey], createdAt }`，`groups: [KeyGroup]`。
- **只有一个"当前活跃气泡"** 接收按键（`groups.last`，当其未冻结时）；其余气泡只等待过期。
- grouped 按下修饰键：只记 `pressedKeyCodes`，不建泡、不追加。
- grouped 按下普通键：
  1. 若带修饰键（`activeModifiers` 非空）→ **一律新建气泡**（每个组合独立，如 ⌘A ⌘C ⌘D 分别为三个气泡）；否则若 `groups.last` 不存在、已"满"（宽度 ≥ 阈值）、或 `groups.last` 是带修饰键前缀的组合气泡 → 新建 `KeyGroup`。
  2. 向当前气泡的 `keys` 追加：若与末位同 keyCode 且同 isModified → `pressCount + 1`（`A×3`）；否则追加新 `DisplayedKey`。
  3. 若气泡刚创建且当前有修饰键 → 先把修饰键（按 `groupedTextModifierKeyCodes` 顺序）追加进气泡。
- grouped 松开任意键：只更新 `pressedKeyCodes`，不影响已有气泡（历史快照）。
- 每个气泡独立过期 Task。**每次向气泡追加按键都会 cancel 并重建该气泡的过期 Task**（续期），因此活跃气泡不会中途消失；停止输入 `groupDuration` 秒后才移除。冻结后的旧气泡不再续期。
- 修饰键前缀：仅在气泡"首次收到按键"时写入一次；每个新气泡会重新带上当时按住的修饰键。修饰键按 ⌃ ⌥ ⇧ ⌘ 惯例顺序排列（`sortedModifiers`）。

### 8.2 stage
- 修饰键单独按下只记 `pressedKeyCodes`，不追加任何内容。
- 按下普通键时，把"当前按住的修饰键（按 ⌃ ⌥ ⇧ ⌘ 惯例顺序）+ 该键"作为**一个完整快照**一次性追加（`appendStageCombo`）。
- 松开任何键都不从 `displayedKeys` 移除，历史快照保留，仅由 `stageMaxCharacters`/宽度推挤或超时清空。
- `stageTextModifierKeyCodes` 现在包含 shift（56/60），因此 `⌘⇧A` 会完整显示 `⌘ ⇧ A`，松开 shift 后不消失。
- 同键连打（无修饰键前缀）仍合并为 `×N`；移除旧的 `stageLoggedModifierKeyCodes` 去重集合。
- `visibleKeys` 的 shift 过滤只在 keycaps 模式生效；stage/grouped 不过滤，避免松开其它修饰键后 shift 消失。
- 普通键只会并入"纯普通键气泡"（不以修饰键开头），不塞进 `⌘A` 这类组合气泡。

### 8.2.1 字符显示规则（isModified / hasNonShiftModifier）
`DisplayedKey` 有两个相关标志：
- `isModified`：仅 ⇧ shift / caps lock 是否按下（`maskShift` / `maskAlphaShift`）。
- `hasNonShiftModifier`：是否按住 ⌘ / ⌃ / ⌥（`maskCommand` / `maskControl` / `maskAlternate`）。

`KeyLabel.name(for:mode:)` 的优先级：
1. **含非 shift 修饰键**（`hasNonShiftModifier`）→ 字母大写、其它字符原样：`⌘1 → 1`、`⌘a → A`、`⌘⇧1 → 1`、`⌘⇧a → A`。
2. **只有 ⇧ shift**（`isModified` 且无 hasNonShiftModifier）→ 上档符号：`⇧1 → !`、`⇧a → A`、`⇧= → +`。
3. **无修饰** → 由 `characterMode` 决定大小写（全大写 / 全小写 / 跟随 Modifier），符号原样。

气泡/Stage 中修饰键前缀的显示（**关键规则，勿简化**）：
- **只有 shift 参与时**（无 ⌘/⌃/⌥）→ shift 体现在字符本身（`⇧1 → !`、`⇧a → A`），**不写 ⇧ 图标**。
- **一旦含 ⌘/⌃/⌥** → 字符按"大写原样"显示，shift 无从体现，因此**所有修饰键全量写入**：`⌘⇧A` 显示 `⌘⇧A`，`⌃⌥⇧⌘A` 显示 `⌃⌥⇧⌘A`。此时 shift 前缀必须保留。
- grouped：含非 shift 修饰键的按键**强制独立成气泡**（⌘A、⌘C、⌘D 各一组）；仅 shift 或无修饰键时正常累积进当前气泡，按宽度换泡。
- stage：`appendStageCombo` 前缀规则与 grouped 完全一致；快照保留不因松键消失。

> 历史坑：曾把前缀简化为"只写非 shift 修饰键"，导致 `⌘⇧A` 显示成 `⌘A`（shift 丢失）。
> 正确判据是 `hasNonShiftModifier`：为真则写全部修饰键，否则只写非 shift 修饰键。

---


### 8.2.2 同键合并（×N）规则
同键连按合并为 `×N` 的条件（grouped 与 stage 一致）：
1. 与当前气泡/历史末位是**同一 keyCode**；
2. `hasNonShiftModifier` 相同（⌘/⌃/⌥ 组合自成身份，不参与合并）；
3. 字符模式为「跟随 Modifier」时，`isModified` 也须相同（区分 `1` 与 `!`）；其它模式不比较大小写。

补充：
- **仅 shift 不阻止合并**：`⇧1` 连按显示 `!×N`（原先 stage 因 `activeModifiers.isEmpty` 门槛被跳过，导致 `!` 不合并、与 grouped 不一致，已修正）。
- **含 ⌘/⌃/⌥ 的组合不合并**：`⌘1` 连按是三个独立的 `⌘1`，因为每次都带图标前缀、属于独立组合。
- 该判断在 grouped 与 stage 中保持同一套条件，避免两边行为分叉。

### 8.2.3 折叠开关（collapseRepeatedKeys）
设置项 `overlay.collapseRepeatedKeys`（默认 `true`），仅在 grouped / stage 生效，keycaps 不受影响：
- **开**（默认）：连续同键折叠为 `A×3`（仍受 8.2.2 的条件约束）。
- **关**：不折叠，`A A A` 逐个独立显示。
- 实现：两处合并条件最前面加 `collapseRepeatedKeys` 短路判断。
- **auto-repeat 天然被过滤**：`handle` 开头的 `guard !pressedKeyCodes.contains(keyCode) else { return }` 会挡掉按住不放时系统持续发送的 keyDown，因此长按只算一次按键，不会刷屏（两种折叠状态下行为一致）。
- 因此折叠开关只影响"真实多次敲击"（按下-松开-按下），不影响长按：
  - 按住 `A` 两秒 → 折叠开/关都只显示 `A`。
  - 敲 `A` 三次 → 折叠开显示 `A×3`，折叠关显示 `A A A`。
- 该行为为**有意保留**的最终语义（`×N` 表示真实敲击次数，而非长按重复次数）。

---

### 8.3 布局与视图
- `KeyOverlayLayout.size(forGroups:)` / `groupWidth(for:)` / `bubbleHeight(for:)` / `groupedMaxWidth(ratioPercent:...)` / `groupWidth(forKeys:...)`。
- 宽度阈值：`屏幕可用宽度 × groupWidthRatioPercent%`（`groupedMaxWidth`）。
- `GroupedOverlayView`：`VStack` 垂直堆叠（新气泡在下）；`GroupedBubble` 单行水平排列，**永不换行**。
- 动画：**只用 `.opacity` 转场**（插入淡入、消失原地淡出）。旧气泡"上浮"由 VStack 布局自然产生，不再用 `.move(edge: .top)`，避免消失瞬间跳到容器顶部。
- 定位：面板尺寸固定后，`position()` 每次算出相同坐标，不跳动；`previousMinY` 固定底边逻辑保留但仅在尺寸变化（模式/字号）时生效。
- 换泡阈值留 8% 安全边距（`effectiveMaxWidth = groupedMaxWidth * 0.92`），避免渲染略宽于测量值时气泡贴边来回挤压。
- 面板锚点：grouped 模式高度变化时固定底边（`previousMinY`），面板向上生长，保证"新泡在下、旧泡上浮"观感稳定。
- **字距**：新增 `groupedSpacing(between:and:fontSize:)` = `fontSize * 0.18` 基础字距 + 修饰键额外 6pt。原先普通字符间距为 0，导致字符挤在一起看不清。`groupWidth`/`groupWidth(forKeys:)` 与渲染都复用此函数，保证"计算宽度 = 渲染宽度"。
- **不压缩**：每个 key 加 `.fixedSize()`，`GroupedBubble` 的 `HStack` 加 `.fixedSize(horizontal: true)`，防止 SwiftUI 在面板宽度不足时压扁文字造成重叠。
- **去除双重 padding**：外层 `GroupedOverlayView` 不再加 padding（各气泡自带上内边距），`size(forGroups:)` 只累加"气泡宽度 + 气泡间距"。
- **对齐方式**：`OverlayPosition` 新增 `horizontalAlignment` / `verticalAlignment`。分组气泡的 `VStack` 用所选位置的水平对齐，`KeyOverlayView` 与 `GroupedOverlayView` 外层 frame 用 `Alignment(horizontal:vertical:)` 对齐，因此配置"居中/靠右"时气泡整体也居中/靠右，而不是一律左对齐。
- **面板尺寸固定**：`size(forGroups:)` 宽度 = 屏幕可用宽度 × 最大宽度占比；高度 = `groupedMaxVisibleBubbles`（4）× 单气泡高度 + 间距，**不随实际气泡数量变化**。气泡在固定高度容器内**底部对齐**，新气泡从底部插入、旧气泡向上堆叠；旧气泡到期原地淡出，剩余气泡位置完全不动（不会因面板变矮而下移）。
- `visibleGroups` 只返回最近 `groupedMaxVisibleBubbles` 个气泡（最新在末尾）。
- **字距**：`groupedSpacing` 基础系数调到 `fontSize * 0.18`（更早为 0.28，用户反馈偏宽）。

### 8.3.1 keycaps 立体按压效果（keycapPressEffect）
设置项 `overlay.keycapPressEffect`（默认 `true`），仅 keycaps 模式。

结构（`ZStack(alignment: .top)`，三层，圆角统一为 `keySize * 0.25`）：
1. **底层**：整块不透明中灰 `RoundedRectangle`（`Color(white: 0.42)`）——比深色主体亮一档，像键帽侧壁。**
   （不要用半透明白：会和桌面背景混色，浅背景下月牙"消失"。）
2. **上层**：深色主体 `black.opacity(0.72)`，高度 = `keySize - depth`，圆角不变。
   → 底部因此露出一道**随圆角自然收窄的月牙**（inset 在键帽内、紧贴下沿），不是一根矩形长条。
3. **文字**：居中于深色主体，`offset(y: -depth/2)`，即静止略偏上、按下回到正中。

- 静止 `depth = min(3, keySize*0.09)`；按下 `depth = 0`（两层重合，月牙消失）。
- 整个键帽被 `.clipShape` 裁成圆角矩形，外层描边不变。
- **外投影只在"关闭立体效果"时保留**：开启立体效果时 `shadow.opacity = 0`，否则投影从底边往下投 3px 会盖住月牙（浅色背景下尤其明显）。
- 方块外框尺寸和位置**始终不变**，效果全在内部，不影响相邻键帽。
- 动画 `.easeOut(duration: 0.07)`；松开后 `pressedKeyCodes` 移除该键 → 立刻弹起，同时按 `releaseDuration` 保留显示。

> 历史坑：最初用 `background(alignment:.bottom)` 画一条 `frame(height:)` 的亮色矩形，圆角与键帽不匹配，看起来像"等宽伸出圆角边界的棍子"。
> 正确做法是上面这种"两层完整圆角矩形，上层矮 depth"的 inset 月牙。

### 8.3.2 keycaps 键帽配色主题（KeycapTheme）
设置项 `overlay.keycapTheme`（`dark` / `light`，默认 `dark`），仅 keycaps 模式，下拉框位于 keycaps 专属设置区。

- 色板集中在 `KeycapTheme` 扩展：`bodyFill`（主体）、`sidewallFill`（底部月牙）、`textColor`（字符）、`strokeColor`（描边）、`shadowColor`（关立体效果时的投影）。
- 深色：主体 `black@0.72`、月牙 `white 0.42`、字符白、描边 `white@0.22`。
- 浅色：主体 `white 0.97`、月牙 `white 0.78`、字符 `white 0.12`、描边 `black@0.16`。
- stage / grouped 不做主题切换（它们是深色浮层语义，亮色需整套重刷，暂不支持）。

### 8.4 ContentView
- 大 ViewBuilder 拆分为多个 `var xxxSection`，生命周期逻辑放到 `SettingsLifecycleModifier` / `PermissionAlertModifier`。
- 统一 `pushOverlayUpdate()` / `syncModelWithConfiguration()` / `prepareStageCharacterLimit()`。
- grouped 设置区新增"气泡最大宽度占比"滑杆（`overlay.groupWidthRatioPercent`，默认 40%，范围 20–100）。

## 8.5 代码结构（2025-11 拆分）

原 `KeyOverlayController.swift`（726 行）与项目 `MyApp` 已拆分/改名：

| 文件 | 职责 |
|---|---|
| `KKVisApp.swift` | `@main struct KKVisApp: App`（原 `MyApp`） |
| `KeyOverlayConfiguration.swift` | `OverlayPosition` / `KeyCharacterMode` / `KeyDisplayStyle` 枚举 + `KeyOverlayConfiguration` 结构 |
| `KeyOverlayLayout.swift` | 全部几何计算（stage/grouped/keycaps 尺寸、间距、宽度阈值） |
| `KeyLabel.swift` | `KeyOverlayFont`（字体缓存/回退）+ `KeyLabel`（keyCode→字符映射、显示规则、宽度） |
| `KeyOverlayController.swift` | `KeyOverlayPresentation`（@Observable 视图状态）+ `KeyOverlayController`（NSPanel 管理）+ `KeyOverlayView` |
| `KeyDisplayModel.swift` | 事件监听、`handle` 分发、grouped/stage 逻辑、Task 调度（未拆分） |
| `KeycapsOverlayView.swift` / `GroupedOverlayView.swift` / `StageOverlayView.swift` | 三种显示模式的视图 |
| `ContentView.swift` | 设置界面（已拆成多个 `xxxSection` + `SettingsLifecycleModifier`） |

- 去重：`groupedItemWidth(for:configuration:)` 委托给 `keyItemWidth(...)`；`groupWidth(for group:)` 委托给 `groupWidth(forKeys:)`。
- 项目为 **folder-based**（`{ "kind": "folder", "path": "kkvis" }`），新增 `.swift` 文件无需手改 `project.xcproj`。
- Scheme 由 `MyApp` 更名为 `kkvis`（`xcschemes/kkvis.xcscheme` + `xcschememanagement.plist` 同步）。

---

## 8.6 性能要点 & 系统托盘

### 性能
- `trimStageCharacters()`：只测量一次总宽，循环内按 `KeyLabel.stageWidth` 累减被移除的字符宽度，避免 O(n²) 全量重测（当 `stageMaxCharacters` 设到 100 时尤其重要）。
- grouped 气泡宽度缓存 `groupWidthCache: [UUID: CGFloat]`：按键时用「缓存宽度 + 新键宽度 + 间距」估算，追加后重测一次写回。失效时机：`setCharacterMode` / `setStageFont` / 模式切换 / 停止监听 / 气泡过期时清除对应项。
- `KeyOverlayFont.badgeNSFont(size:weight:)`：`×N` 徽章的系统字体走缓存，不再每次测量新建 `NSFont`。

### 系统托盘（StatusBarController）
- `NSStatusItem` + 菜单，条目：开始/停止捕获、显示模式（单选，写 `overlay.displayStyle`，靠 ContentView 的 `@AppStorage` + onChange 联动到模型）、显示主界面、退出。
- 由 `KKVisApp` 在窗口 `.task` 中懒创建一次（`guard statusBar == nil`）。
- **菜单栏图标随捕获状态变化**：捕获中 `keyboard`，停止时 `keyboard.badge.ellipsis` 且 `appearsDisabled = true`（变淡）。用 `withObservationTracking` 追踪 `model.isMonitoring`，变化后重新订阅一次（one-shot 语义）。均为 template image，自动适配深浅色菜单栏。
- Dock 图标不随状态变化（`.icon` 是构建期资源，运行时不做动态切换）。

### 多显示器
- 配置项 `overlay.screenTarget`（`OverlayScreenTarget`：`.followMouse` / `.screen(displayID:)`），默认 `.followMouse`。
- 统一入口 `KeyOverlayLayout.resolveScreen(target:mouseLocation:)`：
  - `.followMouse` → `NSEvent.mouseLocation` 命中的屏幕；未命中回退主显示器（`frame.origin == .zero`）。
  - `.screen(displayID)` → 按 `CGDirectDisplayID`（`NSScreen.displayID` 扩展）匹配；屏幕已断开回退主显示器。
- 存储值：`followMouse` 或 displayID 十进制字符串；非法/旧值一律回退 `followMouse`。
- **UI 展示**：字符串拼接 `显示器 N · 硬件名`（主屏为 `显示器 N（主屏幕）· 硬件名`）。序号用 `InterfaceLanguage.localizedFormat("显示器 %d", n)`，硬件名沿用 `NSScreen.localizedName` 原样拼接。标识一律用 displayID。
  - 注意：`Text(String)` 不会二次本地化，`String(localized:locale:)` 也不会切换查表 —— 所以这类带参数的文案统一走 `InterfaceLanguage.localizedFormat` / `localized`（显式 bundle 查表）。
- 本地化：`InterfaceLanguage`（`kkvis/InterfaceLanguage.swift`）统一承载语言选择。SwiftUI 侧靠 `.environment(\.locale:)`。
- **AppKit 侧（托盘菜单等）必须用 `InterfaceLanguage.localized(_:)`**：它按当前语言显式 `Bundle(path: .lproj)` 查表。
  - 不能用 `String(localized:locale:)`：那个 `locale` 只影响数字/日期格式化，**不改变查哪张表**，查表始终跟系统语言 —— 这是"英文模式下托盘仍是中文"的根因。
  - 验证方式：`Bundle(path: "<app>/Contents/Resources/en.lproj")!.localizedString(forKey: "停止捕获按键", value: nil, table: nil)` 应返回英文。
- App 显示名固定为 `KKvis`（`CFBundleDisplayName` 两种语言一致），窗口标题、设置页标题同步为 `KKvis`。
- `maximumOverlayWidth` / `groupedMaxWidth` / `size(forGroups:)` / `KeyOverlayController.position` 均基于解析结果，不再写死主屏。
- 用鼠标所在屏而非其它 App 的窗口所在屏：无需额外权限，且"在哪操作就在哪显示"符合直觉。
- `KeyDisplayModel.screenTarget` 会清 `groupWidthCache`（换屏后气泡宽度阈值需按新屏重算）。

### 窗口行为
- 主窗口禁止全屏：`AppDelegate.applicationDidFinishLaunching` 与 `NSWindow.didBecomeMainNotification` 中对非 `NSPanel` 窗口设置 `collectionBehavior = .fullScreenNone`，并禁用 zoom（绿色）按钮。

### 单例约束（重要）
- **主窗口必须唯一**：用 `Window("按键可视化", id: "main")` 而非 `WindowGroup`；`WindowGroup` 每次 `openWindow` 可能新建窗口。同时去掉 `⌘N`（`CommandGroup(replacing: .newItem)`）。
- 菜单栏"显示主界面"先查找已有主窗口（`NSApp.windows` 中 `canBecomeMain && !is NSPanel`）并聚焦/还原，找不到才 `openWindow`。
- `AppDelegate.applicationShouldTerminateAfterLastWindowClosed` 返回 `false`：关主窗口后 App 继续驻留菜单栏。
- `KeyDisplayModel` / `KeyOverlayController` 全局各一份，由 `KKVisApp` 持有；`startMonitoring`（`guard eventTap == nil`）、`makePanelIfNeeded`（`if let panel`）均有防重入保护。
- `StatusBarController` 注册的 `UserDefaults` 观察者在 `deinit` 中移除，避免泄漏。
- `stageMaxCharacters == 30 → 100` 的历史迁移用 `overlay.stageMaxCharactersMigrated` 标记，只执行一次（否则用户主动设 30 会被反复改回）。

---

## 9. 已知遗留 / 后续可优化

1. **stage 修饰键重复追加**：同一次 stage 会话内，⌘ 按住松开再按住会再追加一个 ⌘ 图标。Stage 底部已有常驻修饰键指示灯，上方追加图标信息冗余。
2. **panel 高度变化**：气泡数量变化时面板整体变高，`position()` 会重新定位；屏幕边缘可能跳变，可考虑固定锚点（底边固定向上生长）。
3. **单气泡极端宽度**：单个按键本身超过阈值时（如超长字符），气泡会略微超宽，暂无截断。
