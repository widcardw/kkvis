#if os(macOS)
import AppKit
import CoreGraphics
import Observation

struct DisplayedKey: Identifiable, Equatable {
    let id: UUID
    let keyCode: UInt16
    let shiftPressed: Bool
    let pressCount: Int

    init(id: UUID = UUID(), keyCode: UInt16, shiftPressed: Bool, pressCount: Int) {
        self.id = id
        self.keyCode = keyCode
        self.shiftPressed = shiftPressed
        self.pressCount = pressCount
    }
}

@MainActor
@Observable
final class KeyDisplayModel {
    private(set) var isMonitoring = false
    private(set) var pressedKeyCodes: [UInt16] = []
    private(set) var displayedKeys: [DisplayedKey] = []
    var showPermissionAlert = false
    private(set) var displayStyle = KeyDisplayStyle.keycaps

    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var releaseTasks: [UInt16: Task<Void, Never>] = [:]
    @ObservationIgnored private var groupClearTask: Task<Void, Never>?
    @ObservationIgnored private var releaseDuration = 0.5
    @ObservationIgnored private var groupDuration = 1.5
    @ObservationIgnored private var pressCounts: [UInt16: Int] = [:]
    @ObservationIgnored private var releaseTimes: [UInt16: TimeInterval] = [:]
    @ObservationIgnored private var lastCharacterKeyCode: UInt16?

    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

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
        groupClearTask?.cancel()
        groupClearTask = nil
        pressedKeyCodes.removeAll()
        displayedKeys.removeAll()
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

    func setDisplayStyle(_ style: KeyDisplayStyle) {
        guard displayStyle != style else { return }
        displayStyle = style
        releaseTasks.values.forEach { $0.cancel() }
        releaseTasks.removeAll()
        groupClearTask?.cancel()
        groupClearTask = nil
        displayedKeys.removeAll()
        pressCounts.removeAll()
        releaseTimes.removeAll()
        lastCharacterKeyCode = nil
    }

    fileprivate func handle(keyCode: UInt16, isDown: Bool, shiftPressed: Bool = false) {
        if isDown {
            guard !pressedKeyCodes.contains(keyCode) else { return }

            let isModifier = Self.modifierKeyCodes.contains(keyCode)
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

            let key = DisplayedKey(keyCode: keyCode, shiftPressed: shiftPressed, pressCount: pressCount)
            if displayStyle == .grouped {
                if isRepeat, let lastKey = displayedKeys.last {
                    displayedKeys[displayedKeys.count - 1] = DisplayedKey(
                        id: lastKey.id,
                        keyCode: keyCode,
                        shiftPressed: shiftPressed,
                        pressCount: pressCount
                    )
                } else {
                    displayedKeys.append(key)
                }
            } else if let index = displayedKeys.firstIndex(where: { $0.keyCode == keyCode }) {
                displayedKeys[index] = DisplayedKey(
                    id: displayedKeys[index].id,
                    keyCode: keyCode,
                    shiftPressed: shiftPressed,
                    pressCount: pressCount
                )
            } else {
                displayedKeys.append(key)
            }
        } else {
            guard pressedKeyCodes.contains(keyCode) else { return }
            pressedKeyCodes.removeAll { $0 == keyCode }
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
                shiftPressed: event.flags.contains(.maskShift)
            )
        } else if type == .flagsChanged {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            model.handleModifier(keyCode: keyCode)
        }
    }

    return Unmanaged.passUnretained(event)
}
#endif
