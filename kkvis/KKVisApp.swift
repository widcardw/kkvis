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
        // SwiftUI 可能稍后才创建窗口，监听窗口变化再补一次。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowChange(_:)),
            name: NSWindow.didBecomeMainNotification,
            object: nil
        )
    }

    @objc private func handleWindowChange(_ notification: Notification) {
        disableFullScreen(for: notification.object as? NSWindow)
    }

    /// 设置页是固定尺寸的工具窗口，禁止进入全屏（避免绿色的全屏按钮和 ⌃⌘F）。
    private func disableFullScreen(for window: NSWindow?) {
        let targets = window.map { [$0] } ?? NSApp.windows
        for target in targets where !(target is NSPanel) {
            target.collectionBehavior.remove(.fullScreenPrimary)
            target.collectionBehavior.insert(.fullScreenNone)
            target.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
}
#endif
