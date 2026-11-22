#if os(macOS)
import AppKit
import CoreGraphics
import Observation

struct DisplayedKey: Identifiable, Equatable {
    let keyCode: UInt16
    let shiftPressed: Bool
    let pressCount: Int

    var id: UInt16 { keyCode }
}

@MainActor
@Observable
final class KeyDisplayModel {
    private(set) var isMonitoring = false
    private(set) var pressedKeyCodes: [UInt16] = []
    private(set) var displayedKeys: [DisplayedKey] = []
    var showPermissionAlert = false

    @ObservationIgnored private var eventTap: CFMachPort?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var releaseTasks: [UInt16: Task<Void, Never>] = [:]
    @ObservationIgnored private var releaseDuration = 0.5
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

    fileprivate func handle(keyCode: UInt16, isDown: Bool, shiftPressed: Bool = false) {
        if isDown {
            guard !pressedKeyCodes.contains(keyCode) else { return }

            if !Self.modifierKeyCodes.contains(keyCode) {
                if lastCharacterKeyCode != keyCode {
                    let previousCharacterKeys = pressCounts.keys.filter {
                        !Self.modifierKeyCodes.contains($0) && $0 != keyCode
                    }
                    previousCharacterKeys.forEach {
                        pressCounts.removeValue(forKey: $0)
                        releaseTimes.removeValue(forKey: $0)
                    }
                    displayedKeys = displayedKeys.map {
                        guard !Self.modifierKeyCodes.contains($0.keyCode), $0.keyCode != keyCode else {
                            return $0
                        }
                        return DisplayedKey(keyCode: $0.keyCode, shiftPressed: $0.shiftPressed, pressCount: 1)
                    }
                }
                lastCharacterKeyCode = keyCode
            }

            if pressedKeyCodes.isEmpty {
                clearReleasedKeys()
            } else {
                releaseTasks[keyCode]?.cancel()
                releaseTasks[keyCode] = nil
            }

            let now = ProcessInfo.processInfo.systemUptime
            let previousRelease = releaseTimes.removeValue(forKey: keyCode)
            let previousCount = pressCounts[keyCode] ?? 0
            let pressCount = previousRelease.map { now - $0 <= releaseDuration } == true
                ? previousCount + 1
                : 1
            pressCounts[keyCode] = pressCount
            pressedKeyCodes.append(keyCode)
            if let index = displayedKeys.firstIndex(where: { $0.keyCode == keyCode }) {
                displayedKeys[index] = DisplayedKey(
                    keyCode: keyCode,
                    shiftPressed: shiftPressed,
                    pressCount: pressCount
                )
            } else {
                displayedKeys.append(
                    DisplayedKey(keyCode: keyCode, shiftPressed: shiftPressed, pressCount: pressCount)
                )
            }
        } else {
            guard pressedKeyCodes.contains(keyCode) else { return }
            pressedKeyCodes.removeAll { $0 == keyCode }
            releaseTimes[keyCode] = ProcessInfo.processInfo.systemUptime
            scheduleRelease(for: keyCode)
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
