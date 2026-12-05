# Keycaps 浮层性能调查与后续方案

更新时间：2026-12-05

## 现象

快速滚动按键时，Release 构建的 KKvis 进程 CPU 会短时升高，用户在 Xcode 性能视图中观察到约 20%。初始假设是 keycap 视图频繁创建和移除，考虑过预创建 10 个 keycap 并复用。

## 已有采样

Time Profiler traces 保存在 `.trace`，不提交到仓库：

- `kkvis-keycaps.trace`：设置窗口仍打开，录制约 52 秒；关注区间 25–35 秒和 45–50 秒。
- `keycaps-close-setting-15-25s.trace`：设置窗口关闭后录制约 31 秒；关注区间 15–25 秒。

### 关闭设置窗口后的 trace

15–25 秒实际有样本的范围约为 15.714–24.989 秒（9.275 秒），共 1296 个 Time Profiler 样本。每个样本权重为 1 ms，约为 1.296 秒的采样 CPU 时间，即约 14% 的单核时间。该值是采样估计，不应直接等同于 Xcode CPU 视图的百分比。

样本调用栈中：

- `NSView` 布局相关帧约命中 618 个样本（约 48%）。
- `ViewGraphRootValueUpdater.render` 约命中 568 个样本（约 44%）；`NSHostingView.layout` 约命中 592 个样本（约 46%）。
- `KeyOverlayController.update` 约命中 225 个样本（约 17%）。
- `KeyDisplayModel.handle` 约命中 14 个样本；`scheduleRelease` 约 3 个，`expire` 约 2 个。
- `KeyOverlayController.makePanelIfNeeded` 约命中 11 个样本，`NSPanel` 初始化约 2 个样本；这段录制可能包含浮层首次懒创建，不完全代表稳态。
- `setContentSize` 仅命中 1 个样本；`_setFrameCommon` 命中 203 个样本。需要进一步确认窗口 frame 工作来自尺寸还是位置更新。
- 分配器相关的 `_xzm_xzone_malloc_tiny` 和 `_xzm_free` 分别命中约 16 和 11 个样本。Time Profiler 不是 Allocations，不能据此排除分配 churn。

以上帧命中数是**包含调用栈**统计，不是独占 CPU 百分比，各项彼此重叠，不能相加。

### 对首份 trace 的采样换算更正

首份 trace 的 25–35 秒有 186 个 1 ms 样本，约为 0.186 秒采样 CPU 时间 / 10 秒；45–50 秒有 150 个样本，约为 0.150 秒 / 5 秒。先前曾把“样本数 ÷ 秒数”误当成 CPU 百分比，分别误报为 18.6% 和 30%；正确的单核比例约为 1.9% 和 3.0%。首份 trace 包含较多等待/非目标工作，不适合作为滚键盘 CPU 基线。

## 当前判断

关闭设置窗口后，热点仍主要落在 AppKit/SwiftUI 的布局和渲染路径，并经过浮层控制器更新；目前没有足够证据认为按键事件处理、释放计时或堆分配是主要瓶颈。

因此**暂不采用固定 10 个 keycap 池**。SwiftUI `ForEach` 已通过 key id 协调视图；预建池可能常驻额外视图节点，但不一定减少按键状态改变引发的布局、渲染或面板 frame 更新。需要先用 Allocations 证实对象 churn，再评估池化。

## 后续调查与整改顺序

1. **取得稳态基线**

   - 关闭设置窗口。
   - 先按键一次，让懒创建的浮层完成初始化；等待短暂稳定后再录 10–15 秒滚键区间。
   - 同时记录相近时长的空闲区间和 Xcode CPU 读数，保留 Time Profiler 1 ms 样本权重与选定时间范围。
   - 确认两个区间使用相同键序、节奏、屏幕和显示配置。
2. **细查浮层布局与窗口更新**

   - 从 `KeyOverlayController.update` 展开 `NSView layoutSubtreeIfNeeded` / `NSHostingView.layout` 调用栈，确认每次按键更新触发了哪些布局节点。
   - 分别检查 `KeyOverlayController.update` 中的 `setContentSize` 与 `position` 路径；当前 trace 命中 `_setFrameCommon` 较多，但 `setContentSize` 很少，不能仅凭当前数据认定是面板尺寸反复变化。
   - 若进一步采样确认重复 frame/layout invalidation 是热点，优先避免无变化时的窗口几何更新，并评估稳定面板尺寸是否符合现有 keycaps UX。
   - 相关代码：[KeyOverlayController.swift](../kkvis/KeyOverlayController.swift)、[KeyOverlayLayout.swift](../kkvis/KeyOverlayLayout.swift)。
3. **隔离按压效果的渲染成本**

   - 对比开启/关闭“按下时的立体效果”时的稳态 trace。
   - 注意关闭立体效果会启用阴影，不是单独关闭动画；若要得到干净结论，应在本地性能分支中分别隔离按压动画和阴影，并使用相同输入复测。
   - 相关代码：[KeycapsOverlayView.swift](../kkvis/KeycapsOverlayView.swift)。
4. **验证是否存在分配 churn**

   - 对同样的稳态滚键区间另录 Allocations，检查短命对象的分配频率、类型和是否来自 SwiftUI/keycap 更新。
   - 只有 Allocations 明确显示视图创建/销毁造成显著成本时，再制作池化原型与当前实现 A/B；不能仅凭 CPU 总值决定引入对象池。

## 验收原则

- 使用相同 Release 构建、屏幕、输入序列和采样时长比较基线与修改版。
- 分开报告采样 CPU 时间、Xcode CPU 读数和调用栈命中率，避免将 inclusive frame 百分比相加。
- 优化后验证按下动画、同键计数、按键释放和浮层定位无回归。
- 未完成上述归因前，不为性能猜测引入常驻 keycap 池或固定槽位行为。
