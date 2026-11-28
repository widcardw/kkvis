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

    /// 用当前界面语言本地化一段文字（AppKit 侧使用；SwiftUI 侧靠 environment）。
    static func localized(_ value: String.LocalizationValue) -> String {
        String(localized: value, locale: current.locale)
    }
}
#endif
