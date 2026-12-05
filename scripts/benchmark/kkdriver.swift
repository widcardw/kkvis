// KKvis 浮层性能测试的合成按键驱动。
//
// 用法：
//   kkdriver <pid> <duration> roll  <width> <stepMs>
//   kkdriver <pid> <duration> seq   <intervalMs> <holdMs> [single]
//   kkdriver <pid> <duration> burst <n> <holdMs> <gapMs>
//   kkdriver --check
//
// 行为：
//   1. 如果 App 还没开始监听，通过辅助功能按一下「开始显示」；
//   2. 把关掉的设置窗口隐藏起来（模拟"设置窗口关闭"的基线）；
//   3. 创建一个不可见的 key-sink 窗口成为前台，避免合成按键打到别的 App；
//   4. 按指定模式向 .cghidEventTap 发键，结束后释放所有按住的键。
//
// 依赖：
//   - 运行 kkdriver 的终端 / IDE 需要「辅助功能」权限（CGEventPost + AX）；
//   - kkvis 需要「输入监控」权限（App 自己的 CGEventTap）。
//
// 退出码：0 成功，2 无辅助功能权限，3 App 未开始监听，4 key-sink 未能前台，64 参数错误。
#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

let usage = """
用法：
  kkdriver <pid> <duration> roll  <width> <stepMs>
  kkdriver <pid> <duration> seq   <intervalMs> <holdMs> [single]
  kkdriver <pid> <duration> burst <n> <holdMs> <gapMs>
  kkdriver --check

模式：
  roll   同时按住 width 个键，每 stepMs 松开最旧的一个、按下新的一个（默认压测场景）
  seq    单键串行：按下 holdMs、间隔 intervalMs；带 single 时只按同一个键
  burst  同时按下 n 个键、保持 holdMs，全部松开后等待 gapMs，循环

duration 单位秒。--check 只检查辅助功能权限并退出。
"""

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(("kkdriver: " + message + "\n").data(using: .utf8)!)
    exit(code)
}

// MARK: - 辅助功能

func attribute(_ element: AXUIElement, _ key: String) -> AnyObject? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}

func findButton(_ element: AXUIElement, matching: (String, String) -> Bool) -> AXUIElement? {
    let description = attribute(element, kAXDescriptionAttribute) as? String ?? ""
    let title = attribute(element, kAXTitleAttribute) as? String ?? ""
    if (attribute(element, kAXRoleAttribute) as? String) == kAXButtonRole,
       matching(description, title) {
        return element
    }
    guard let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else {
        return nil
    }
    for child in children {
        if let match = findButton(child, matching: matching) {
            return match
        }
    }
    return nil
}

/// nil 表示找不到开始/停止按钮（例如窗口尚未建好）。
func monitoringState(_ app: AXUIElement) -> Bool? {
    if findButton(app, matching: { d, t in d.contains("停止显示") || t.contains("停止显示") || d.contains("Stop") || t.contains("Stop") }) != nil {
        return true
    }
    if findButton(app, matching: { d, t in d.contains("开始显示") || t.contains("开始显示") || d.contains("Start") || t.contains("Start") }) != nil {
        return false
    }
    return nil
}

func ensureMonitoring(pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)

    // 等主窗口/按钮出现（App 刚启动时可能还没建好）。
    var state: Bool?
    for _ in 0..<50 {
        state = monitoringState(app)
        if state != nil { break }
        usleep(100_000)
    }

    switch state {
    case true:
        return app
    case false:
        guard let startButton = findButton(app, matching: { d, t in
            d.contains("开始显示") || t.contains("开始显示") || d.contains("Start") || t.contains("Start")
        }) else {
            fail("找不到「开始显示」按钮", code: 3)
        }
        AXUIElementPerformAction(startButton, kAXPressAction as CFString)
        usleep(600_000)
        if monitoringState(app) != true {
            fail("按了「开始显示」但未进入监听；请检查 kkvis 的「输入监控」权限", code: 3)
        }
        return app
    case .none:
        // 按钮找不到：可能窗口已经关了但监听仍开着。继续，由调用方/runner 用
        // --has-overlay 确认浮层是否真的出现。
        FileHandle.standardError.write("kkdriver: 找不到开始/停止按钮，假设监听已开启\n".data(using: .utf8)!)
        return app
    }
}

/// 设置窗口从 AX 树里隐藏，模拟"设置窗口关闭"的基线。
func closeSettingsWindow(_ app: AXUIElement) {
    guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return }
    for window in windows {
        guard let title = attribute(window, kAXTitleAttribute) as? String else { continue }
        guard title.contains("KKvis") else { continue }
        guard let close = attribute(window, kAXCloseButtonAttribute) else { continue }
        AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
    }
}

// MARK: - 参数

let arguments = CommandLine.arguments
if arguments.count == 2, arguments[1] == "--check" {
    let trusted = AXIsProcessTrusted()
    print("AXIsProcessTrusted: \(trusted)")
    exit(trusted ? 0 : 2)
}
if arguments.count == 3, arguments[1] == "--has-overlay" {
    // 给 runner 用：目标进程是否有"浮层尺寸"的窗口（高度 10..400），
    // 用来在测量前确认监听/浮层真的起来了，避免静默测到 0%。
    guard let target = Int32(arguments[2]) else { exit(64) }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let found = list.contains { info in
        guard (info[kCGWindowOwnerPID as String] as? Int) == Int(target),
              let bounds = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
        let height = bounds["Height"] ?? 0
        return height > 10 && height < 400
    }
    exit(found ? 0 : 1)
}
guard arguments.count >= 5 else {
    print(usage)
    exit(64)
}
guard AXIsProcessTrusted() else {
    fail("当前进程没有「辅助功能」权限（系统设置 → 隐私与安全性 → 辅助功能）", code: 2)
}

guard let pid = pid_t(arguments[1]) else { fail("pid 无效", code: 64) }
guard let duration = Double(arguments[2]), duration > 0 else { fail("duration 无效", code: 64) }
let mode = arguments[3]
let modeArgs = Array(arguments.dropFirst(4)).compactMap(Double.init)

// MARK: - 合成事件

let eventSource = CGEventSource(stateID: .hidSystemState)
var heldKeys: [CGKeyCode] = []
var signalSources: [DispatchSourceSignal] = []

func post(_ code: CGKeyCode, _ down: Bool) {
    guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down) else {
        return
    }
    event.post(tap: .cghidEventTap)
}

func releaseAll() {
    // 留一点间隔：一批 keyUp 紧贴着进程退出时，系统可能在目标 App 处理完之前丢弃它们，
    // 造成“按键滞留”的假阳性（实测驱动立刻退出时 6 轮里有 1 轮出现）。
    for code in heldKeys {
        post(code, false)
        usleep(2_000)
    }
    heldKeys.removeAll()
}

/// 被 Ctrl-C / kill 时也把按住的键松开，避免系统里留下卡住的按键。
func installSignalHandlers() {
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    for sig in [SIGINT, SIGTERM] {
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler {
            releaseAll()
            usleep(200_000)
            print("\nkkdriver: interrupted, released keys")
            fflush(stdout)
            exit(130)
        }
        source.resume()
        signalSources.append(source)
    }
}

// MARK: - 前台 key-sink

installSignalHandlers()

let application = NSApplication.shared
application.setActivationPolicy(.regular)

// 先完成 AX 操作（开始监听、关设置窗口），再抢前台。
// App 刚启动时可能在稍后抢一次焦点，所以 activation 用重试循环。
let app = ensureMonitoring(pid: pid)
closeSettingsWindow(app)
usleep(300_000)

let sink = NSWindow(
    contentRect: NSRect(x: 20, y: 20, width: 240, height: 120),
    styleMask: [.borderless],
    backing: .buffered,
    defer: false
)
sink.isOpaque = false
sink.backgroundColor = .clear
sink.alphaValue = 0.01
sink.level = .normal
sink.ignoresMouseEvents = true
sink.collectionBehavior = [.canJoinAllSpaces]

final class SinkView: NSView {
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func flagsChanged(with event: NSEvent) {}
}

sink.contentView = SinkView(frame: sink.contentLayoutRect)
sink.makeKeyAndOrderFront(nil)

var becameFrontmost = false
for _ in 0..<10 {
    application.activate(ignoringOtherApps: true)
    sink.makeKey()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
        becameFrontmost = true
        break
    }
}
guard becameFrontmost else {
    let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
    fail("key-sink 未能成为前台应用（当前前台：\(front)），为避免按键打到别的 App 已退出", code: 4)
}

print("kkdriver: pid=\(pid) mode=\(mode)")
print("READY")
fflush(stdout)

// MARK: - 模式

let keys: [CGKeyCode] = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 17, 16, 32, 34, 31, 35,
                         12, 13, 14, 15, 6, 7, 8, 9, 11, 45, 46, 43, 47, 44, 39, 33]

switch mode {
case "roll":
    guard modeArgs.count >= 2, modeArgs[0] > 0 else { fail("roll 需要 width 和 stepMs", code: 64) }
    let width = Int(modeArgs[0])
    let step = modeArgs[1] / 1000.0
    for i in 0..<width {
        let code = keys[i % keys.count]
        post(code, true)
        heldKeys.append(code)
    }
    var next = width
    let deadline = Date().addingTimeInterval(duration)
    while Date() < deadline {
        let code = keys[next % keys.count]
        next += 1
        // 先按新键、再松最旧的键，保持同时按住的键数稳定。
        post(code, true)
        heldKeys.append(code)
        let oldest = heldKeys.removeFirst()
        post(oldest, false)
        RunLoop.current.run(until: Date().addingTimeInterval(step))
    }

case "seq":
    guard modeArgs.count >= 2, modeArgs[0] > 0, modeArgs[1] > 0 else {
        fail("seq 需要 intervalMs 和 holdMs", code: 64)
    }
    let interval = modeArgs[0] / 1000.0
    let hold = min(modeArgs[1] / 1000.0, interval)
    let single = arguments.count > 6 && arguments[6] == "single"
    let deadline = Date().addingTimeInterval(duration)
    var index = 0
    while Date() < deadline {
        let code = single ? keys[0] : keys[index % keys.count]
        index += 1
        post(code, true)
        heldKeys.append(code)
        RunLoop.current.run(until: Date().addingTimeInterval(hold))
        post(code, false)
        heldKeys.removeAll { $0 == code }
        let wait = interval - hold
        if wait > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(wait))
        }
    }

case "burst":
    guard modeArgs.count >= 3, modeArgs[0] > 0, modeArgs[1] > 0, modeArgs[2] >= 0 else {
        fail("burst 需要 n、holdMs、gapMs", code: 64)
    }
    let count = Int(modeArgs[0])
    let hold = modeArgs[1] / 1000.0
    let gap = modeArgs[2] / 1000.0
    let deadline = Date().addingTimeInterval(duration)
    var start = 0
    while Date() < deadline {
        for i in 0..<count {
            let code = keys[(start + i) % keys.count]
            post(code, true)
            heldKeys.append(code)
        }
        start += count
        RunLoop.current.run(until: Date().addingTimeInterval(hold))
        releaseAll()
        if gap > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(gap))
        }
    }

default:
    print(usage)
    exit(64)
}

releaseAll()
// 给目标 App / 系统时间消化最后一批 keyUp，再退出。
RunLoop.current.run(until: Date().addingTimeInterval(0.8))
print("DONE")
fflush(stdout)
#endif
