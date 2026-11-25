#if os(macOS)
import AppKit
import CoreGraphics
import Observation

struct DisplayedKey: Identifiable, Equatable {
    let id: UUID
    let keyCode: UInt16
    let isModified: Bool
    let pressCount: Int

    init(id: UUID = UUID(), keyCode: UInt16, isModified: Bool, pressCount: Int) {
        self.id = id
        self.keyCode = keyCode
        self.isModified = isModified
        self.pressCount = pressCount
    }
}

@MainActor
@Observable
final class KeyDisplayModel {
    private(set) var isMonitoring = false
    private(set) var pressedKeyCodes: [UInt16] = []
    private(set) var displayedKeys: [DisplayedKey] = []
    private(set) var stageHasFilled = false
    private(set) var stageIsHidden = false
    var showPermissionAlert = false
    private(set) var displayStyle = KeyDisplayStyle.keycaps

    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var releaseTasks: [UInt16: Task<Void, Never>] = [:]
    @ObservationIgnored private var stageClearTask: Task<Void, Never>?
    @ObservationIgnored private var stageIdleHideTask: Task<Void, Never>?
    @ObservationIgnored private var groupClearTask: Task<Void, Never>?
    @ObservationIgnored private var releaseDuration = 0.5
    @ObservationIgnored private var groupDuration = 1.5
    @ObservationIgnored private var stageDuration = 2.0
    @ObservationIgnored private var stageLastActivityTime: TimeInterval?
    @ObservationIgnored private var stageLastInputTime: TimeInterval?
    @ObservationIgnored private var stageIdleHideDuration = 60.0
    @ObservationIgnored private var stageLoggedModifierKeyCodes: Set<UInt16> = []
    @ObservationIgnored private var stageMaxCharacters = 12
    @ObservationIgnored private var stageWidth = KeyOverlayLayout.defaultStageWidth
    @ObservationIgnored private var stageFontSize: CGFloat = 20
    @ObservationIgnored private var stageFallbackFontFamily = "PingFang SC"
    @ObservationIgnored private var characterMode = KeyCharacterMode.uppercase
    @ObservationIgnored private var pressCounts: [UInt16: Int] = [:]
    @ObservationIgnored private var releaseTimes: [UInt16: TimeInterval] = [:]
    @ObservationIgnored private var lastCharacterKeyCode: UInt16?

    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    private static let stageTextModifierKeyCodes: Set<UInt16> = [54, 55, 58, 59, 61, 62]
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
        releaseTasks.values.forEach { $0.cancel() }
        releaseTasks.removeAll()
        stageClearTask?.cancel()
        stageClearTask = nil
        stageLastActivityTime = nil
        groupClearTask?.cancel()
        groupClearTask = nil
        pressedKeyCodes.removeAll()
        displayedKeys.removeAll()
        stageHasFilled = false
        stageLoggedModifierKeyCodes.removeAll()
        pressCounts.removeAll()
        releaseTimes.removeAll()
        lastCharacterKeyCode = nil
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

        for keyCode in Array(releaseTasks.keys) {
            releaseTasks[keyCode]?.cancel()
            guard let releasedAt = releaseTimes[keyCode] else { continue }
            let remaining = releaseDuration - (ProcessInfo.processInfo.systemUptime - releasedAt)
            scheduleRelease(for: keyCode, after: remaining)
        }
    }

    func setGroupDuration(_ duration: Double) {
        let duration = min(max(duration, 0.5), 5)
        guard duration != groupDuration else { return }
        groupDuration = duration
        guard displayStyle == .grouped, pressedKeyCodes.isEmpty, !displayedKeys.isEmpty else { return }
        scheduleGroupClear()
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
            stageIdleHideTask?.cancel()
            stageIdleHideTask = nil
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
        if displayStyle == .stage {
            trimStageCharacters()
        }
    }

    func setStageFont(size: CGFloat, fallbackFontFamily: String) {
        guard size != stageFontSize || fallbackFontFamily != stageFallbackFontFamily else { return }
        stageFontSize = size
        stageFallbackFontFamily = fallbackFontFamily
        if displayStyle == .stage {
            stageHasFilled = stageContentWidth >= KeyOverlayLayout.stageUsableWidth(stageWidth)
            trimStageCharacters()
        }
    }

    func setDisplayStyle(_ style: KeyDisplayStyle) {
        guard displayStyle != style else { return }
        displayStyle = style
        releaseTasks.values.forEach { $0.cancel() }
        releaseTasks.removeAll()
        stageClearTask?.cancel()
        stageClearTask = nil
        stageLastActivityTime = nil
        stageIdleHideTask?.cancel()
        stageIdleHideTask = nil
        stageLastInputTime = nil
        stageIsHidden = false
        stageHasFilled = false
        stageLoggedModifierKeyCodes.removeAll()
        groupClearTask?.cancel()
        groupClearTask = nil
        displayedKeys.removeAll()
        pressCounts.removeAll()
        releaseTimes.removeAll()
        lastCharacterKeyCode = nil
        if style == .stage {
            recordStageInput()
        }
    }

    fileprivate func handle(keyCode: UInt16, isDown: Bool, isModified: Bool = false) {
        if isDown {
            guard !pressedKeyCodes.contains(keyCode) else { return }

            let isModifier = Self.modifierKeyCodes.contains(keyCode)
            if displayStyle == .stage {
                pressedKeyCodes.append(keyCode)
                recordStageInput()
                stageLastActivityTime = ProcessInfo.processInfo.systemUptime
                scheduleStageClear(after: stageDuration)
                if isModifier {
                    appendStageModifiers(isModified: isModified)
                } else {
                    appendStageModifiers(isModified: isModified)
                    if let lastKey = displayedKeys.last,
                       lastKey.keyCode == keyCode,
                       (characterMode != .modified || lastKey.isModified == isModified) {
                        displayedKeys[displayedKeys.count - 1] = DisplayedKey(
                            id: lastKey.id,
                            keyCode: keyCode,
                            isModified: isModified,
                            pressCount: lastKey.pressCount + 1
                        )
                        trimStageCharacters()
                    } else {
                        displayedKeys.append(
                            DisplayedKey(keyCode: keyCode, isModified: isModified, pressCount: 1)
                        )
                        trimStageCharacters()
                    }
                }
                return
            }

            let previousCharacterKeyCode = lastCharacterKeyCode
            if !isModifier {
                lastCharacterKeyCode = keyCode
            }

            if displayStyle == .keycaps, pressedKeyCodes.isEmpty {
                clearReleasedKeys()
            } else if displayStyle == .grouped {
                groupClearTask?.cancel()
                groupClearTask = nil
            } else {
                releaseTasks[keyCode]?.cancel()
                releaseTasks[keyCode] = nil
            }

            let now = ProcessInfo.processInfo.systemUptime
            let previousRelease = releaseTimes.removeValue(forKey: keyCode)
            let previousCount = pressCounts[keyCode] ?? 0
            let repeatWindow = displayStyle == .grouped ? groupDuration : releaseDuration
            let isWithinRepeatWindow = previousRelease.map { now - $0 <= repeatWindow } == true
            let isRepeat: Bool
            if displayStyle == .grouped {
                isRepeat = displayedKeys.last?.keyCode == keyCode && isWithinRepeatWindow
            } else {
                isRepeat = (isModifier || previousCharacterKeyCode == keyCode) && isWithinRepeatWindow
            }
            let pressCount = isRepeat ? previousCount + 1 : 1
            pressCounts[keyCode] = pressCount
            pressedKeyCodes.append(keyCode)

            let key = DisplayedKey(keyCode: keyCode, isModified: isModified, pressCount: pressCount)
            if displayStyle == .grouped {
                if !isModifier && !isRepeat {
                    appendGroupedModifiers(isModified: isModified)
                }
                if isRepeat, let lastKey = displayedKeys.last {
                    displayedKeys[displayedKeys.count - 1] = DisplayedKey(
                        id: lastKey.id,
                        keyCode: keyCode,
                        isModified: isModified,
                        pressCount: pressCount
                    )
                } else {
                    displayedKeys.append(key)
                }
            } else if let index = displayedKeys.firstIndex(where: { $0.keyCode == keyCode }) {
                displayedKeys[index] = DisplayedKey(
                    id: displayedKeys[index].id,
                    keyCode: keyCode,
                    isModified: isModified,
                    pressCount: pressCount
                )
            } else {
                displayedKeys.append(key)
            }
        } else {
            guard pressedKeyCodes.contains(keyCode) else { return }
            pressedKeyCodes.removeAll { $0 == keyCode }
            if displayStyle == .stage {
                stageLoggedModifierKeyCodes.remove(keyCode)
                recordStageInput()
                return
            }
            releaseTimes[keyCode] = ProcessInfo.processInfo.systemUptime

            if displayStyle == .grouped {
                if pressedKeyCodes.isEmpty {
                    scheduleGroupClear()
                }
            } else {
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

    private func clearReleasedKeys() {
        releaseTasks.values.forEach { $0.cancel() }
        releaseTasks.removeAll()
        displayedKeys.removeAll()
    }

    private func appendGroupedModifiers(isModified: Bool) {
        let activeModifiers = pressedKeyCodes.filter {
            Self.groupedTextModifierKeyCodes.contains($0)
        }
        guard !activeModifiers.isEmpty else { return }

        let currentModifierSuffix = displayedKeys.suffix(activeModifiers.count).map(\.keyCode)
        guard currentModifierSuffix != activeModifiers else { return }

        for keyCode in activeModifiers {
            displayedKeys.append(
                DisplayedKey(keyCode: keyCode, isModified: isModified, pressCount: 1)
            )
        }
    }

    private func appendStageModifiers(isModified: Bool) {
        let activeModifiers = pressedKeyCodes.filter {
            Self.stageTextModifierKeyCodes.contains($0)
                || Self.isShiftKeyCode($0)
        }
        let hasShift = activeModifiers.contains(where: Self.isShiftKeyCode)
        let hasOtherModifier = activeModifiers.contains {
            Self.stageTextModifierKeyCodes.contains($0)
        }
        let eligibleModifiers = activeModifiers.filter {
            Self.stageTextModifierKeyCodes.contains($0)
                || (hasShift && hasOtherModifier && Self.isShiftKeyCode($0))
        }

        for keyCode in eligibleModifiers where !stageLoggedModifierKeyCodes.contains(keyCode) {
            displayedKeys.append(
                DisplayedKey(keyCode: keyCode, isModified: isModified, pressCount: 1)
            )
            stageLoggedModifierKeyCodes.insert(keyCode)
        }
        trimStageCharacters()
    }

    private static func isShiftKeyCode(_ keyCode: UInt16) -> Bool {
        keyCode == 56 || keyCode == 60
    }

    private func trimStageCharacters() {
        if stageContentWidth >= KeyOverlayLayout.stageUsableWidth(stageWidth) {
            stageHasFilled = true
        }

        while displayedKeys.count > stageMaxCharacters
            || (stageHasFilled && displayedKeys.count > 1
                && stageContentWidth > KeyOverlayLayout.stageUsableWidth(stageWidth)) {
            displayedKeys.removeFirst()
        }
    }

    private var stageContentWidth: CGFloat {
        KeyOverlayLayout.measuredStageContentWidth(
            for: displayedKeys,
            characterMode: characterMode,
            fontSize: stageFontSize,
            fallbackFontFamily: stageFallbackFontFamily
        )
    }

    private func scheduleStageClear(after duration: Double) {
        stageClearTask?.cancel()
        guard duration > 0 else {
            clearStageCharacters()
            return
        }

        let delay = UInt64(duration * 1_000_000_000)
        stageClearTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.displayStyle == .stage else { return }
            self.clearStageCharacters()
        }
    }

    private func clearStageCharacters() {
        displayedKeys.removeAll()
        stageLoggedModifierKeyCodes.removeAll()
        stageLastActivityTime = nil
        stageHasFilled = false
        stageClearTask = nil
    }

    private func recordStageInput() {
        stageLastInputTime = ProcessInfo.processInfo.systemUptime
        stageIsHidden = false
        guard stageIdleHideDuration > 0 else { return }
        scheduleStageHide(after: stageIdleHideDuration)
    }

    private func scheduleStageHide(after duration: Double) {
        stageIdleHideTask?.cancel()
        guard duration > 0 else {
            stageIsHidden = true
            stageIdleHideTask = nil
            return
        }

        let delay = UInt64(duration * 1_000_000_000)
        stageIdleHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.displayStyle == .stage else { return }
            self.stageIsHidden = true
            self.stageIdleHideTask = nil
        }
    }

    private func scheduleGroupClear() {
        groupClearTask?.cancel()
        let delay = UInt64(groupDuration * 1_000_000_000)
        groupClearTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.pressedKeyCodes.isEmpty else { return }
            self.displayedKeys.removeAll()
            self.groupClearTask = nil
            self.pressCounts.removeAll()
            self.releaseTimes.removeAll()
            self.lastCharacterKeyCode = nil
        }
    }

    private func scheduleRelease(for keyCode: UInt16, after duration: Double? = nil) {
        releaseTasks[keyCode]?.cancel()

        let duration = duration ?? releaseDuration
        guard duration > 0 else {
            expire(keyCode)
            return
        }

        let delay = UInt64(duration * 1_000_000_000)
        releaseTasks[keyCode] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.pressedKeyCodes.contains(keyCode) else { return }
            self.expire(keyCode)
        }
    }

    private func expire(_ keyCode: UInt16) {
        releaseTasks[keyCode]?.cancel()
        releaseTasks[keyCode] = nil
        displayedKeys.removeAll { $0.keyCode == keyCode }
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
                isModified: event.flags.contains(.maskShift) || event.flags.contains(.maskCommand) || event.flags.contains(.maskControl) || event.flags.contains(.maskAlternate)
            )
        } else if type == .flagsChanged {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            model.handleModifier(keyCode: keyCode)
        }
    }

    return Unmanaged.passUnretained(event)
}
#endif
