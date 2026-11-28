#if os(macOS)
import SwiftUI

/// App 界面语言。同时供 SwiftUI 视图（`.environment(\.locale:)`）与 AppKit（托盘菜单）使用。
enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    static let storageKey = "app.interfaceLanguage"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .system: "跟随系统"
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    var locale: Locale {
        switch self {
        case .system: .autoupdatingCurrent
        case .english: Locale(identifier: "en")
        case .simplifiedChinese: Locale(identifier: "zh-Hans")
        }
    }

    /// 从 UserDefaults 读取当前选择的界面语言。
    static var current: InterfaceLanguage {
        InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// 显式加载指定语言的 .lproj bundle；`system` 时返回主 bundle。
    /// 注意：`String(localized:locale:)` 的 locale 只影响格式化，**不改变查表**，
    /// 所以 AppKit 侧要强制语言必须自己找 bundle。
    private static func localizedBundle(for language: InterfaceLanguage) -> Bundle {
        guard language != .system,
              let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return .main
        }
        return bundle
    }

    /// 用当前界面语言本地化一段纯文字 key（AppKit 侧使用；SwiftUI 侧靠 environment）。
    static func localized(_ key: String) -> String {
        let language = current
        let bundle = localizedBundle(for: language)
        // 纯文字 key：直接按 key 查表，缺失时回退 key 本身。
        return localizedString(in: bundle, key: key)
    }

    private static func localizedString(in bundle: Bundle, key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    /// 用当前界面语言按格式本地化，如 `localizedFormat("显示器 %d", 2)`。
    /// 用于带参数的文案，避免依赖 `String(localized:)` 的查表行为。
    static func localizedFormat(_ key: String, _ arguments: CVarArg...) -> String {
        let bundle = localizedBundle(for: current)
        let format = localizedString(in: bundle, key: key)
        return String(format: format, locale: current.locale, arguments: arguments)
    }
}
#endif
