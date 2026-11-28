import SwiftUI

@main struct KKVisApp: App {
#if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var keyDisplayModel = KeyDisplayModel()
    @State private var keyOverlayController = KeyOverlayController()
    @State private var statusBar: StatusBarController?
    @Environment(\.openWindow) private var openWindow
#endif

    var body: some Scene {
#if os(macOS)
        // 用 Window 而不是 WindowGroup：保证全局只有唯一一个主窗口，
        // 反复从菜单栏打开也只会聚焦已有窗口，不会新建。
        Window("KKvis", id: "main") {
            ContentView(model: keyDisplayModel, overlayController: keyOverlayController)
                .task {
                    // 菜单栏图标只创建一次；重复进入不会重复添加。
                    guard statusBar == nil else { return }
                    statusBar = StatusBarController(model: keyDisplayModel) {
                        // Window 是单例场景：重复调用只会聚焦已有窗口。
                        openWindow(id: "main")
                    }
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
}

#if os(macOS)
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭主窗口后 App 继续驻留菜单栏。
        false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        disableFullScreen(for: notification.object as? NSWindow)
    }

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
#endif
