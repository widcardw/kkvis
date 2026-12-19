#if os(macOS)
import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
private final class KeyOverlayPresentation {
    var keys: [DisplayedKey] = []
    var pressedKeyCodes: [UInt16] = []
    var stageHasFilled = false
    var groups: [KeyGroup] = []
    var trackpadTouchCount = 0
    var touchBubble: TouchBubble?
    var mouseClickState: MouseClickState?
    var mouseBubble: MouseClickBubble?
    /// 面板尺寸由 controller 在 update 里算好；`KeyOverlayView.body` 只读它，
    /// 不再重复调用 `KeyOverlayLayout.size(for:)`。
    var panelSize: NSSize = .zero

    var configuration = KeyOverlayConfiguration(
        position: .bottomCenter,
        keycapsFontSize: 20,
        keycapsPadding: 8,
        groupedFontSize: 20,
        groupedPadding: 8,
        stageFontSize: 20,
        keycapSpacing: 6,
        edgeMargin: 36,
        releaseDuration: 0.5,
        groupDuration: 1.5,
        groupWidthRatioPercent: 40,
        stageDuration: 2,
        stageMaxCharacters: 12,
        stageWidth: KeyOverlayLayout.defaultStageWidth,
        stageHeight: KeyOverlayLayout.defaultStageHeight,
        stageIdleHideDuration: 60,
        characterMode: .uppercase,
        displayStyle: .keycaps,
        fallbackFontFamily: "PingFang SC",
        collapseRepeatedKeys: true,
        keycapPressEffect: true,
        keycapTheme: .dark,
        screenTarget: .followMouse,
        trackpadIndicatorEnabled: false,
        trackpadVisibleFingerCounts: [2, 3, 4],
        mouseClickIndicatorEnabled: false
    )

    var visibleKeys: [DisplayedKey] {
        // 仅 keycaps 模式在"跟随 Modifier"下隐藏单独按住的 shift；
        // stage 模式下修饰键作为历史快照的一部分，不做过滤（否则松开其它修饰键后 shift 会消失）。
        guard configuration.displayStyle == .keycaps, configuration.characterMode == .modified else {
            return keys
        }
        let hasOtherModifier = pressedKeyCodes.contains {
            [54, 55, 58, 59, 61, 62, 63].contains($0)
        }
        return hasOtherModifier ? keys : keys.filter { ![56, 60].contains($0.keyCode) }
    }

    var visibleGroups: [KeyGroup] {
        // 只显示最近的若干个气泡（最新在末尾），与面板固定槽位数一致。
        // 触摸/鼠标气泡各占一个槽位。
        let reserved = (touchBubble == nil ? 0 : 1) + (mouseBubble == nil ? 0 : 1)
        let limit = max(1, KeyOverlayLayout.groupedMaxVisibleBubbles - reserved)
        if groups.count > limit {
            return Array(groups.suffix(limit))
        }
        return groups
    }
}

@MainActor
@Observable
final class KeyOverlayController {
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var presentation = KeyOverlayPresentation()
    /// 面板刷新合并间隔。30fps 足够按键显示，且把 SwiftUI 重绘次数直接减半。
    /// （每次重绘的成本主要在 SwiftUI 视图树更新，而不是我们的计算。）
    private static let updateInterval: TimeInterval = 0.033
    @ObservationIgnored private var pendingUpdateWorkItem: DispatchWorkItem?
    /// 最近一次待渲染的快照。高频输入时只保留最新一份，中间态不渲染。
    @ObservationIgnored private var pendingUpdate: PendingUpdate?
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?
    @ObservationIgnored private var defaultsRefreshWorkItem: DispatchWorkItem?
    /// 屏幕参数（visibleFrame 等）变化期间（进入/退出全屏、切换分辨率）暂停重定位，
    /// 避免面板在动画过程中来回跳动。动画结束后再对齐一次。
    @ObservationIgnored private var screenChangeCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    /// 上次应用的配置，用于过滤无关的 UserDefaults 变更。
    @ObservationIgnored private var lastLoadedConfiguration: KeyOverlayConfiguration?
    /// 强引用：订阅链不能因为窗口销毁而断掉。
    /// controller 由 App 持有，与 model 同生命周期，不会循环释放。
    @ObservationIgnored private var observedModel: KeyDisplayModel?

    /// 幂等：重复调用不会重复建立订阅。
    func observe(model: KeyDisplayModel) {
        guard observedModel !== model else { return }
        observedModel = model
        observeModelChanges()
        observeDefaultsChanges()
    }

    /// 设置项变更（@AppStorage 写入 UserDefaults）时刷新浮层。
    /// 这样即使设置窗口关闭也不影响浮层使用最新配置。
    private func observeDefaultsChanges() {
        guard defaultsObserver == nil else { return }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleDefaultsRefresh()
            }
        }
    }

    /// UserDefaults 通知可能成串到达（系统写窗口 frame 等），合并到一次刷新。
    private func scheduleDefaultsRefresh() {
        defaultsRefreshWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.defaultsRefreshWorkItem = nil
            self?.refreshFromDefaultsIfConfigurationChanged()
        }
        defaultsRefreshWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem)
    }

    /// UserDefaults 的通知也会被系统写入（窗口 frame 等）频繁触发，
    /// 这里比对配置签名，只有真正相关的键变化才刷新浮层。
    private func refreshFromDefaultsIfConfigurationChanged() {
        let configuration = KeyOverlayConfiguration.load()
        guard configuration != lastLoadedConfiguration else { return }
        lastLoadedConfiguration = configuration
        applyConfiguration(configuration)
    }

    private func applyConfiguration(_ loaded: KeyOverlayConfiguration) {
        guard let model = observedModel else { return }
        var configuration = loaded
        // UserDefaults 是显示模式的权威来源（托盘与设置界面都写它），
        // 这里把它同步回 model，保证逻辑层与渲染层一致。
        if configuration.displayStyle != model.displayStyle {
            model.setDisplayStyle(configuration.displayStyle)
        }
        configuration.displayStyle = model.displayStyle
        if configuration.trackpadIndicatorEnabled != model.trackpadIndicatorEnabled {
            model.setTrackpadIndicatorEnabled(configuration.trackpadIndicatorEnabled)
        }
        if configuration.trackpadVisibleFingerCounts != model.trackpadVisibleFingerCounts {
            model.setTrackpadVisibleFingerCounts(configuration.trackpadVisibleFingerCounts)
        }
        if configuration.mouseClickIndicatorEnabled != model.mouseIndicatorEnabled {
            model.setMouseIndicatorEnabled(configuration.mouseClickIndicatorEnabled)
        }
        scheduleUpdate(
            keys: model.displayedKeys,
            groups: model.groups,
            pressedKeyCodes: model.pressedKeyCodes,
            stageHasFilled: model.stageHasFilled,
            stageIsHidden: model.stageIsHidden,
            trackpadTouchCount: model.trackpadTouchCount,
            touchBubble: model.touchBubble,
            mouseClickState: model.mouseClickState,
            mouseBubble: model.mouseBubble,
            configuration: configuration,
            force: true
        )
    }

    private func observeModelChanges() {
        guard let model = observedModel else { return }
        withObservationTracking {
            // revision 覆盖 displayedKeys / groups / pressedKeyCodes 的所有变化：
            // 一次按键只触发一次回调，而不是每个属性各触发一次。
            _ = model.revision
            _ = model.stageHasFilled
            _ = model.stageIsHidden
            // 必须一起追踪 displayStyle：切换显示模式时上面几个值可能都不变，
            // 漏掉它会导致浮层继续按旧模式渲染。
            _ = model.displayStyle
        } onChange: { [weak self] in
            // onChange 可能在任意线程触发；model 是 @MainActor，统一切回主线程处理。
            DispatchQueue.main.async {
                guard let self, let model = self.observedModel else { return }
                // 先重新订阅（one-shot 语义），再推送。
                self.observeModelChanges()
                // 配置只在 UserDefaults 变化时更新（见 refreshFromDefaultsIfConfigurationChanged），
                // 普通按键直接复用缓存，避免每次按键都读 20 个 UserDefaults 键。
                var configuration = self.lastLoadedConfiguration ?? KeyOverlayConfiguration.load()
                self.lastLoadedConfiguration = configuration
                let styleChanged = configuration.displayStyle != model.displayStyle
                configuration.displayStyle = model.displayStyle
                self.scheduleUpdate(
                    keys: model.displayedKeys,
                    groups: model.groups,
                    pressedKeyCodes: model.pressedKeyCodes,
                    stageHasFilled: model.stageHasFilled,
                    stageIsHidden: model.stageIsHidden,
                    trackpadTouchCount: model.trackpadTouchCount,
                    touchBubble: model.touchBubble,
                    mouseClickState: model.mouseClickState,
                    mouseBubble: model.mouseBubble,
                    configuration: configuration,
                    // 仅模式切换需要立刻生效；普通按键走 33ms 固定窗口节流合并，
                    // 否则高频输入时每个键都会触发一次完整重绘。
                    force: styleChanged
                )
            }
        }
    }

    /// 一次待执行的面板更新快照。
    private struct PendingUpdate {
        var keys: [DisplayedKey]
        var groups: [KeyGroup]
        var pressedKeyCodes: [UInt16]
        var stageHasFilled: Bool
        var stageIsHidden: Bool
        var trackpadTouchCount: Int
        var touchBubble: TouchBubble?
        var mouseClickState: MouseClickState?
        var mouseBubble: MouseClickBubble?
        var configuration: KeyOverlayConfiguration
    }

    func scheduleUpdate(
        keys: [DisplayedKey],
        groups: [KeyGroup],
        pressedKeyCodes: [UInt16],
        stageHasFilled: Bool,
        stageIsHidden: Bool,
        trackpadTouchCount: Int,
        touchBubble: TouchBubble?,
        mouseClickState: MouseClickState?,
        mouseBubble: MouseClickBubble?,
        configuration: KeyOverlayConfiguration,
        force: Bool = false
    ) {
        pendingUpdate = PendingUpdate(
            keys: keys,
            groups: groups,
            pressedKeyCodes: pressedKeyCodes,
            stageHasFilled: stageHasFilled,
            stageIsHidden: stageIsHidden,
            trackpadTouchCount: trackpadTouchCount,
            touchBubble: touchBubble,
            mouseClickState: mouseClickState,
            mouseBubble: mouseBubble,
            configuration: configuration
        )

        if force {
            pendingUpdateWorkItem?.cancel()
            pendingUpdateWorkItem = nil
            performPendingUpdate()
            return
        }

        // 固定窗口节流：同一窗口内只保留最新快照，窗口结束时渲染一次。
        // 与旧的"尾沿去抖"相比，不会因为事件间隔 < 33ms 而无限推迟（高频滚键时
        // 旧实现可能整段时间一次都不刷新，停手后补一大帧）；窗口内从不排第二个任务，
        // 所以一组 keyUp/keyDown 只会合并成一次更新（leading + trailing 会多渲染一次）。
        if pendingUpdateWorkItem == nil {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingUpdateWorkItem = nil
                self.performPendingUpdate()
            }
            pendingUpdateWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.updateInterval, execute: workItem)
        }
    }

    /// 执行最近一次快照；没有待执行内容时直接返回。
    private func performPendingUpdate() {
        guard let snapshot = pendingUpdate else { return }
        pendingUpdate = nil
        update(
            keys: snapshot.keys,
            groups: snapshot.groups,
            pressedKeyCodes: snapshot.pressedKeyCodes,
            stageHasFilled: snapshot.stageHasFilled,
            stageIsHidden: snapshot.stageIsHidden,
            trackpadTouchCount: snapshot.trackpadTouchCount,
            touchBubble: snapshot.touchBubble,
            mouseClickState: snapshot.mouseClickState,
            mouseBubble: snapshot.mouseBubble,
            configuration: snapshot.configuration
        )
    }

    func update(
        keys: [DisplayedKey],
        groups: [KeyGroup],
        pressedKeyCodes: [UInt16],
        stageHasFilled: Bool,
        stageIsHidden: Bool,
        trackpadTouchCount: Int,
        touchBubble: TouchBubble?,
        mouseClickState: MouseClickState?,
        mouseBubble: MouseClickBubble?,
        configuration: KeyOverlayConfiguration
    ) {
        // 只在值真的变化时赋值：presentation 是 @Observable，
        // 无脑赋值会让 SwiftUI 每次都重绘整个面板（高频按键时开销显著）。
        if presentation.configuration != configuration {
            presentation.configuration = configuration
        }
        if presentation.keys != keys {
            presentation.keys = keys
        }
        if presentation.groups != groups {
            presentation.groups = groups
        }
        if presentation.pressedKeyCodes != pressedKeyCodes {
            presentation.pressedKeyCodes = pressedKeyCodes
        }
        if presentation.stageHasFilled != stageHasFilled {
            presentation.stageHasFilled = stageHasFilled
        }
        if presentation.trackpadTouchCount != trackpadTouchCount {
            presentation.trackpadTouchCount = trackpadTouchCount
        }
        if presentation.touchBubble != touchBubble {
            presentation.touchBubble = touchBubble
        }
        if presentation.mouseClickState != mouseClickState {
            presentation.mouseClickState = mouseClickState
        }
        if presentation.mouseBubble != mouseBubble {
            presentation.mouseBubble = mouseBubble
        }
        let visibleKeys = presentation.visibleKeys
        let visibleGroups = presentation.visibleGroups

        if configuration.displayStyle == .stage, stageIsHidden {
            panel?.orderOut(nil)
            return
        }

        let hasContent: Bool
        if configuration.displayStyle == .grouped {
            hasContent = !visibleGroups.isEmpty
                || presentation.touchBubble != nil
                || presentation.mouseBubble != nil
        } else if configuration.displayStyle == .stage {
            hasContent = true
        } else {
            hasContent = !visibleKeys.isEmpty
                || presentation.trackpadTouchCount > 0
                || presentation.mouseClickState != nil
        }
        guard hasContent else {
            panel?.orderOut(nil)
            return
        }

        // 面板尺寸在创建/刷新 body 之前算好：KeyOverlayView 只读 presentation.panelSize。
        let panelSize: NSSize
        switch configuration.displayStyle {
        case .grouped:
            panelSize = KeyOverlayLayout.size(forGroups: visibleGroups, configuration: configuration)
        case .stage:
            panelSize = KeyOverlayLayout.size(for: visibleKeys, configuration: configuration)
        case .keycaps:
            // 固定宽度：键数变化不再 resize 窗口，避免 update 里的同步整树布局。
            panelSize = KeyOverlayLayout.keycapsPanelSize(configuration: configuration)
        }
        if presentation.panelSize != panelSize {
            presentation.panelSize = panelSize
        }

        // 启动早期（NSApplication 尚未就绪）不创建面板，直接跳过本次更新。
        guard let panel = makePanelIfNeeded() else { return }
        let previousMinY = panel.frame.minY
        let sizeChanged = panel.frame.size != panelSize
        if sizeChanged {
            panel.setContentSize(panelSize)
        }

        if let screen = KeyOverlayLayout.resolveScreen(target: configuration.screenTarget) {
            // 全屏切换动画期间 visibleFrame 会连续变化，此时跳过一次定位，
            // 由 screenParametersChanged 在稳定后统一对齐。
            if !isScreenAnimating {
                position(panel, on: screen, configuration: configuration)
            }
            // 分组气泡从上往下增长，为保持"新气泡出现在下方、旧气泡上浮"的稳定观感，
            // 高度变化时固定底边，让面板向上生长。
            if configuration.displayStyle == .grouped, sizeChanged, panel.isVisible {
                var frame = panel.frame
                frame.origin.y = previousMinY
                panel.setFrame(frame, display: false)
            }
        }

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func position(_ panel: NSPanel, on screen: NSScreen, configuration: KeyOverlayConfiguration) {
        let screenFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        let horizontalMargin = min(configuration.edgeMargin, max(0, (screenFrame.width - panel.frame.width) / 2))
        let verticalMargin = min(configuration.edgeMargin, max(0, (visibleFrame.height - panel.frame.height) / 2))

        let x: CGFloat
        switch configuration.position {
        case .topLeft, .centerLeft, .bottomLeft:
            x = screenFrame.minX + horizontalMargin
        case .topCenter, .center, .bottomCenter:
            x = screenFrame.midX - panel.frame.width / 2
        case .topRight, .centerRight, .bottomRight:
            x = screenFrame.maxX - panel.frame.width - horizontalMargin
        }

        let y: CGFloat
        switch configuration.position {
        case .topLeft, .topCenter, .topRight:
            y = visibleFrame.maxY - panel.frame.height - verticalMargin
        case .centerLeft, .center, .centerRight:
            y = visibleFrame.midY - panel.frame.height / 2
        case .bottomLeft, .bottomCenter, .bottomRight:
            y = visibleFrame.minY + verticalMargin
        }

        // 只在位置真的变化时才移动：全屏切换会改变 visibleFrame（菜单栏/Dock 隐藏），
        // 若每次更新都无条件 setFrameOrigin，面板会跟着跳一下造成闪烁。
        let target = NSPoint(x: x, y: y)
        if abs(panel.frame.origin.x - target.x) >= 0.5
            || abs(panel.frame.origin.y - target.y) >= 0.5 {
            panel.setFrameOrigin(target)
        }
    }

    /// 是否已允许创建 NSPanel。
    /// NSPanel 依赖 NSApplication 单例；在 App.init / 启动早期创建会触发
    /// "More than one NSApplication instance was created" 警告。
    /// 因此推迟到 applicationDidFinishLaunching 之后的首次更新。
    @ObservationIgnored private var canCreatePanel = false

    func allowPanelCreation() {
        canCreatePanel = true
    }

    private var isScreenAnimating = false

    /// 监听屏幕参数变化：变化开始时暂停重定位，稳定后再对齐一次。
    func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChanged()
            }
        }
    }

    private func handleScreenParametersChanged() {
        KeyOverlayLayout.invalidateScreenCache()
        isScreenAnimating = true
        screenChangeCoalesceTask?.cancel()
        screenChangeCoalesceTask = Task { @MainActor [weak self] in
            // 0.35s 覆盖系统全屏 / Dock 隐藏动画；期间不重定位。
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled else { return }
            self.isScreenAnimating = false
            self.applyConfiguration(KeyOverlayConfiguration.load())
        }
    }

    private func makePanelIfNeeded() -> NSPanel? {
        guard canCreatePanel else { return nil }
        if let panel {
            return panel
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // 面板的默认窗口显示动画会让 SwiftUI 内容在重新显示时滑入（keycaps 在
        // 左下/右下位置时表现为整行从屏幕中间方向位移）。关掉它，内容自身控制淡出。
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let hostingView = NSHostingView(rootView: KeyOverlayView(presentation: presentation))
        // 面板尺寸完全由 controller 通过 setContentSize 控制；禁止 hosting view
        // 再按 SwiftUI 内容固有尺寸创建 min/intrinsic/max 约束，减少每轮布局测量。
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        self.panel = panel
        return panel
    }
}

private struct KeyOverlayView: View {
    @Bindable var presentation: KeyOverlayPresentation

    var body: some View {
        let configuration = presentation.configuration
        Group {
            if configuration.displayStyle == .stage {
                StageOverlayView(
                    keys: presentation.visibleKeys,
                    pressedKeyCodes: presentation.pressedKeyCodes,
                    stageHasFilled: presentation.stageHasFilled,
                    trackpadTouchCount: presentation.trackpadTouchCount,
                    mouseClickState: presentation.mouseClickState,
                    configuration: configuration
                )
                .frame(
                    width: configuration.stageWidth,
                    height: configuration.stageHeight,
                    alignment: .topLeading
                )
            } else if configuration.displayStyle == .grouped {
                let alignment = Alignment(
                    horizontal: configuration.position.horizontalAlignment,
                    vertical: configuration.position.verticalAlignment
                )
                GroupedOverlayView(
                    groups: presentation.visibleGroups,
                    touchBubble: presentation.touchBubble,
                    mouseBubble: presentation.mouseBubble,
                    configuration: configuration
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            } else {
                let visibleKeys = presentation.visibleKeys
                // 尺寸由 controller 算好，body 不再重复测量；固定面板宽度下内容按
                // position 的水平对齐方式贴边/居中（10pt 内边距与旧的面板留白一致）。
                KeycapsOverlayView(
                    keys: visibleKeys,
                    pressedKeyCodes: presentation.pressedKeyCodes,
                    trackpadTouchCount: presentation.trackpadTouchCount,
                    mouseClickState: presentation.mouseClickState,
                    configuration: configuration
                )
                .padding(.horizontal, 10)
                .frame(
                    width: presentation.panelSize.width,
                    height: presentation.panelSize.height,
                    alignment: Alignment(horizontal: configuration.position.horizontalAlignment, vertical: .center)
                )
            }
        }
        .background(.clear)
    }
}

#endif
