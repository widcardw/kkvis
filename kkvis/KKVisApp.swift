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
        Window("按键可视化", id: "main") {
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
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭主窗口后 App 继续驻留菜单栏。
        false
    }
}
#endif
