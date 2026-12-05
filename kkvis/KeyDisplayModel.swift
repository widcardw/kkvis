#if os(macOS)
import AppKit
import CoreGraphics
import Observation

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

    init(id: UUID = UUID(), keys: [DisplayedKey] = [], createdAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.id = id
        self.keys = keys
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

    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var releaseWorkItems: [UInt16: DispatchWorkItem] = [:]
    @ObservationIgnored private var stageClearWorkItem: DispatchWorkItem?
    @ObservationIgnored private var stageIdleHideWorkItem: DispatchWorkItem?
    @ObservationIgnored private var groupExpirationWorkItems: [UUID: DispatchWorkItem] = [:]
    /// 每个气泡已测量的内容宽度缓存（key: group.id），避免每次按键都全量重测已有字符。
    /// 失效条件：气泡 keys 变化 / 字号、字符模式、字体变化（此时整体清空）。
    @ObservationIgnored private var groupWidthCache: [UUID: CGFloat] = [:]
    /// Stage 内容总宽度缓存（避免每次按键全量重测）。
    /// 追加/合并时增量累加，裁剪时增量累减；配置或清空时置 nil 触发重算。
    @ObservationIgnored private var stageWidthCache: CGFloat?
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
    @ObservationIgnored private var stageFallbackFontFamily = "PingFang SC"
    @ObservationIgnored private var characterMode = KeyCharacterMode.uppercase
    @ObservationIgnored private var pressCounts: [UInt16: Int] = [:]
    @ObservationIgnored private var releaseTimes: [UInt16: TimeInterval] = [:]
    @ObservationIgnored private var lastCharacterKeyCode: UInt16?

    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    private static let stageTextModifierKeyCodes: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62]
    private static let groupedTextModifierKeyCodes: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62]

    func startMonitoring() {
        guard CGPreflightListenEventAccess() || CGRequestListenEventAccess() else {
            showPermissionAlert = true
            return
        }

        guard eventTap == nil else {
            isMonitoring = true
            return
        }

        let eventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(eventMask),
            callback: keyEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            showPermissionAlert = true
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0) else {
            CFMachPortInvalidate(eventTap)
            showPermissionAlert = true
            return
        }

        self.eventTap = eventTap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
        isMonitoring = true
    }

    func stopMonitoring() {
        isMonitoring = false
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
        releaseWorkItems.values.forEach { $0.cancel() }
        releaseWorkItems.removeAll()
        stageClearWorkItem?.cancel()
        stageClearWorkItem = nil
        stageLastActivityTime = nil
        groupExpirationWorkItems.values.forEach { $0.cancel() }
        groupExpirationWorkItems.removeAll()
        pressedKeyCodes.removeAll()
        displayedKeys.removeAll()
        groups.removeAll()
        groupWidthCache.removeAll()
        stageHasFilled = false
        pressCounts.removeAll()
        releaseTimes.removeAll()
        lastCharacterKeyCode = nil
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

    func setDisplayStyle(_ style: KeyDisplayStyle) {
        guard displayStyle != style else { return }
        displayStyle = style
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
        displayedKeys.removeAll()
        groups.removeAll()
        groupWidthCache.removeAll()
        pressCounts.removeAll()
        releaseTimes.removeAll()
        lastCharacterKeyCode = nil
        if style == .stage {
            recordStageInput()
        }
        revision &+= 1
    }

    fileprivate func handle(keyCode: UInt16, isDown: Bool, isModified: Bool = false, hasNonShiftModifier: Bool = false) {
        // 自动重复（按住不放的 keyDown）和"松开未按下的键"不改变任何显示状态，
        // 直接返回，避免它们也发 revision 通知造成无谓重绘。
        if isDown {
            guard !pressedKeyCodes.contains(keyCode) else { return }
        } else {
            guard pressedKeyCodes.contains(keyCode) else { return }
        }
        handleImpl(keyCode: keyCode, isDown: isDown, isModified: isModified, hasNonShiftModifier: hasNonShiftModifier)
        revision &+= 1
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

    fileprivate func reenableEventTap() {
        guard isMonitoring, let eventTap else { return }
        CGEvent.tapEnable(tap: eventTap, enable: true)
    }

    /// 把按键追加到当前活跃气泡；若不存在或已满，则新建气泡。
    private func appendGroupedKey(keyCode: UInt16, isModified: Bool, hasNonShiftModifier: Bool) {
        // 按 macOS 惯例顺序排列修饰键（⌃ ⌥ ⇧ ⌘），保证显示稳定可预期。
        let activeModifiers = Self.sortedModifiers(in: pressedKeyCodes)
        let maxWidth = KeyOverlayLayout.groupedMaxWidth(
            ratioPercent: groupWidthRatioPercent,
            fontSize: stageFontSize,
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
                        fontSize: stageFontSize
                    )
                } ?? 0
                let widthAfterAppend = baseWidth + gap + KeyOverlayLayout.keyItemWidth(
                    for: newKey,
                    characterMode: characterMode,
                    fontSize: stageFontSize,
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
        if collapseRepeatedKeys,
           let lastKey = current.keys.last,
           lastKey.keyCode == keyCode,
           lastKey.hasNonShiftModifier == hasNonShiftModifier,
           (characterMode != .modified || lastKey.isModified == isModified) {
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
        updateGroupWidthCache(for: current)
        // 只要气泡还在接收按键，就重置它的存活计时：
        // 活跃气泡不会中途消失，停止输入 groupDuration 秒后才淡出。
        scheduleGroupExpiration(for: current.id)
    }

    /// 追加按键后增量维护该气泡的宽度缓存。
    private func updateGroupWidthCache(for group: KeyGroup) {
        guard let lastIndex = group.keys.indices.last else {
            groupWidthCache[group.id] = 0
            return
        }
        let lastKey = group.keys[lastIndex]

        // 合并进上一个键（×N）时，宽度会因徽章变化而不确定，直接对该键重测一次。
        if lastIndex > 0, group.keys[lastIndex - 1].keyCode == lastKey.keyCode {
            let previousWidth = groupWidthCache[group.id] ?? 0
            let oldKeyWidth = KeyOverlayLayout.keyItemWidth(
                for: DisplayedKey(
                    keyCode: lastKey.keyCode,
                    isModified: lastKey.isModified,
                    hasNonShiftModifier: lastKey.hasNonShiftModifier,
                    pressCount: max(1, lastKey.pressCount - 1)
                ),
                characterMode: characterMode,
                fontSize: stageFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
            let newKeyWidth = KeyOverlayLayout.keyItemWidth(
                for: lastKey,
                characterMode: characterMode,
                fontSize: stageFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
            groupWidthCache[group.id] = previousWidth - oldKeyWidth + newKeyWidth
            return
        }

        // 新增一个键：缓存宽度 + 间距 + 新键宽度。
        let baseWidth = groupWidthCache[group.id] ?? 0
        let gap: CGFloat = lastIndex >= 1
            ? KeyOverlayLayout.groupedSpacing(
                between: group.keys[lastIndex - 1],
                and: lastKey,
                fontSize: stageFontSize
            )
            : 0
        let keyWidth = KeyOverlayLayout.keyItemWidth(
            for: lastKey,
            characterMode: characterMode,
            fontSize: stageFontSize,
            fallbackFontFamily: stageFallbackFontFamily
        )

        // 缓存缺失（新建气泡或刚换屏）时回退到全量测量，保证正确。
        guard groupWidthCache[group.id] != nil else {
            groupWidthCache[group.id] = KeyOverlayLayout.groupWidth(
                forKeys: group.keys,
                characterMode: characterMode,
                fontSize: stageFontSize,
                fallbackFontFamily: stageFallbackFontFamily
            )
            return
        }
        groupWidthCache[group.id] = baseWidth + gap + keyWidth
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
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.groups.removeAll { $0.id == groupId }
            self.groupExpirationWorkItems[groupId] = nil
            self.groupWidthCache[groupId] = nil
            self.revision &+= 1
        }
        groupExpirationWorkItems[groupId] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + groupDuration, execute: workItem)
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
                    || event.flags.contains(.maskAlternate)
            )
        } else if type == .flagsChanged {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            model.handleModifier(keyCode: keyCode)
        }
    }

    return Unmanaged.passUnretained(event)
}
#endif
