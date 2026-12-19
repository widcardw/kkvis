#if os(macOS)
import AppKit
import SwiftUI

/// 系统托盘（菜单栏图标）控制器。
/// 通过 UserDefaults 与 ContentView 的 @AppStorage 联动：
/// 勾选显示模式会写入 `overlay.displayStyle`，ContentView 的 onChange 会同步到模型。
@MainActor
final class StatusBarController {
    private let statusItem: NSStatusItem
    private let model: KeyDisplayModel
    private let openMainWindow: () -> Void
    private var defaultsObserver: NSObjectProtocol?
    /// 托盘菜单只依赖显示模式、界面语言和捕获状态（捕获状态另由 `observeMonitoring` 驱动）。
    /// UserDefaults.didChangeNotification 也可能来自滑块、窗口 frame 等无关配置，
    /// 记住上次重建时的相关值，没变就不重建整个 NSMenu。
    private struct MenuSignature: Equatable {
        let displayStyle: String
        let interfaceLanguage: String
    }
    private var lastMenuSignature: MenuSignature?

    private var currentMenuSignature: MenuSignature {
        MenuSignature(
            displayStyle: UserDefaults.standard.string(forKey: "overlay.displayStyle") ?? "",
            interfaceLanguage: InterfaceLanguage.current.rawValue
        )
    }

    init(model: KeyDisplayModel, openMainWindow: @escaping () -> Void) {
        self.model = model
        self.openMainWindow = openMainWindow
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        configureButton()
        rebuildMenu()
        observeChanges()
        observeMonitoring()
    }

    /// 根据当前捕获状态更新菜单栏图标：捕获中用键盘图标，停止时用带省略号的键盘。
    private func configureButton() {
        guard let button = statusItem.button else { return }
        button.image = NSImage(
            systemSymbolName: model.isMonitoring ? "keyboard" : "keyboard.badge.ellipsis",
            accessibilityDescription: "KKvis"
        )
        button.image?.isTemplate = true
        button.toolTip = model.isMonitoring
            ? InterfaceLanguage.localized("KKvis（捕获中）")
            : InterfaceLanguage.localized("KKvis（已停止）")
        button.appearsDisabled = !model.isMonitoring
    }

    /// 用 Observation 追踪 `isMonitoring`，状态一变就刷新图标。
    private func observeMonitoring() {
        withObservationTracking {
            _ = model.isMonitoring
        } onChange: { [weak self] in
            // onChange 会在任意线程触发，统一切回主线程处理并重新订阅。
            DispatchQueue.main.async {
                guard let self else { return }
                self.configureButton()
                self.rebuildMenu()
                self.observeMonitoring()
            }
        }
    }

    /// 监听与菜单相关的变化，及时刷新菜单勾选状态。
    private func observeChanges() {
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.currentMenuSignature != self.lastMenuSignature else { return }
                self.rebuildMenu()
            }
        }
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    private func rebuildMenu() {
        lastMenuSignature = currentMenuSignature
        let menu = NSMenu()

        // 捕获开关
        let captureItem = NSMenuItem(
            title: model.isMonitoring ? InterfaceLanguage.localized("停止捕获按键") : InterfaceLanguage.localized("开始捕获按键"),
            action: #selector(toggleCapture),
            keyEquivalent: ""
        )
        captureItem.target = self
        menu.addItem(captureItem)

        menu.addItem(.separator())

        // 显示模式（单选）
        let styleHeader = NSMenuItem(title: InterfaceLanguage.localized("显示模式"), action: nil, keyEquivalent: "")
        styleHeader.isEnabled = false
        menu.addItem(styleHeader)

        let currentStyle = KeyDisplayStyle(
            rawValue: UserDefaults.standard.string(forKey: "overlay.displayStyle") ?? ""
        ) ?? .keycaps

        for style in KeyDisplayStyle.allCases {
            let item = NSMenuItem(
                title: style.titleString,
                action: #selector(selectStyle(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = style.rawValue
            item.state = (style == currentStyle) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(
            title: InterfaceLanguage.localized("显示主界面"),
            action: #selector(showMainWindow),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: InterfaceLanguage.localized("退出"),
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func toggleCapture() {
        if model.isMonitoring {
            model.stopMonitoring()
        } else {
            model.startMonitoring()
        }
        rebuildMenu()
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        UserDefaults.standard.set(raw, forKey: "overlay.displayStyle")
        rebuildMenu()
    }

    @objc private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        // 优先聚焦/还原已存在的主窗口，避免重复创建。
        if let existing = mainWindow() {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            return
        }
        openMainWindow()
    }

    /// 找到已存在的主窗口（我们的内容视图所在的普通窗口）。
    private func mainWindow() -> NSWindow? {
        NSApp.windows.first { window in
            window.canBecomeMain && !(window is NSPanel) && window.isVisible
        } ?? NSApp.windows.first { window in
            window.canBecomeMain && !(window is NSPanel)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

extension KeyDisplayStyle {
    /// 供 AppKit 菜单（非 SwiftUI）使用的纯字符串标题。
    var titleString: String {
        switch self {
        case .keycaps: InterfaceLanguage.localized("独立键帽")
        case .grouped: InterfaceLanguage.localized("按键分组")
        case .stage: "Stage"
        }
    }
}
#endif
