#if os(macOS)
import AppKit
import Carbon
import CoreGraphics
import Observation
import os

private let eventTapLogger = Logger(subsystem: "win.widcard.kkvis", category: "EventTap")

struct DisplayedKey: Identifiable, Equatable {
    let id: UUID
    let keyCode: UInt16
    /// 仅表示 ⇧ shift / caps lock 是否按下（会影响字符输出的上档符号）。
    let isModified: Bool
    /// 表示是否按住了 ⌘ / ⌃ / ⌥ 这类不改变字符本身的修饰键。
    /// 含此类修饰键时，字符按"大写原样"显示（如 ⌘1 → 1，⌘a → A）。
    let hasNonShiftModifier: Bool
    let pressCount: Int

    init(
        id: UUID = UUID(),
        keyCode: UInt16,
        isModified: Bool,
        hasNonShiftModifier: Bool = false,
        pressCount: Int
    ) {
        self.id = id
        self.keyCode = keyCode
        self.isModified = isModified
        self.hasNonShiftModifier = hasNonShiftModifier
        self.pressCount = pressCount
    }
}

/// 一行按键气泡。累积行语义（日志滚屏）：
/// keys 持续追加，宽度达到阈值后冻结，新气泡承接后续按键。
struct KeyGroup: Identifiable, Equatable {
    let id: UUID
    var keys: [DisplayedKey]
    let createdAt: TimeInterval
    /// 过期后先原地淡出，动画结束才真正从 groups 里移除。
    /// 淡出期间仍占一个气泡槽位（容器尺寸不变），否则 SwiftUI 会在气泡离场时
    /// 对容器尺寸做布局动画，让淡出的气泡往容器中心偏一点。
    var isExpiring: Bool = false

    init(id: UUID = UUID(), keys: [DisplayedKey] = [], createdAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.id = id
        self.keys = keys
        self.createdAt = createdAt
    }
}

/// grouped 模式下的一次触摸手势气泡。数量 1–4 原地变化，不拆成多个气泡。
struct TouchBubble: Identifiable, Equatable {
    let id: UUID
    var fingerCount: Int
    let createdAt: TimeInterval
    /// 过期后先原地淡出，动画结束才真正移除（仍占位，布局不变）。
    var isExpiring: Bool = false

    init(id: UUID = UUID(), fingerCount: Int, createdAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.id = id
        self.fingerCount = fingerCount
        self.createdAt = createdAt
    }
}

/// 鼠标点击的显示状态；`nil` 表示当前不显示（松开后短延迟隐藏）。
enum MouseClickState: Equatable {
    case left
    case right
    case both
}

/// grouped 模式下的一次鼠标点击气泡。状态原地变化，不拆成多个气泡。
struct MouseClickBubble: Identifiable, Equatable {
    let id: UUID
    var state: MouseClickState
    let createdAt: TimeInterval
    /// 过期后先原地淡出，动画结束才真正移除（仍占位，布局不变）。
    var isExpiring: Bool = false

    init(id: UUID = UUID(), state: MouseClickState, createdAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.id = id
        self.state = state
        self.createdAt = createdAt
    }
}

@MainActor
@Observable
final class KeyDisplayModel {
    private(set) var isMonitoring = false
    private(set) var pressedKeyCodes: [UInt16] = []
    private(set) var displayedKeys: [DisplayedKey] = []
    private(set) var groups: [KeyGroup] = []
    private(set) var stageHasFilled = false
    private(set) var stageIsHidden = false
    /// 显示内容版本号：每次会改变浮层内容的操作 +1。
    /// `KeyOverlayController` 只观察它（外加低频的 stageHasFilled / stageIsHidden / displayStyle），
    /// 避免一次按键触发 2–3 次 Observation 回调 + 主队列跳转。
    private(set) var revision: UInt64 = 0
    var showPermissionAlert = false
    private(set) var displayStyle = KeyDisplayStyle.keycaps
    /// 触摸板当前手指数量（0 = 不显示）。与按键状态完全独立。
    private(set) var trackpadTouchCount = 0
    /// grouped 模式下当前触摸气泡；其它模式为 nil。
    private(set) var touchBubble: TouchBubble?
    /// 私有 MultitouchSupport 是可选功能，默认关闭。
    private(set) var trackpadIndicatorEnabled = false
    /// 需要显示的触摸手指数；默认 2/3/4，单指默认关闭。
    private(set) var trackpadVisibleFingerCounts: Set<Int> = [2, 3, 4]
    /// 当前鼠标点击显示状态；nil = 隐藏。与按键/触摸状态完全独立。
    private(set) var mouseClickState: MouseClickState?
    /// grouped 模式下当前鼠标点击气泡；其它模式为 nil。
    private(set) var mouseBubble: MouseClickBubble?
    /// 是否显示鼠标点击（默认关闭）。
    private(set) var mouseIndicatorEnabled = false

    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    /// 断档后重建/重试启用 tap 的定时器与状态。断档期间事件不可信，先作废 pressed 再恢复。
    @ObservationIgnored private var tapRecoveryWorkItem: DispatchWorkItem?
    @ObservationIgnored private var tapRecoveryAttempts = 0
    @ObservationIgnored private var isRecoveringEventTap = false
    /// keycaps 的兜底自愈：显示列表里"已松开且超过释放期限"的键，即使释放计时器丢了也要移除。
    @ObservationIgnored private var keycapsWatchdogWorkItem: DispatchWorkItem?
    /// 连续两次 watchdog 都看到物理状态为"抬起"的 pressed 键才清除，避免瞬时误判。
    @ObservationIgnored private var keysSeenPhysicallyUp: Set<UInt16> = []
    /// 低频 tap 健康检查：secure input 不会发 disable 回调，只能主动探测；
    /// 同时兜住"没有回调但 tap 已失效"的情况。
    @ObservationIgnored private var tapHealthWorkItem: DispatchWorkItem?
    @ObservationIgnored private var wasSecureInputActive = false
    /// secure input 结束后稍等再重建，避开系统正在切换 secure 状态的窗口。
    @ObservationIgnored private var secureInputRecoveryWorkItem: DispatchWorkItem?
    @ObservationIgnored private var releaseWorkItems: [UInt16: DispatchWorkItem] = [:]
    @ObservationIgnored private var stageClearWorkItem: DispatchWorkItem?
    @ObservationIgnored private var stageIdleHideWorkItem: DispatchWorkItem?
    @ObservationIgnored private var groupExpirationWorkItems: [UUID: DispatchWorkItem] = [:]
    /// 淡出动画结束后真正移除气泡的计时器。
    @ObservationIgnored private var groupRemovalWorkItems: [UUID: DispatchWorkItem] = [:]
    /// 每个气泡已测量的内容宽度缓存（key: group.id），避免每次按键都全量重测已有字符。
    /// 失效条件：气泡 keys 变化 / 字号、字符模式、字体变化（此时整体清空）。
    @ObservationIgnored private var groupWidthCache: [UUID: CGFloat] = [:]
    /// Stage 内容总宽度缓存（避免每次按键全量重测）。
    /// 追加/合并时增量累加，裁剪时增量累减；配置或清空时置 nil 触发重算。
    @ObservationIgnored private var stageWidthCache: CGFloat?
    @ObservationIgnored private let trackpadMonitor = TrackpadTouchMonitor()
    @ObservationIgnored private var touchBubbleExpirationWorkItem: DispatchWorkItem?
    /// 触摸气泡淡出结束后的移除计时器。
    @ObservationIgnored private var touchBubbleRemovalWorkItem: DispatchWorkItem?
    /// 主线程按序号丢弃 stop/start 之间乱序到达的旧触摸帧。
    @ObservationIgnored private var lastTrackpadSequence: UInt64 = 0
    /// 最近一次过滤器发布的原始手指数（即使当前选择不显示也保留），
    /// 用户修改"显示哪几指"时用它立即刷新。
    @ObservationIgnored private var trackpadRawFingerCount = 0
    /// 左右键的物理按下状态（始终跟踪，不依赖显示开关）。
    @ObservationIgnored private var mouseLeftButtonDown = false
    @ObservationIgnored private var mouseRightButtonDown = false
    /// 松开后保留显示一小段时间，让轻点也能看清。
    @ObservationIgnored private var mouseHideWorkItem: DispatchWorkItem?
    @ObservationIgnored private var mouseBubbleExpirationWorkItem: DispatchWorkItem?
    /// 鼠标气泡淡出结束后的移除计时器。
    @ObservationIgnored private var mouseBubbleRemovalWorkItem: DispatchWorkItem?
    @ObservationIgnored private var releaseDuration = 0.5
    @ObservationIgnored private var groupDuration = 1.5
    @ObservationIgnored private var groupWidthRatioPercent = 40.0
    @ObservationIgnored private var collapseRepeatedKeys = true
    @ObservationIgnored private var screenTarget = OverlayScreenTarget.followMouse
    @ObservationIgnored private var stageDuration = 2.0
    @ObservationIgnored private var stageLastActivityTime: TimeInterval?
    @ObservationIgnored private var stageLastInputTime: TimeInterval?
    @ObservationIgnored private var stageIdleHideDuration = 60.0
    @ObservationIgnored private var stageMaxCharacters = 12
    @ObservationIgnored private var stageWidth = KeyOverlayLayout.defaultStageWidth
    @ObservationIgnored private var stageFontSize: CGFloat = 20
    /// grouped 宽度测量专用的字体大小（与 keycaps / stage 无关）。
    @ObservationIgnored private var groupedFontSize: CGFloat = 20
    @ObservationIgnored private var stageFallbackFontFamily = "PingFang SC"
    @ObservationIgnored private var characterMode = KeyCharacterMode.uppercase
    @ObservationIgnored private var pressCounts: [UInt16: Int] = [:]
    @ObservationIgnored private var releaseTimes: [UInt16: TimeInterval] = [:]
    @ObservationIgnored private var lastCharacterKeyCode: UInt16?
    /// 每个键最近一次被接受的 keyUp 的事件时间戳与来源进程。
    /// 仅用于识别并忽略系统快捷键（Spotlight / Siri 等）在触发后重放的 keyDown。
    @ObservationIgnored private var lastKeyUpEvent: [UInt16: (timestamp: UInt64, sourcePID: Int64)] = [:]

    private static let keycapsWatchdogInterval: TimeInterval = 1.0
    private static let tapHealthInterval: TimeInterval = 0.25
    /// 鼠标松开后图标保留的时长，与触摸板"静止约 0.3 秒后隐藏"保持一致。
    private static let mouseClickLingerDuration: TimeInterval = 0.3
    /// 与 GroupedOverlayView 的淡出动画时长保持一致。
    static let groupFadeOutDuration: TimeInterval = 0.28
    /// 系统快捷键重放的 keyDown 通常紧跟原始 keyUp（实测约 2–3ms）。
    private static let shortcutReplayWindow: UInt64 = 100_000_000
    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    private static let stageTextModifierKeyCodes: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62]
    private static let groupedTextModifierKeyCodes: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62]

    init() {
        trackpadMonitor.onCountChange = { [weak self] update in
            MainActor.assumeIsolated {
                self?.applyTrackpadTouch(update)
            }
        }
    }

    func startMonitoring() {
        guard CGPreflightListenEventAccess() || CGRequestListenEventAccess() else {
            showPermissionAlert = true
            return
        }

        guard eventTap == nil else {
            isMonitoring = true
            ensureKeycapsWatchdog()
            startTapHealthMonitor()
            syncTrackpadMonitor()
            return
        }

        guard installEventTap() else {
            showPermissionAlert = true
            return
        }
        isMonitoring = true
        ensureKeycapsWatchdog()
        startTapHealthMonitor()
        syncTrackpadMonitor()
    }

    /// 创建并启用 event tap。恢复流程会静默调用，失败由调用方决定是否提示权限。
    @discardableResult
    private func installEventTap() -> Bool {
        guard eventTap == nil else { return true }

        let eventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.rightMouseUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(eventMask),
            callback: keyEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTapLogger.notice("event tap installed")
        return true
    }

    /// 只拆掉 port/source，保留恢复状态（重建重试要继续用 attempts）。
    private func teardownEventTap() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
    }

    private func removeEventTap() {
        teardownEventTap()
        tapRecoveryWorkItem?.cancel()
        tapRecoveryWorkItem = nil
        tapRecoveryAttempts = 0
        isRecoveringEventTap = false
    }

    func stopMonitoring() {
        isMonitoring = false
        trackpadMonitor.stop()
        clearTrackpadState()
        clearMouseClickState(resetButtons: true)
        removeEventTap()
        keycapsWatchdogWorkItem?.cancel()
        keycapsWatchdogWorkItem = nil
        tapHealthWorkItem?.cancel()
        tapHealthWorkItem = nil
        secureInputRecoveryWorkItem?.cancel()
        secureInputRecoveryWorkItem = nil
        wasSecureInputActive = false
        keysSeenPhysicallyUp.removeAll()
        releaseWorkItems.values.forEach { $0.cancel() }
        releaseWorkItems.removeAll()
        stageClearWorkItem?.cancel()
        stageClearWorkItem = nil
        stageLastActivityTime = nil
        groupExpirationWorkItems.values.forEach { $0.cancel() }
        groupExpirationWorkItems.removeAll()
        groupRemovalWorkItems.values.forEach { $0.cancel() }
        groupRemovalWorkItems.removeAll()
        pressedKeyCodes.removeAll()
        displayedKeys.removeAll()
        groups.removeAll()
        groupWidthCache.removeAll()
        stageHasFilled = false
        pressCounts.removeAll()
        releaseTimes.removeAll()
        lastCharacterKeyCode = nil
        lastKeyUpEvent.removeAll()
        revision &+= 1
    }

    func openInputMonitoringSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func setReleaseDuration(_ duration: Double) {
        let duration = min(max(duration, 0), 2)
        guard duration != releaseDuration else { return }
        releaseDuration = duration

        for keyCode in Array(releaseWorkItems.keys) {
            releaseWorkItems[keyCode]?.cancel()
            guard let releasedAt = releaseTimes[keyCode] else { continue }
            let remaining = releaseDuration - (ProcessInfo.processInfo.systemUptime - releasedAt)
            scheduleRelease(for: keyCode, after: remaining)
        }
    }

    func setGroupDuration(_ duration: Double) {
        let duration = min(max(duration, 0.5), 10)
        guard duration != groupDuration else { return }
        groupDuration = duration
    }

    func setGroupWidthRatioPercent(_ percent: Double) {
        let percent = min(max(percent, 20), 100)
        guard percent != groupWidthRatioPercent else { return }
        groupWidthRatioPercent = percent
    }

    func setCollapseRepeatedKeys(_ collapse: Bool) {
        guard collapse != collapseRepeatedKeys else { return }
        collapseRepeatedKeys = collapse
    }

    func setScreenTarget(_ target: OverlayScreenTarget) {
        guard target != screenTarget else { return }
        screenTarget = target
        groupWidthCache.removeAll()
    }

    func setStageDuration(_ duration: Double) {
        let duration = min(max(duration, 0.5), 5)
        guard duration != stageDuration else { return }
        stageDuration = duration

        if displayStyle == .stage, let stageLastActivityTime {
            let elapsed = ProcessInfo.processInfo.systemUptime - stageLastActivityTime
            scheduleStageClear(after: duration - elapsed)
        }
    }

    func setStageIdleHideDuration(_ duration: Double) {
        let duration = max(0, duration)
        guard duration != stageIdleHideDuration else { return }
        stageIdleHideDuration = duration

        guard displayStyle == .stage else { return }
        if duration == 0 {
            stageIdleHideWorkItem?.cancel()
            stageIdleHideWorkItem = nil
            stageIsHidden = false
        } else if let stageLastInputTime {
            stageIsHidden = false
            let elapsed = ProcessInfo.processInfo.systemUptime - stageLastInputTime
            scheduleStageHide(after: duration - elapsed)
        }
    }

    func setStageMaxCharacters(_ count: Int) {
        let count = min(max(count, 1), 100)
        guard count != stageMaxCharacters else { return }
        stageMaxCharacters = count
        guard displayStyle == .stage else { return }
        trimStageCharacters()
    }

    func setStageWidth(_ width: CGFloat) {
        let width = min(max(width, KeyOverlayLayout.minimumStageWidth), KeyOverlayLayout.maximumStageWidth)
        guard width != stageWidth else { return }
        stageWidth = width
        if displayStyle == .stage {
            stageHasFilled = stageContentWidth >= KeyOverlayLayout.stageUsableWidth(stageWidth)
            trimStageCharacters()
        }
    }

    func setCharacterMode(_ mode: KeyCharacterMode) {
        guard mode != characterMode else { return }
        characterMode = mode
        groupWidthCache.removeAll()
        stageWidthCache = nil
        KeyOverlayLayout.invalidateKeyWidthCache()
        if displayStyle == .stage {
            trimStageCharacters()
        }
    }

    func setStageFont(size: CGFloat, fallbackFontFamily: String) {
        guard size != stageFontSize || fallbackFontFamily != stageFallbackFontFamily else { return }
        stageFontSize = size
        stageFallbackFontFamily = fallbackFontFamily
        groupWidthCache.removeAll()
        stageWidthCache = nil
        KeyOverlayLayout.invalidateKeyWidthCache()
        if displayStyle == .stage {
            stageHasFilled = stageContentWidth >= KeyOverlayLayout.stageUsableWidth(stageWidth)
            trimStageCharacters()
        }
    }

    /// grouped 的字体大小 / 内边距与 keycaps、stage 独立；宽度缓存要一起失效。
    func setGroupedFont(size: CGFloat, fallbackFontFamily: String) {
        guard size != groupedFontSize || fallbackFontFamily != stageFallbackFontFamily else { return }
        groupedFontSize = size
        stageFallbackFontFamily = fallbackFontFamily
        groupWidthCache.removeAll()
        stageWidthCache = nil
        KeyOverlayLayout.invalidateKeyWidthCache()
        if displayStyle == .stage {
            stageHasFilled = stageContentWidth >= KeyOverlayLayout.stageUsableWidth(stageWidth)
            trimStageCharacters()
        }
    }

    func setDisplayStyle(_ style: KeyDisplayStyle) {
        guard displayStyle != style else { return }
        displayStyle = style
        keycapsWatchdogWorkItem?.cancel()
        keycapsWatchdogWorkItem = nil
        keysSeenPhysicallyUp.removeAll()
        releaseWorkItems.values.forEach { $0.cancel() }
        releaseWorkItems.removeAll()
        stageClearWorkItem?.cancel()
        stageClearWorkItem = nil
        stageLastActivityTime = nil
        stageIdleHideWorkItem?.cancel()
        stageIdleHideWorkItem = nil
        stageLastInputTime = nil
        stageIsHidden = false
        stageHasFilled = false
        groupExpirationWorkItems.values.forEach { $0.cancel() }
        groupExpirationWorkItems.removeAll()
        groupRemovalWorkItems.values.forEach { $0.cancel() }
        groupRemovalWorkItems.removeAll()
        displayedKeys.removeAll()
        groups.removeAll()
        groupWidthCache.removeAll()
        touchBubbleExpirationWorkItem?.cancel()
        touchBubbleExpirationWorkItem = nil
        touchBubbleRemovalWorkItem?.cancel()
        touchBubbleRemovalWorkItem = nil
        touchBubble = nil
        if style == .grouped, trackpadTouchCount > 0 {
            touchBubble = TouchBubble(fingerCount: trackpadTouchCount)
        }
        mouseBubbleExpirationWorkItem?.cancel()
        mouseBubbleExpirationWorkItem = nil
        mouseBubbleRemovalWorkItem?.cancel()
        mouseBubbleRemovalWorkItem = nil
        mouseBubble = nil
        if style == .grouped, let state = mouseClickState {
            mouseBubble = MouseClickBubble(state: state)
        }
        // 切模式时也清 pressed：屏幕已经清空，保留幽灵 pressed 只会挡住后续 keyDown、
        // 让 pressedKeyCodes.isEmpty 永远为 false。下一次真实 keyDown 会重建状态。
        pressedKeyCodes.removeAll()
        pressCounts.removeAll()
        releaseTimes.removeAll()
        lastCharacterKeyCode = nil
        lastKeyUpEvent.removeAll()
        if style == .stage {
            recordStageInput()
        }
        revision &+= 1
    }

    // MARK: - 触摸板手指

    func setTrackpadIndicatorEnabled(_ enabled: Bool) {
        guard trackpadIndicatorEnabled != enabled else { return }
        trackpadIndicatorEnabled = enabled
        if enabled {
            if isMonitoring {
                trackpadMonitor.start()
            }
        } else {
            trackpadMonitor.stop()
            clearTrackpadState()
        }
    }

    func setTrackpadVisibleFingerCounts(_ counts: Set<Int>) {
        let sanitized = Set(counts.filter { (1...4).contains($0) })
        guard sanitized != trackpadVisibleFingerCounts else { return }
        trackpadVisibleFingerCounts = sanitized
        // 当前手指数量可能从"不显示"变为"显示"（或相反），立即重新评估。
        applyTrackpadCount(trackpadRawFingerCount)
    }

    private func syncTrackpadMonitor() {
        if trackpadIndicatorEnabled {
            trackpadMonitor.start()
        } else {
            trackpadMonitor.stop()
        }
    }

    private func applyTrackpadTouch(_ update: TrackpadTouchUpdate) {
        guard update.sequence > lastTrackpadSequence else { return }
        lastTrackpadSequence = update.sequence
        let raw = (0...4).contains(update.count) ? update.count : 0
        trackpadRawFingerCount = raw
        guard isMonitoring, trackpadIndicatorEnabled else { return }
        applyTrackpadCount(raw)
    }

    private func applyTrackpadCount(_ count: Int) {
        let clamped = (1...4).contains(count) && trackpadVisibleFingerCounts.contains(count) ? count : 0
        var changed = false

        if displayStyle == .grouped {
            if clamped > 0 {
                touchBubbleExpirationWorkItem?.cancel()
                touchBubbleExpirationWorkItem = nil
                touchBubbleRemovalWorkItem?.cancel()
                touchBubbleRemovalWorkItem = nil
                if var bubble = touchBubble {
                    var updated = false
                    if bubble.isExpiring {
                        // 淡出中途来了新手势：复活该气泡并取消移除。
                        bubble.isExpiring = false
                        updated = true
                    }
                    if bubble.fingerCount != clamped {
                        bubble.fingerCount = clamped
                        updated = true
                    }
                    if updated {
                        touchBubble = bubble
                        changed = true
                    }
                } else {
                    touchBubble = TouchBubble(fingerCount: clamped)
                    changed = true
                }
            } else if let bubble = touchBubble, !bubble.isExpiring {
                scheduleTouchBubbleExpiration()
            }
        }

        if trackpadTouchCount != clamped {
            trackpadTouchCount = clamped
            changed = true
        }
        if changed {
            revision &+= 1
        }
    }

    private func scheduleTouchBubbleExpiration() {
        touchBubbleExpirationWorkItem?.cancel()
        touchBubbleExpirationWorkItem = nil
        guard groupDuration > 0 else {
            beginTouchBubbleFadeOut()
            return
        }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.touchBubbleExpirationWorkItem = nil
            guard self.displayStyle == .grouped, self.trackpadTouchCount == 0 else { return }
            self.beginTouchBubbleFadeOut()
        }
        touchBubbleExpirationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + groupDuration, execute: workItem)
    }

    /// 过期时先置 isExpiring（视图只改 opacity，气泡仍占位），淡出结束再真正移除。
    private func beginTouchBubbleFadeOut() {
        guard var bubble = touchBubble, !bubble.isExpiring else { return }
        bubble.isExpiring = true
        touchBubble = bubble
        revision &+= 1

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.touchBubbleRemovalWorkItem = nil
            guard self.displayStyle == .grouped, self.trackpadTouchCount == 0 else { return }
            guard let bubble = self.touchBubble, bubble.isExpiring else { return }
            self.touchBubble = nil
            self.revision &+= 1
        }
        touchBubbleRemovalWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.groupFadeOutDuration, execute: workItem)
    }

    private func clearTrackpadState() {
        touchBubbleExpirationWorkItem?.cancel()
        touchBubbleExpirationWorkItem = nil
        touchBubbleRemovalWorkItem?.cancel()
        touchBubbleRemovalWorkItem = nil
        let changed = trackpadTouchCount != 0 || touchBubble != nil
        trackpadTouchCount = 0
        trackpadRawFingerCount = 0
        touchBubble = nil
        if changed {
            revision &+= 1
        }
    }

    // MARK: - 鼠标点击

    func setMouseIndicatorEnabled(_ enabled: Bool) {
        guard mouseIndicatorEnabled != enabled else { return }
        mouseIndicatorEnabled = enabled
        if !enabled {
            // 关闭时清掉显示状态；物理按键状态继续跟踪，重新开启时能立即反映当前按下。
            clearMouseClickState(resetButtons: false)
            return
        }
        guard let state = rawMouseClickState else { return }
        mouseHideWorkItem?.cancel()
        mouseHideWorkItem = nil
        applyMouseClickState(state)
    }

    /// event tap 的鼠标按键回调。按下/松开都直接来自 tap，语义等同于按键的 keyDown/keyUp。
    fileprivate func handleMouseButton(isLeft: Bool, isDown: Bool) {
        if isLeft {
            guard mouseLeftButtonDown != isDown else { return }
            mouseLeftButtonDown = isDown
        } else {
            guard mouseRightButtonDown != isDown else { return }
            mouseRightButtonDown = isDown
        }

        guard isMonitoring, mouseIndicatorEnabled else { return }
        guard let state = rawMouseClickState else {
            // 全部松开：图标再保留一小段时间，避免轻点一闪而过。
            if mouseClickState != nil {
                scheduleMouseClickHide()
            }
            return
        }
        mouseHideWorkItem?.cancel()
        mouseHideWorkItem = nil
        applyMouseClickState(state)
    }

    private var rawMouseClickState: MouseClickState? {
        Self.mouseClickState(leftDown: mouseLeftButtonDown, rightDown: mouseRightButtonDown)
    }

    private static func mouseClickState(leftDown: Bool, rightDown: Bool) -> MouseClickState? {
        switch (leftDown, rightDown) {
        case (true, true): return .both
        case (true, false): return .left
        case (false, true): return .right
        case (false, false): return nil
        }
    }

    private func applyMouseClickState(_ state: MouseClickState?) {
        var changed = false

        if displayStyle == .grouped {
            if let state {
                mouseBubbleExpirationWorkItem?.cancel()
                mouseBubbleExpirationWorkItem = nil
                mouseBubbleRemovalWorkItem?.cancel()
                mouseBubbleRemovalWorkItem = nil
                if var bubble = mouseBubble {
                    var updated = false
                    if bubble.isExpiring {
                        // 淡出中途又有鼠标按下：复活该气泡并取消移除。
                        bubble.isExpiring = false
                        updated = true
                    }
                    if bubble.state != state {
                        bubble.state = state
                        updated = true
                    }
                    if updated {
                        mouseBubble = bubble
                        changed = true
                    }
                } else {
                    mouseBubble = MouseClickBubble(state: state)
                    changed = true
                }
            } else if let bubble = mouseBubble, !bubble.isExpiring {
                scheduleMouseBubbleExpiration()
            }
        }

        if mouseClickState != state {
            mouseClickState = state
            changed = true
        }
        if changed {
            revision &+= 1
        }
    }

    private func scheduleMouseClickHide() {
        mouseHideWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.mouseHideWorkItem = nil
            guard self.mouseIndicatorEnabled, self.rawMouseClickState == nil else { return }
            self.applyMouseClickState(nil)
        }
        mouseHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.mouseClickLingerDuration, execute: workItem)
    }

    private func scheduleMouseBubbleExpiration() {
        mouseBubbleExpirationWorkItem?.cancel()
        mouseBubbleExpirationWorkItem = nil
        guard groupDuration > 0 else {
            beginMouseBubbleFadeOut()
            return
        }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.mouseBubbleExpirationWorkItem = nil
            guard self.displayStyle == .grouped, self.mouseClickState == nil else { return }
            self.beginMouseBubbleFadeOut()
        }
        mouseBubbleExpirationWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + groupDuration, execute: workItem)
    }

    /// 过期时先置 isExpiring（视图只改 opacity，气泡仍占位），淡出结束再真正移除。
    private func beginMouseBubbleFadeOut() {
        guard var bubble = mouseBubble, !bubble.isExpiring else { return }
        bubble.isExpiring = true
        mouseBubble = bubble
        revision &+= 1

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.mouseBubbleRemovalWorkItem = nil
            guard self.displayStyle == .grouped, self.mouseClickState == nil else { return }
            guard let bubble = self.mouseBubble, bubble.isExpiring else { return }
            self.mouseBubble = nil
            self.revision &+= 1
        }
        mouseBubbleRemovalWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.groupFadeOutDuration, execute: workItem)
    }

    /// 清掉鼠标点击的显示状态与计时器。`resetButtons` 用于停止监听 / event tap 断档时
    /// 把物理按键状态一并作废，避免漏掉 mouseUp 后一直显示为按下。
    private func clearMouseClickState(resetButtons: Bool) {
        mouseHideWorkItem?.cancel()
        mouseHideWorkItem = nil
        mouseBubbleExpirationWorkItem?.cancel()
        mouseBubbleExpirationWorkItem = nil
        mouseBubbleRemovalWorkItem?.cancel()
        mouseBubbleRemovalWorkItem = nil
        if resetButtons {
            mouseLeftButtonDown = false
            mouseRightButtonDown = false
        }
        let changed = mouseClickState != nil || mouseBubble != nil
        mouseClickState = nil
        mouseBubble = nil
        if changed {
            revision &+= 1
        }
    }

    fileprivate func handle(
        keyCode: UInt16,
        isDown: Bool,
        isModified: Bool = false,
        hasNonShiftModifier: Bool = false,
        eventTimestamp: UInt64 = 0,
        eventSourcePID: Int64 = 0
    ) {
        // 自动重复（按住不放的 keyDown）和"松开未按下的键"不改变任何显示状态，
        // 直接返回，避免它们也发 revision 通知造成无谓重绘。
        if isDown {
            guard !pressedKeyCodes.contains(keyCode) else { return }
            // 系统快捷键（Spotlight / Siri 等）触发后，系统会以另一个进程立刻重放一次
            // keyDown/keyUp（实测紧跟原 keyUp 约 2–3ms）。不忽略它的话 group/stage 会把
            // 同一个组合显示两遍（⌘A 等普通组合不受影响）。
            if eventTimestamp != 0,
               let last = lastKeyUpEvent[keyCode],
               eventTimestamp >= last.timestamp,
               eventTimestamp - last.timestamp <= Self.shortcutReplayWindow,
               eventSourcePID != last.sourcePID {
                return
            }
        } else {
            guard pressedKeyCodes.contains(keyCode) else { return }
        }
        handleImpl(keyCode: keyCode, isDown: isDown, isModified: isModified, hasNonShiftModifier: hasNonShiftModifier)
        revision &+= 1
        if !isDown, eventTimestamp != 0 {
            lastKeyUpEvent[keyCode] = (eventTimestamp, eventSourcePID)
        }
        if displayStyle == .keycaps {
            ensureKeycapsWatchdog()
        }
    }

    private func handleImpl(keyCode: UInt16, isDown: Bool, isModified: Bool = false, hasNonShiftModifier: Bool = false) {
        if isDown {
            guard !pressedKeyCodes.contains(keyCode) else { return }

            let isModifier = Self.modifierKeyCodes.contains(keyCode)
            if displayStyle == .stage {
                pressedKeyCodes.append(keyCode)
                recordStageInput()
                stageLastActivityTime = ProcessInfo.processInfo.systemUptime
                scheduleStageClear(after: stageDuration)
                // 修饰键单独按下不追加；只有按下普通键时才把"当前按住的所有修饰键 + 该键"
                // 作为一个完整快照追加，松开任何键都不会从历史里移除。
                if isModifier {
                    return
                }
                appendStageCombo(keyCode: keyCode, isModified: isModified, hasNonShiftModifier: hasNonShiftModifier)
                return
            }

            let previousCharacterKeyCode = lastCharacterKeyCode
            if !isModifier {
                lastCharacterKeyCode = keyCode
            }

            if displayStyle == .keycaps, pressedKeyCodes.isEmpty {
                clearReleasedKeys()
            } else if displayStyle == .grouped {
                // 修饰键按下不追加到气泡，只作为后续普通按键的前缀
                if isModifier {
                    pressedKeyCodes.append(keyCode)
                    return
                }
            } else {
                releaseWorkItems[keyCode]?.cancel()
                releaseWorkItems[keyCode] = nil
            }

            let now = ProcessInfo.processInfo.systemUptime
            let previousRelease = releaseTimes.removeValue(forKey: keyCode)
            let previousCount = pressCounts[keyCode] ?? 0
            let isWithinRepeatWindow = previousRelease.map { now - $0 <= releaseDuration } == true

            if displayStyle == .grouped {
                pressedKeyCodes.append(keyCode)
                appendGroupedKey(keyCode: keyCode, isModified: isModified, hasNonShiftModifier: hasNonShiftModifier)
                return
            }

            let isRepeat = (isModifier || previousCharacterKeyCode == keyCode) && isWithinRepeatWindow
            let pressCount = isRepeat ? previousCount + 1 : 1
            pressCounts[keyCode] = pressCount
            pressedKeyCodes.append(keyCode)

            let key = DisplayedKey(
                keyCode: keyCode,
                isModified: isModified,
                hasNonShiftModifier: hasNonShiftModifier,
                pressCount: pressCount
            )
            if let index = displayedKeys.firstIndex(where: { $0.keyCode == keyCode }) {
                displayedKeys[index] = DisplayedKey(
                    id: displayedKeys[index].id,
                    keyCode: keyCode,
                    isModified: isModified,
                    hasNonShiftModifier: hasNonShiftModifier,
                    pressCount: pressCount
                )
            } else {
                displayedKeys.append(key)
            }
        } else {
            guard pressedKeyCodes.contains(keyCode) else { return }
            pressedKeyCodes.removeAll { $0 == keyCode }
            if displayStyle == .stage {
                // 松开任何键都不从历史移除，只更新按键状态。
                recordStageInput()
                return
            }
            releaseTimes[keyCode] = ProcessInfo.processInfo.systemUptime

            // grouped 模式下每个 KeyGroup 独立过期，松开按键不清空现有气泡
            if displayStyle != .grouped {
                scheduleRelease(for: keyCode)
            }
        }
    }

    fileprivate func handleModifier(keyCode: UInt16) {
        if keyCode == 57 {
            handle(keyCode: keyCode, isDown: true)
            handle(keyCode: keyCode, isDown: false)
        } else {
            handle(keyCode: keyCode, isDown: !pressedKeyCodes.contains(keyCode))
        }
    }

    // MARK: - event tap 健康检查

    private func startTapHealthMonitor() {
        guard tapHealthWorkItem == nil else { return }
        scheduleTapHealthTick()
    }

    private func scheduleTapHealthTick() {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.tapHealthWorkItem = nil
            self.tapHealthTick()
        }
        tapHealthWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tapHealthInterval, execute: item)
    }

    /// secure input 不会给 tap 发 disable 回调，只能主动探测；secure 结束或 tap 静默失效后重建。
    private func tapHealthTick() {
        guard isMonitoring else { return }
        let secure = IsSecureEventInputEnabled()
        if secure != wasSecureInputActive {
            wasSecureInputActive = secure
            invalidateStateAfterTapGap()
            if secure {
                eventTapLogger.notice("secure input detected; tap suppressed")
            } else {
                eventTapLogger.notice("secure input ended; rebuilding tap after grace period")
                scheduleSecureInputRebuild()
            }
        } else if !secure, let eventTap, !CGEvent.tapIsEnabled(tap: eventTap) {
            eventTapLogger.notice("event tap found disabled; rebuilding")
            beginTapRecovery()
        }
        scheduleTapHealthTick()
    }

    /// secure input 刚结束就创建 tap 仍可能被系统压制（实测 tapIsEnabled 报 true 但不来事件），
    /// 先等 1 秒再重建。
    private func scheduleSecureInputRebuild() {
        secureInputRecoveryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isMonitoring else { return }
            self.secureInputRecoveryWorkItem = nil
            guard !IsSecureEventInputEnabled() else { return }
            self.invalidateStateAfterTapGap()
            self.beginTapRecovery()
        }
        secureInputRecoveryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    // MARK: - keycaps 显示自愈

    /// 只在 keycaps 且屏幕上还有键时启动 1s watchdog；显示列表清空后自动停。
    private func ensureKeycapsWatchdog() {
        guard isMonitoring, displayStyle == .keycaps else { return }
        guard !displayedKeys.isEmpty || !pressedKeyCodes.isEmpty else { return }
        guard keycapsWatchdogWorkItem == nil else { return }
        scheduleKeycapsWatchdogTick()
    }

    private func scheduleKeycapsWatchdogTick() {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.keycapsWatchdogWorkItem = nil
            self.keycapsWatchdogTick()
        }
        keycapsWatchdogWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keycapsWatchdogInterval, execute: item)
    }

    private func keycapsWatchdogTick() {
        guard isMonitoring, displayStyle == .keycaps else { return }
        reconcileDisplayedKeys()
        if !displayedKeys.isEmpty || !pressedKeyCodes.isEmpty {
            scheduleKeycapsWatchdogTick()
        }
    }

    /// 用系统记录的物理按键状态兜住"keyUp 静默丢失"：连续两次 watchdog 都看到
    /// 某个 pressed 键其实已经抬起，就把它从 pressed/displayed 里清掉。
    private func reconcilePhysicallyReleasedPressedKeys() {
        guard displayStyle == .keycaps, !pressedKeyCodes.isEmpty else {
            keysSeenPhysicallyUp.removeAll()
            return
        }

        let pressed = Set(pressedKeyCodes)
        // pressed 里已经没有的键，清掉上一轮记录。
        keysSeenPhysicallyUp.formIntersection(pressed)

        var released: [UInt16] = []
        for code in pressed {
            // Fn 在部分键盘/系统上不在 key state 表里，查询结果不可靠，跳过。
            if code == 63 {
                keysSeenPhysicallyUp.remove(code)
                continue
            }
            if CGEventSource.keyState(.combinedSessionState, key: code) {
                keysSeenPhysicallyUp.remove(code)
            } else if keysSeenPhysicallyUp.contains(code) {
                released.append(code)
            } else {
                keysSeenPhysicallyUp.insert(code)
            }
        }

        guard !released.isEmpty else { return }
        for code in released {
            keysSeenPhysicallyUp.remove(code)
            releaseWorkItems[code]?.cancel()
            releaseWorkItems[code] = nil
            releaseTimes[code] = nil
            pressCounts[code] = nil
            displayedKeys.removeAll { $0.keyCode == code }
            if lastCharacterKeyCode == code {
                lastCharacterKeyCode = nil
            }
            eventTapLogger.notice("keycaps dropped physically released key \(code, privacy: .public)")
        }
        pressedKeyCodes.removeAll { released.contains($0) }
        revision &+= 1
    }

    /// 兜底：显示列表里"已松开且超过释放期限"的键，即使释放计时器丢了也要移除。
    private func reconcileDisplayedKeys() {
        reconcilePhysicallyReleasedPressedKeys()

        let now = ProcessInfo.processInfo.systemUptime
        var removed: [UInt16] = []
        displayedKeys.removeAll { key in
            if pressedKeyCodes.contains(key.keyCode) { return false }
            guard let releasedAt = releaseTimes[key.keyCode] else {
                // 不在按下集合、也没有释放时间：状态不一致，直接移除
                removed.append(key.keyCode)
                return true
            }
            if now - releasedAt >= releaseDuration {
                removed.append(key.keyCode)
                return true
            }
            return false
        }
        guard !removed.isEmpty else { return }
        for code in removed {
            releaseWorkItems[code]?.cancel()
            releaseWorkItems[code] = nil
            releaseTimes[code] = nil
            eventTapLogger.debug("keycaps watchdog removed \(code, privacy: .public)")
        }
        revision &+= 1
    }

    fileprivate func reenableEventTap() {
        guard isMonitoring else { return }
        invalidateStateAfterTapGap()
        beginTapRecovery()
    }

    /// event tap 断档期间的事件不可信：清掉 pressed 状态和 keycaps 里对应的残留。
    /// stage/grouped 的历史内容保留（它们不依赖"当前是否按住"来绘制），
    /// 但底部修饰键指示灯/后续前缀会从空状态重新建立。
    private func invalidateStateAfterTapGap() {
        let suspects = Set(pressedKeyCodes)
        if !suspects.isEmpty {
            for code in suspects {
                releaseWorkItems[code]?.cancel()
                releaseWorkItems[code] = nil
                releaseTimes[code] = nil
                pressCounts[code] = nil
            }
            pressedKeyCodes.removeAll()
            if displayStyle == .keycaps {
                displayedKeys.removeAll { suspects.contains($0.keyCode) }
            }
            lastCharacterKeyCode = nil
            revision &+= 1
            eventTapLogger.notice("event tap gap: dropped \(suspects.count, privacy: .public) pressed keys")
        } else {
            // 没有 pressed 残留也要清掉"连击"判定，避免把断档后的按键当成重复。
            lastCharacterKeyCode = nil
        }
        lastKeyUpEvent.removeAll()
        // 鼠标按键状态同样来自 event tap。断档期间可能漏掉 mouseUp，
        // 直接作废并清掉显示，避免图标/气泡停在按下状态。
        let mouseStateBefore = mouseClickState != nil || mouseBubble != nil
        mouseHideWorkItem?.cancel()
        mouseHideWorkItem = nil
        mouseBubbleExpirationWorkItem?.cancel()
        mouseBubbleExpirationWorkItem = nil
        mouseBubbleRemovalWorkItem?.cancel()
        mouseBubbleRemovalWorkItem = nil
        mouseLeftButtonDown = false
        mouseRightButtonDown = false
        mouseClickState = nil
        mouseBubble = nil
        if mouseStateBefore {
            revision &+= 1
        }
        if displayStyle == .keycaps {
            ensureKeycapsWatchdog()
        }
    }

    private func beginTapRecovery() {
        guard isMonitoring, eventTap != nil else { return }
        guard !isRecoveringEventTap else { return }
        isRecoveringEventTap = true
        tapRecoveryAttempts = 0
        eventTapLogger.notice("event tap disabled; rebuilding")
        rebuildEventTap()
    }

    /// 断档后的旧 port 即使 `tapIsEnabled` 报 true 也可能收不到事件（SIGSTOP 实测），
    /// 所以直接拆掉重建；secure input 期间创建/启用会失败，用低频重试兜底。
    private func rebuildEventTap() {
        guard isMonitoring else { return }
        teardownEventTap()
        if installEventTap(), let eventTap, CGEvent.tapIsEnabled(tap: eventTap) {
            eventTapLogger.notice("event tap rebuilt")
            isRecoveringEventTap = false
            tapRecoveryAttempts = 0
            return
        }
        scheduleTapRebuildRetry()
    }

    private func scheduleTapRebuildRetry() {
        tapRecoveryWorkItem?.cancel()
        tapRecoveryAttempts += 1
        let delay = tapRecoveryAttempts <= 5 ? 1.0 : 10.0
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isMonitoring else { return }
            self.tapRecoveryWorkItem = nil
            self.teardownEventTap()
            if self.installEventTap(), let tap = self.eventTap, CGEvent.tapIsEnabled(tap: tap) {
                self.isRecoveringEventTap = false
                self.tapRecoveryAttempts = 0
                eventTapLogger.notice("event tap rebuilt after retry")
                return
            }
            self.scheduleTapRebuildRetry()
        }
        tapRecoveryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// 把按键追加到当前活跃气泡；若不存在或已满，则新建气泡。
    private func appendGroupedKey(keyCode: UInt16, isModified: Bool, hasNonShiftModifier: Bool) {
        // 按 macOS 惯例顺序排列修饰键（⌃ ⌥ ⇧ ⌘），保证显示稳定可预期。
        let activeModifiers = Self.sortedModifiers(in: pressedKeyCodes)
        let maxWidth = KeyOverlayLayout.groupedMaxWidth(
            ratioPercent: groupWidthRatioPercent,
            fontSize: groupedFontSize,
            characterMode: characterMode,
            fallbackFontFamily: stageFallbackFontFamily,
            screenTarget: screenTarget
        )
        // 预留安全边距：SwiftUI 实际渲染可能略宽于 NSFont 测量值，
        // 用 92% 的阈值换泡，保证气泡渲染后不会贴边挤压。
        let effectiveMaxWidth = maxWidth * 0.92

        // 是否含 ⌘/⌃/⌥ 这类非 shift 修饰键。含此类修饰键时，该按键属于"独立组合"，
        // 强制开启新气泡（如 ⌘A、⌘C、⌘D 各成一组）。
        // 仅 shift（或没有任何修饰键）时，按键正常累积进当前气泡，按宽度决定是否换泡。
        let isIndependentCombo = hasNonShiftModifier

        var needsNewGroup = true
        if isIndependentCombo {
            needsNewGroup = true
        } else if let last = groups.last {
            // 普通键/仅 shift 键可以并入"非组合气泡"（不以非 shift 修饰键开头），
            // 但不会并入 ⌘A 这类组合气泡。这里用气泡内是否含非 shift 修饰键前缀判断。
            let lastIsIndependentCombo = last.keys.first.map {
                Self.isNonShiftModifierKeyCode($0.keyCode)
            } ?? false
            if !lastIsIndependentCombo {
                // 用缓存的气泡宽度 + 新键宽度估算，避免每次按键都对已有字符全量重测。
                let baseWidth = groupWidthCache[last.id] ?? 0
                let newKey = DisplayedKey(
                    keyCode: keyCode,
                    isModified: isModified,
                    hasNonShiftModifier: hasNonShiftModifier,
                    pressCount: 1
                )
                let gap = last.keys.last.map {
                    KeyOverlayLayout.groupedSpacing(
                        between: $0,
                        and: newKey,
                        fontSize: groupedFontSize
                    )
                } ?? 0
                let widthAfterAppend = baseWidth + gap + KeyOverlayLayout.keyItemWidth(
                    for: newKey,
                    characterMode: characterMode,
                    fontSize: groupedFontSize,
                    fallbackFontFamily: stageFallbackFontFamily
                )
                if widthAfterAppend <= effectiveMaxWidth {
                    needsNewGroup = false
                }
            }
        }

        // 修饰键前缀规则：
        // - 只有 shift（无 ⌘/⌃/⌥）时，shift 已体现在字符本身（⇧1 → !、⇧a → A），不写图标。
        // - 一旦含 ⌘/⌃/⌥，字符按大写原样显示、shift 无从体现，因此所有修饰键全量写入（⌘⇧A）。
        let prefixModifiers: [UInt16] = isIndependentCombo
            ? activeModifiers
            : activeModifiers.filter { Self.isNonShiftModifierKeyCode($0) }

        if needsNewGroup {
            var initialKeys: [DisplayedKey] = []
            for modifierKeyCode in prefixModifiers {
                initialKeys.append(
                    DisplayedKey(keyCode: modifierKeyCode, isModified: isModified, hasNonShiftModifier: hasNonShiftModifier, pressCount: 1)
                )
            }
            let group = KeyGroup(keys: initialKeys)
            groups.append(group)
            scheduleGroupExpiration(for: group.id)
        } else if groups[groups.count - 1].keys.isEmpty {
            // 空气泡首次收到按键时，补上当前修饰键前缀
            for modifierKeyCode in prefixModifiers {
                groups[groups.count - 1].keys.append(
                    DisplayedKey(keyCode: modifierKeyCode, isModified: isModified, hasNonShiftModifier: hasNonShiftModifier, pressCount: 1)
                )
            }
        }

        // 追加到当前活跃气泡
        guard var current = groups.last else { return }
        // 记录这次是不是真的合并进了原来的末键（×N）。
        // “相邻两个键 keyCode 相同”不能作为合并的判据：characterMode == .modified 时
        // 未修饰/Shift 的同一个键是两个独立键，关闭 collapseRepeatedKeys 时也不会合并。
        var mergedFromKey: DisplayedKey?
        if collapseRepeatedKeys,
           let lastKey = current.keys.last,
           lastKey.keyCode == keyCode,
           lastKey.hasNonShiftModifier == hasNonShiftModifier,
           (characterMode != .modified || lastKey.isModified == isModified) {
            mergedFromKey = lastKey
            current.keys[current.keys.count - 1] = DisplayedKey(
                id: lastKey.id,
                keyCode: keyCode,
                isModified: isModified,
                hasNonShiftModifier: hasNonShiftModifier,
                pressCount: lastKey.pressCount + 1
            )
        } else {
            current.keys.append(
                DisplayedKey(keyCode: keyCode, isModified: isModified, hasNonShiftModifier: hasNonShiftModifier, pressCount: 1)
            )
        }
        groups[groups.count - 1] = current
        // 增量更新宽度缓存，避免每次按键都对整个气泡全量重测字体宽度。
        // - 合并进上一个键（×N）：pressCount 变化会让徽章变宽，需要重测该键宽度，
        //   但键数少时成本低；这里直接按"旧宽度 - 旧末键宽 + 新末键宽"增改。
        // - 新增一个键：旧宽度 + 间距 + 新键宽度。
        updateGroupWidthCache(for: current, mergedFromKey: mergedFromKey)
        // 只要气泡还在接收按键，就重置它的存活计时：
        // 活跃气泡不会中途消失，停止输入 groupDuration 秒后才淡出。
        scheduleGroupExpiration(for: current.id)
    }

    /// 追加按键后增量维护该气泡的宽度缓存。
    /// `mergedFromKey` 非 nil 表示这次按键合并进了原来的末键（×N），
    /// 只需把旧末键的宽度替换成新末键的宽度；否则是新增了一个独立键。
    private func updateGroupWidthCache(for group: KeyGroup, mergedFromKey: DisplayedKey?) {
        guard let lastIndex = group.keys.indices.last else {
            groupWidthCache[group.id] = 0
            return
        }
        let lastKey = group.keys[lastIndex]

        // 缓存缺失（新建气泡或刚换屏）时回退到全量测量，保证正确。
        guard let previousWidth = groupWidthCache[group.id] else {
            groupWidthCache[group.id] = KeyOverlayLayout.groupWidth(
                forKeys: group.keys,
                characterMode: characterMode,
                fontSize: groupedFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
            return
        }

        // 合并进上一个键（×N）时，宽度会因徽章变化而不确定，直接对该键重测一次。
        if let mergedFromKey {
            let oldKeyWidth = KeyOverlayLayout.keyItemWidth(
                for: mergedFromKey,
                characterMode: characterMode,
                fontSize: groupedFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
            let newKeyWidth = KeyOverlayLayout.keyItemWidth(
                for: lastKey,
                characterMode: characterMode,
                fontSize: groupedFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
            groupWidthCache[group.id] = previousWidth - oldKeyWidth + newKeyWidth
            return
        }

        // 新增一个键：缓存宽度 + 间距 + 新键宽度。
        let gap: CGFloat = lastIndex >= 1
            ? KeyOverlayLayout.groupedSpacing(
                between: group.keys[lastIndex - 1],
                and: lastKey,
                fontSize: groupedFontSize
            )
            : 0
        let keyWidth = KeyOverlayLayout.keyItemWidth(
            for: lastKey,
            characterMode: characterMode,
            fontSize: groupedFontSize,
            fallbackFontFamily: stageFallbackFontFamily
        )
        groupWidthCache[group.id] = previousWidth + gap + keyWidth
    }

    private func clearReleasedKeys() {
        releaseWorkItems.values.forEach { $0.cancel() }
        releaseWorkItems.removeAll()
        displayedKeys.removeAll()
    }

    /// 把"当前按住的所有修饰键 + 该普通键"作为一个完整快照追加到 Stage。
    /// 快照一旦追加就保留在历史中，松开修饰键/按键都不会移除它，
    /// 只会被 `stageMaxCharacters`/宽度推挤或超时清空。
    private func appendStageCombo(keyCode: UInt16, isModified: Bool, hasNonShiftModifier: Bool) {
        // 按 macOS 惯例顺序排列修饰键（⌃ ⌥ ⇧ ⌘），保证显示稳定、可预期。
        let activeModifiers = Self.sortedModifiers(in: pressedKeyCodes)

        // 若上一个字符正是同键、且本次没有非 shift 修饰键前缀，则合并为 ×N 计数。
        // 仅 shift 不阻止合并：shift 已体现在字符本身（⇧1 → !），⇧1 连按应显示 !×N。
        // 只有 ⌘/⌃/⌥ 这类会写入图标前缀的独立组合才不参与合并。
        let hasPrefixModifiers = activeModifiers.contains { Self.isNonShiftModifierKeyCode($0) }
        if collapseRepeatedKeys,
           !hasPrefixModifiers,
           let lastKey = displayedKeys.last,
           lastKey.keyCode == keyCode,
           lastKey.hasNonShiftModifier == hasNonShiftModifier,
           (characterMode != .modified || lastKey.isModified == isModified) {
            displayedKeys[displayedKeys.count - 1] = DisplayedKey(
                id: lastKey.id,
                keyCode: keyCode,
                isModified: isModified,
                hasNonShiftModifier: hasNonShiftModifier,
                pressCount: lastKey.pressCount + 1
            )
            // 徽章变宽：按"减旧键宽 + 新键宽"更新缓存，避免全量重测。
            if let cache = stageWidthCache {
                let oldWidth = KeyLabel.stageWidth(
                    for: lastKey,
                    characterMode: characterMode,
                    fontSize: stageFontSize,
                    fallbackFontFamily: stageFallbackFontFamily
                )
                let newWidth = KeyLabel.stageWidth(
                    for: displayedKeys[displayedKeys.count - 1],
                    characterMode: characterMode,
                    fontSize: stageFontSize,
                    fallbackFontFamily: stageFallbackFontFamily
                )
                stageWidthCache = cache - oldWidth + newWidth
            }
            trimStageCharacters()
            return
        }

        // 修饰键前缀规则与 grouped 一致：只有 shift 时靠字符体现（⇧1 → !）；
        // 含 ⌘/⌃/⌥ 时字符大写原样显示，所有修饰键全量写入（⌘⇧A）。
        let prefixModifiers: [UInt16] = hasNonShiftModifier
            ? activeModifiers
            : activeModifiers.filter { Self.isNonShiftModifierKeyCode($0) }
        func makeKey(_ code: UInt16) -> DisplayedKey {
            DisplayedKey(
                keyCode: code,
                isModified: isModified,
                hasNonShiftModifier: hasNonShiftModifier,
                pressCount: 1
            )
        }

        var appendedWidth: CGFloat = 0
        for modifierKeyCode in prefixModifiers {
            let key = makeKey(modifierKeyCode)
            displayedKeys.append(key)
            appendedWidth += KeyLabel.stageWidth(
                for: key,
                characterMode: characterMode,
                fontSize: stageFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
        }
        let key = makeKey(keyCode)
        displayedKeys.append(key)
        appendedWidth += KeyLabel.stageWidth(
            for: key,
            characterMode: characterMode,
            fontSize: stageFontSize,
            fallbackFontFamily: stageFallbackFontFamily
        )

        // 增量更新缓存（缺失时置 nil，交给 trim 全量测一次）。
        if let cache = stageWidthCache {
            stageWidthCache = cache + appendedWidth
        } else {
            stageWidthCache = nil
        }
        trimStageCharacters()
    }

    /// 是否为非 shift 修饰键（⌘/⌃/⌥）。
    private static func isNonShiftModifierKeyCode(_ keyCode: UInt16) -> Bool {
        groupedTextModifierKeyCodes.contains(keyCode) && !isShiftKeyCode(keyCode)
    }

    /// 把按键集合中的修饰键按 macOS 惯例顺序（⌃ ⌥ ⇧ ⌘）排列。
    private static func sortedModifiers(in keyCodes: [UInt16]) -> [UInt16] {
        let order: [UInt16: Int] = [
            59: 0, 62: 0,   // ⌃ control
            58: 1, 61: 1,   // ⌥ option
            56: 2, 60: 2,   // ⇧ shift
            54: 3, 55: 3    // ⌘ command
        ]
        return keyCodes
            .filter { modifierKeyCodes.contains($0) && order[$0] != nil }
            .sorted { (order[$0] ?? 9) < (order[$1] ?? 9) }
    }

    private static func isShiftKeyCode(_ keyCode: UInt16) -> Bool {
        keyCode == 56 || keyCode == 60
    }

    private func trimStageCharacters() {
        let usableWidth = KeyOverlayLayout.stageUsableWidth(stageWidth)
        // 优先使用增量维护的总宽；缺失时才全量测量一次。
        // 之后每移除一个字符就累减它的宽度，循环内不再重测。
        var width = stageWidthCache ?? measuredStageContentWidth()
        if width >= usableWidth {
            stageHasFilled = true
        }

        while !displayedKeys.isEmpty,
              (displayedKeys.count > stageMaxCharacters
                || (stageHasFilled && displayedKeys.count > 1 && width > usableWidth)) {
            let removed = displayedKeys.removeFirst()
            width -= KeyLabel.stageWidth(
                for: removed,
                characterMode: characterMode,
                fontSize: stageFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
        }
        stageWidthCache = displayedKeys.isEmpty ? 0 : width
    }

    private var stageContentWidth: CGFloat {
        measuredStageContentWidth()
    }

    /// 用当前配置测量整个 Stage 内容的宽度（单次全量）。
    private func measuredStageContentWidth() -> CGFloat {
        KeyOverlayLayout.measuredStageContentWidth(
            for: displayedKeys,
            characterMode: characterMode,
            fontSize: stageFontSize,
            fallbackFontFamily: stageFallbackFontFamily
        )
    }

    private func scheduleStageClear(after duration: Double) {
        stageClearWorkItem?.cancel()
        guard duration > 0 else {
            clearStageCharacters()
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.displayStyle == .stage else { return }
            self.clearStageCharacters()
        }
        stageClearWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    private func clearStageCharacters() {
        displayedKeys.removeAll()
        stageWidthCache = nil
        stageLastActivityTime = nil
        stageHasFilled = false
        stageClearWorkItem = nil
        revision &+= 1
    }

    private func recordStageInput() {
        stageLastInputTime = ProcessInfo.processInfo.systemUptime
        stageIsHidden = false
        guard stageIdleHideDuration > 0 else { return }
        scheduleStageHide(after: stageIdleHideDuration)
    }

    private func scheduleStageHide(after duration: Double) {
        stageIdleHideWorkItem?.cancel()
        guard duration > 0 else {
            stageIsHidden = true
            stageIdleHideWorkItem = nil
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.displayStyle == .stage else { return }
            self.stageIsHidden = true
            self.stageIdleHideWorkItem = nil
        }
        stageIdleHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    private func scheduleGroupExpiration(for groupId: UUID) {
        groupExpirationWorkItems[groupId]?.cancel()
        groupRemovalWorkItems[groupId]?.cancel()
        groupRemovalWorkItems[groupId] = nil
        // 淡出中途又来按键：复活该气泡，重新开始它的存活计时。
        if let index = groups.firstIndex(where: { $0.id == groupId }), groups[index].isExpiring {
            groups[index].isExpiring = false
        }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.groupExpirationWorkItems[groupId] = nil
            self.beginGroupFadeOut(for: groupId)
        }
        groupExpirationWorkItems[groupId] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + groupDuration, execute: workItem)
    }

    /// 到期后先标记为淡出（视图只改 opacity，气泡仍占位），
    /// 等淡出动画结束再从 groups 里真正移除。
    private func beginGroupFadeOut(for groupId: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupId }),
              !groups[index].isExpiring else { return }
        groups[index].isExpiring = true
        revision &+= 1

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.groupRemovalWorkItems[groupId] = nil
            guard let index = self.groups.firstIndex(where: { $0.id == groupId }) else { return }
            self.groups.remove(at: index)
            self.groupWidthCache[groupId] = nil
            self.revision &+= 1
        }
        groupRemovalWorkItems[groupId] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.groupFadeOutDuration, execute: workItem)
    }

    private func scheduleRelease(for keyCode: UInt16, after duration: Double? = nil) {
        releaseWorkItems[keyCode]?.cancel()

        let duration = duration ?? releaseDuration
        guard duration > 0 else {
            expire(keyCode)
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, !self.pressedKeyCodes.contains(keyCode) else { return }
            self.expire(keyCode)
        }
        releaseWorkItems[keyCode] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    private func expire(_ keyCode: UInt16) {
        releaseWorkItems[keyCode]?.cancel()
        releaseWorkItems[keyCode] = nil
        displayedKeys.removeAll { $0.keyCode == keyCode }
        revision &+= 1
    }
}

private nonisolated func keyEventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let model = Unmanaged<KeyDisplayModel>.fromOpaque(userInfo).takeUnretainedValue()

    MainActor.assumeIsolated {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            model.reenableEventTap()
        } else if type == .keyDown || type == .keyUp {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            model.handle(
                keyCode: keyCode,
                isDown: type == .keyDown,
                // isModified 只表示"是否影响字符输出"（shift / caps lock）。
                isModified: event.flags.contains(.maskShift) || event.flags.contains(.maskAlphaShift),
                // hasNonShiftModifier 表示按住了 ⌘/⌃/⌥，此时字符按大写原样显示。
                hasNonShiftModifier: event.flags.contains(.maskCommand)
                    || event.flags.contains(.maskControl)
                    || event.flags.contains(.maskAlternate),
                // 用于识别系统快捷键触发后由别的进程重放的同一按键事件。
                eventTimestamp: event.timestamp,
                eventSourcePID: event.getIntegerValueField(.eventSourceUnixProcessID)
            )
        } else if type == .leftMouseDown || type == .leftMouseUp {
            model.handleMouseButton(isLeft: true, isDown: type == .leftMouseDown)
        } else if type == .rightMouseDown || type == .rightMouseUp {
            model.handleMouseButton(isLeft: false, isDown: type == .rightMouseDown)
        } else if type == .flagsChanged {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            model.handleModifier(keyCode: keyCode)
        }
    }

    return Unmanaged.passUnretained(event)
}
#endif
