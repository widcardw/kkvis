#if os(macOS)
import AppKit
import Foundation
import os
import QuartzCore

private nonisolated let trackpadLogger = Logger(subsystem: "win.widcard.kkvis", category: "Trackpad")

/// 一次“需要让浮层看到”的触摸状态变化。移动帧不会产生这个值。
struct TrackpadTouchUpdate: Sendable, Equatable {
    let count: Int
    let sequence: UInt64
}

/// 在 MultitouchSupport 的后台线程上做过滤。
/// 只有手指数量/显隐变化时才回调主线程；移动本身不触碰 UI。
nonisolated final class TrackpadTouchFilter: @unchecked Sendable {
    private struct ContactKey: Hashable {
        let device: Int
        let identifier: Int32
    }

    private struct Position {
        let x: Float
        let y: Float
    }

    private struct Configuration {
        var countDebounce: TimeInterval = 0.04
        var idleHideDelay: TimeInterval = 0.30
        /// 单帧移动的指数滑动平均阈值。静止手指的抖动达不到，慢速滑动可以。
        var movementScoreThreshold: Float = 0.0015
        var movementDecayTime: TimeInterval = 0.05
        var minContactSize: Float = 0.05
        var maxContactSize: Float = 1.3
        var maxFingers = 4
        var deviceFrameStaleAfter: TimeInterval = 0.5
    }

    private let configuration = Configuration()
    private let lock = NSLock()
    private let onUpdate: @Sendable (TrackpadTouchUpdate) -> Void
    private let watchdogQueue = DispatchQueue(label: "win.widcard.kkvis.trackpad-watchdog", qos: .utility)

    private var isRunning = false
    private var watchdog: DispatchSourceTimer?
    private var sequence: UInt64 = 0
    private var publishedCount = 0
    private var candidateCount = 0
    private var candidateSince: TimeInterval = 0
    private var lastActivity: TimeInterval = 0
    private var lastFrameTime: TimeInterval = 0
    private var deviceCounts: [Int: Int] = [:]
    private var lastDeviceFrame: [Int: TimeInterval] = [:]
    private var lastPositions: [Int: [Int32: Position]] = [:]
    private var movementScores: [Int: [Int32: Float]] = [:]

    init(onUpdate: @escaping @Sendable (TrackpadTouchUpdate) -> Void) {
        self.onUpdate = onUpdate
    }

    deinit {
        watchdog?.cancel()
    }

    func start() {
        let now = CACurrentMediaTime()
        lock.lock()
        isRunning = true
        // sequence 不重置：主线程靠它丢弃 stop/start 之间的乱序旧帧。
        publishedCount = 0
        candidateCount = 0
        candidateSince = now
        lastActivity = now
        lastFrameTime = now
        deviceCounts.removeAll()
        lastDeviceFrame.removeAll()
        lastPositions.removeAll()
        movementScores.removeAll()
        lock.unlock()
        ensureWatchdog()
    }

    func stop() {
        lock.lock()
        let wasVisible = publishedCount > 0
        isRunning = false
        let stopSequence = sequence &+ 1
        sequence = stopSequence
        publishedCount = 0
        candidateCount = 0
        deviceCounts.removeAll()
        lastDeviceFrame.removeAll()
        lastPositions.removeAll()
        movementScores.removeAll()
        lock.unlock()

        cancelWatchdog()
        if wasVisible {
            onUpdate(TrackpadTouchUpdate(count: 0, sequence: stopSequence))
        }
    }

    func handle(deviceIndex: Int, contacts: UnsafePointer<KKTouchContact>?, count: Int) {
        let now = CACurrentMediaTime()
        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }

        var valid: [(identifier: Int32, position: Position)] = []
        valid.reserveCapacity(min(count, 8))
        if let contacts, count > 0 {
            for index in 0..<count {
                let contact = contacts[index]
                guard contact.state == 3 || contact.state == 4 else { continue }
                guard contact.size >= configuration.minContactSize,
                      contact.size <= configuration.maxContactSize else { continue }
                guard contact.x.isFinite, contact.y.isFinite,
                      contact.x >= -0.1, contact.x <= 1.1,
                      contact.y >= -0.1, contact.y <= 1.1 else { continue }
                valid.append((
                    identifier: contact.identifier,
                    position: Position(x: contact.x, y: contact.y)
                ))
            }
        }

        let previousCount = deviceCounts[deviceIndex] ?? 0
        deviceCounts[deviceIndex] = valid.count
        lastDeviceFrame[deviceIndex] = now
        if valid.count != previousCount {
            lastActivity = now
        }

        let elapsed = max(0.001, now - lastFrameTime)
        lastFrameTime = now
        let decay = Float(exp(-elapsed / configuration.movementDecayTime))

        var positions: [Int32: Position] = [:]
        var scores: [Int32: Float] = [:]
        positions.reserveCapacity(valid.count)
        scores.reserveCapacity(valid.count)
        let previousPositions = lastPositions[deviceIndex] ?? [:]
        let previousScores = movementScores[deviceIndex] ?? [:]

        for contact in valid {
            let previous = previousPositions[contact.identifier]
            let delta: Float
            if let previous {
                delta = Float(hypot(
                    Double(contact.position.x - previous.x),
                    Double(contact.position.y - previous.y)
                ))
            } else {
                delta = 0
            }
            let score = (previousScores[contact.identifier] ?? 0) * decay + delta
            positions[contact.identifier] = contact.position
            scores[contact.identifier] = score
            if score >= configuration.movementScoreThreshold {
                lastActivity = now
            }
        }
        lastPositions[deviceIndex] = positions
        movementScores[deviceIndex] = scores

        let update = evaluateLocked(now: now)
        lock.unlock()

        if let update {
            onUpdate(update)
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        let update = evaluateLocked(now: now)
        lock.unlock()

        if let update {
            onUpdate(update)
        }
    }

    private func evaluateLocked(now: TimeInterval) -> TrackpadTouchUpdate? {
        // 设备停止送帧（休眠/断开）时，旧计数会一直留在 deviceCounts 里。
        var rawCount = 0
        for (device, count) in deviceCounts {
            let last = lastDeviceFrame[device] ?? 0
            guard now - last <= configuration.deviceFrameStaleAfter else { continue }
            rawCount = max(rawCount, count)
        }
        if rawCount > configuration.maxFingers {
            rawCount = 0
        }

        if rawCount != candidateCount {
            candidateCount = rawCount
            candidateSince = now
        }
        guard now - candidateSince >= configuration.countDebounce else {
            return nil
        }

        var target = candidateCount
        if target > 0, now - lastActivity > configuration.idleHideDelay {
            target = 0
        }
        guard target != publishedCount else {
            return nil
        }

        publishedCount = target
        sequence &+= 1
        return TrackpadTouchUpdate(count: target, sequence: sequence)
    }

    private func ensureWatchdog() {
        lock.lock()
        if watchdog == nil {
            let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
            timer.schedule(
                deadline: .now() + 0.25,
                repeating: 0.25,
                leeway: .milliseconds(50)
            )
            timer.setEventHandler { [weak self] in
                self?.tick()
            }
            watchdog = timer
            timer.resume()
        }
        lock.unlock()
    }

    private func cancelWatchdog() {
        lock.lock()
        let timer = watchdog
        watchdog = nil
        lock.unlock()
        timer?.cancel()
    }
}

/// 拥有 C monitor 与过滤器的生命周期。start/stop 只在主线程调用；
/// C 回调进入 TrackpadTouchFilter，再按需切回主线程。
nonisolated final class TrackpadTouchMonitor: @unchecked Sendable {
    static let isSupported: Bool = KKTouchMonitorIsAvailable() != 0

    /// 在主线程调用。
    var onCountChange: (@Sendable (TrackpadTouchUpdate) -> Void)?

    private var filter: TrackpadTouchFilter!
    private let lock = NSLock()
    private var monitor: UnsafeMutableRawPointer?
    private var running = false
    private var shouldBeRunning = false
    private var wakeObserver: NSObjectProtocol?
    private var restartWorkItem: DispatchWorkItem?

    init() {
        filter = nil
        filter = TrackpadTouchFilter { [weak self] update in
            self?.publish(update)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleWakeRestart()
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        restartWorkItem?.cancel()
        lock.lock()
        let monitor = self.monitor
        self.monitor = nil
        running = false
        shouldBeRunning = false
        lock.unlock()
        if let monitor {
            KKTouchMonitorStop(monitor)
        }
    }

    func start() {
        guard Self.isSupported else { return }
        lock.lock()
        shouldBeRunning = true
        if running {
            lock.unlock()
            return
        }
        if monitor == nil {
            let context = Unmanaged.passUnretained(filter).toOpaque()
            monitor = KKTouchMonitorCreate(trackpadTouchFrameHandler, context)
        }
        let monitor = self.monitor
        lock.unlock()

        guard let monitor else {
            trackpadLogger.error("Touch monitor unavailable")
            return
        }

        let started = KKTouchMonitorStart(monitor)
        lock.lock()
        running = true
        lock.unlock()
        filter.start()
        trackpadLogger.info("Trackpad touch monitor started (\(started, privacy: .public) devices)")
    }

    func stop() {
        lock.lock()
        shouldBeRunning = false
        lock.unlock()
        stopDevicesOnly()
    }

    private func stopDevicesOnly() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        let monitor = self.monitor
        lock.unlock()

        if let monitor {
            KKTouchMonitorStop(monitor)
        }
        filter.stop()
        trackpadLogger.info("Trackpad touch monitor stopped")
    }

    private func publish(_ update: TrackpadTouchUpdate) {
        #if DEBUG
        trackpadLogger.debug("Touch count \(update.count, privacy: .public), seq \(update.sequence, privacy: .public)")
        #endif
        DispatchQueue.main.async { [weak self] in
            self?.onCountChange?(update)
        }
    }

    private func scheduleWakeRestart() {
        lock.lock()
        guard shouldBeRunning else {
            lock.unlock()
            return
        }
        lock.unlock()

        restartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restartWorkItem = nil
            self.stopDevicesOnly()

            let retry = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let shouldStart = self.shouldBeRunning
                self.lock.unlock()
                if shouldStart {
                    self.start()
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: retry)
        }
        restartWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }
}

/// C 回调不能捕获上下文，因此用全局函数指针 + Unmanaged context。
private nonisolated(unsafe) let trackpadTouchFrameHandler: KKTouchFrameHandler = {
    context, deviceIndex, contacts, count, _ in
    guard let context else { return }
    let filter = Unmanaged<TrackpadTouchFilter>.fromOpaque(context).takeUnretainedValue()
    filter.handle(
        deviceIndex: Int(deviceIndex),
        contacts: contacts,
        count: Int(count)
    )
}
#endif
