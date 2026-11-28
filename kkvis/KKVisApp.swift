import SwiftUI

@main struct KKVisApp: App {
#if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var keyDisplayModel: KeyDisplayModel
    @State private var keyOverlayController: KeyOverlayController
    @State private var statusBar: StatusBarController?
    @Environment(\.openWindow) private var openWindow
#endif

#if os(macOS)
    init() {
        let model = KeyDisplayModel()
        let controller = KeyOverlayController()
        // 在 App 启动时就建立"模型变化 → 浮层更新"的订阅，
        // 不依赖设置窗口是否打开（关窗后浮层仍需响应按键）。
        // 注意：此时不创建 NSPanel（NSApplication 单例尚未就绪），
        // 面板创建由 AppDelegate 在 applicationDidFinishLaunching 后放行。
        controller.observe(model: model)
        _keyDisplayModel = State(initialValue: model)
        _keyOverlayController = State(initialValue: controller)
    }
#endif

    var body: some Scene {
#if os(macOS)
        // 用 Window 而不是 WindowGroup：保证全局只有唯一一个主窗口，
        // 反复从菜单栏打开也只会聚焦已有窗口，不会新建。
        Window("KKvis", id: "main") {
            ContentView(model: keyDisplayModel, overlayController: keyOverlayController)
                .onAppear {
                    ensureStatusBar()
                    // 视图出现时 NSApplication 必然已就绪，放行面板创建。
                    keyOverlayController.allowPanelCreation()
                }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 680, height: 700)
        .commands {
            // 去掉"新建窗口"(⌘N)：本 App 是单窗口语义，不应允许重复打开。
            CommandGroup(replacing: .newItem) {
                EmptyView()
            }
        }
#else
        WindowGroup {
            ContentView()
        }
#endif
    }

#if os(macOS)
    /// 菜单栏图标只创建一次，且不依赖主窗口是否可见。
    private func ensureStatusBar() {
        guard statusBar == nil else { return }
        statusBar = StatusBarController(model: keyDisplayModel) {
            openWindow(id: "main")
        }
    }
#endif
}

#if os(macOS)
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 由 App 注入：启动完成后才允许创建浮层 NSPanel。
    var onReady: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭主窗口后 App 继续驻留菜单栏。
        // 浮层更新订阅已移到 App 启动时建立（见 KKVisApp.init），
        // 因此窗口关闭后按键仍能正常显示。
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // NSApplication 单例已就绪：允许创建浮层面板，并推送一次当前状态。
        onReady?()
        disableFullScreen(for: nil)
        // SwiftUI 可能稍后才建好菜单/窗口，分几个时机补一次。
        removeFullScreenMenuItem()
        DispatchQueue.main.async { [weak self] in
            self?.removeFullScreenMenuItem()
            self?.disableFullScreen(for: nil)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowChange(_:)),
            name: NSWindow.didBecomeMainNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMenuChange(_:)),
            name: NSMenu.didAddItemNotification,
            object: nil
        )
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // 兜底：某些系统菜单会在切换 App 时重建。
        removeFullScreenMenuItem()
    }

    @objc private func handleWindowChange(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        disableFullScreen(for: window)
        installCloseToHide(on: window)
    }

    /// 把"关闭"改成"隐藏"，让设置窗口的视图状态得以保留。
    /// 用 windowShouldClose 返回 false + orderOut，而不是真正关闭。
    private func installCloseToHide(on window: NSWindow) {
        guard !(window is NSPanel) else { return }
        guard window.delegate !== self else { return }
        // 包一层原始 delegate，避免覆盖 SwiftUI 自己设置的行为。
        let proxy = WindowDelegateProxy(original: window.delegate)
        window.delegate = proxy
        windowDelegates[ObjectIdentifier(window)] = proxy
    }

    private var windowDelegates: [ObjectIdentifier: WindowDelegateProxy] = [:]

    @objc private func handleMenuChange(_ notification: Notification) {
        // 只处理主菜单树内的变化，避免递归过深。
        guard let menu = notification.object as? NSMenu,
              menu != NSApp.mainMenu else { return }
        if menu.items.contains(where: { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }) {
            removeFullScreenMenuItem()
        }
    }

    /// 设置页是固定尺寸的工具窗口，禁止进入全屏。
    private func disableFullScreen(for window: NSWindow?) {
        let targets = window.map { [$0] } ?? NSApp.windows
        for target in targets where !(target is NSPanel) {
            // 先清掉所有全屏相关位，再标记为不支持全屏。
            target.collectionBehavior.remove([.fullScreenPrimary, .fullScreenAuxiliary])
            target.collectionBehavior.insert(.fullScreenNone)
            target.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }

    /// 移除菜单栏「显示 > 进入全屏幕」项：仅设 collectionBehavior 不会隐藏该菜单项。
    private func removeFullScreenMenuItem() {
        removeFullScreenItems(in: NSApp.mainMenu)
    }

    private func removeFullScreenItems(in menu: NSMenu?) {
        guard let menu else { return }
        for item in menu.items.reversed() {
            if item.action == #selector(NSWindow.toggleFullScreen(_:)) {
                menu.removeItem(item)
            } else if let submenu = item.submenu {
                removeFullScreenItems(in: submenu)
            }
        }
    }
}

/// 转发所有 NSWindowDelegate 调用给原始 delegate，只拦截 windowShouldClose 改为隐藏。
@MainActor
private final class WindowDelegateProxy: NSObject, NSWindowDelegate {
    private weak var original: NSWindowDelegate?

    init(original: NSWindowDelegate?) {
        self.original = original
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 原始 delegate 若明确拒绝则尊重它。
        if let original, original.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))),
           original.windowShouldClose?(sender) == false {
            return false
        }
        sender.orderOut(nil)
        return false
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if original?.responds(to: aSelector) == true {
            return original
        }
        return super.forwardingTarget(for: aSelector)
    }
}
#endif
