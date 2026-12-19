#if os(macOS)
import AppKit
import SwiftUI

enum OverlayPosition: String, CaseIterable, Identifiable {
    case topLeft
    case topCenter
    case topRight
    case centerLeft
    case center
    case centerRight
    case bottomLeft
    case bottomCenter
    case bottomRight

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .topLeft: "左上"
        case .topCenter: "上方居中"
        case .topRight: "右上"
        case .centerLeft: "左侧居中"
        case .center: "屏幕中央"
        case .centerRight: "右侧居中"
        case .bottomLeft: "左下"
        case .bottomCenter: "下方居中"
        case .bottomRight: "右下"
        }
    }

    var symbol: String {
        switch self {
        case .topLeft: "arrow.up.left"
        case .topCenter: "arrow.up"
        case .topRight: "arrow.up.right"
        case .centerLeft: "arrow.left"
        case .center: "circle.fill"
        case .centerRight: "arrow.right"
        case .bottomLeft: "arrow.down.left"
        case .bottomCenter: "arrow.down"
        case .bottomRight: "arrow.down.right"
        }
    }

    /// 分组气泡在竖直堆叠时的水平对齐方式，跟随所选位置。
    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .topLeft, .centerLeft, .bottomLeft: .leading
        case .topCenter, .center, .bottomCenter: .center
        case .topRight, .centerRight, .bottomRight: .trailing
        }
    }

    /// 分组气泡整体在面板内的竖直对齐方式，跟随所选位置。
    var verticalAlignment: VerticalAlignment {
        switch self {
        case .topLeft, .topCenter, .topRight: .top
        case .centerLeft, .center, .centerRight: .center
        case .bottomLeft, .bottomCenter, .bottomRight: .bottom
        }
    }
}

enum KeyCharacterMode: String, CaseIterable, Identifiable {
    case uppercase
    case lowercase
    case modified

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .uppercase: "全大写"
        case .lowercase: "全小写"
        case .modified: "跟随 Modifier"
        }
    }
}

enum KeyDisplayStyle: String, CaseIterable, Identifiable {
    case keycaps
    case grouped
    case stage

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .keycaps: "独立键帽"
        case .grouped: "按键分组"
        case .stage: "Stage"
        }
    }
}

/// 浮层显示在哪块屏幕上。
enum OverlayScreenTarget: Equatable {
    /// 跟随鼠标所在屏幕（找不到时回退主显示器）。
    case followMouse
    /// 固定在指定屏幕（按 CGDirectDisplayID 标识，唯一且稳定）。
    case screen(displayID: UInt32)

    /// 用于 @AppStorage 的字符串编码。
    /// - `"followMouse"` 表示跟随鼠标
    /// - 其它值为 displayID 的十进制字符串
    var storageValue: String {
        switch self {
        case .followMouse: "followMouse"
        case .screen(let id): String(id)
        }
    }

    init(storageValue: String) {
        if storageValue.isEmpty || storageValue == "followMouse" {
            self = .followMouse
        } else if let id = UInt32(storageValue) {
            self = .screen(displayID: id)
        } else {
            // 非法/旧格式值 → 回退跟随鼠标
            self = .followMouse
        }
    }
}

/// keycaps 模式的键帽配色主题（深色 / 浅色）。
enum KeycapTheme: String, CaseIterable, Identifiable {
    case dark
    case light

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .dark: "深色"
        case .light: "浅色"
        }
    }

    /// 键帽主体填充色。
    var bodyFill: Color {
        switch self {
        case .dark: .black.opacity(0.72)
        case .light: Color(white: 0.97)
        }
    }

    /// 底部露出的"侧壁/月牙"颜色：主体上暗下亮的层次。
    var sidewallFill: Color {
        switch self {
        case .dark: Color(white: 0.42)
        case .light: Color(white: 0.78)
        }
    }

    /// 字符颜色。
    var textColor: Color {
        switch self {
        case .dark: .white
        case .light: Color(white: 0.12)
        }
    }

    /// 键帽描边颜色。
    var strokeColor: Color {
        switch self {
        case .dark: .white.opacity(0.22)
        case .light: .black.opacity(0.16)
        }
    }
}

struct KeyOverlayConfiguration: Equatable {
    var position: OverlayPosition
    /// 各显示模式独立的字体大小 / 内边距（不再共用一个值）。
    var keycapsFontSize: CGFloat
    var keycapsPadding: CGFloat
    var groupedFontSize: CGFloat
    var groupedPadding: CGFloat
    var stageFontSize: CGFloat
    var keycapSpacing: CGFloat
    var edgeMargin: CGFloat
    var releaseDuration: Double
    var groupDuration: Double
    var groupWidthRatioPercent: Double
    var stageDuration: Double
    var stageMaxCharacters: Int
    var stageWidth: CGFloat
    var stageHeight: CGFloat
    var stageIdleHideDuration: Double
    var characterMode: KeyCharacterMode
    var displayStyle: KeyDisplayStyle
    var fallbackFontFamily: String
    /// grouped / stage 下是否把连续重复按键折叠为 ×N。关闭时逐个独立显示。
    var collapseRepeatedKeys: Bool
    /// keycaps 模式下是否让键帽有"被按下"的立体效果。
    var keycapPressEffect: Bool
    /// keycaps 模式的键帽配色主题。
    var keycapTheme: KeycapTheme
    /// 浮层显示目标屏幕。
    var screenTarget: OverlayScreenTarget
    /// 是否显示触摸板 1–4 指动作（私有 MultitouchSupport，默认关闭）。
    var trackpadIndicatorEnabled: Bool
    /// 需要显示的触摸手指数（1–4）。默认 2/3/4，单指默认不显示。
    var trackpadVisibleFingerCounts: Set<Int>
    /// 是否显示鼠标点击（左键 / 右键 / 左右键同时按下）。默认关闭。
    var mouseClickIndicatorEnabled: Bool
}

extension KeyOverlayConfiguration {
    /// 位掩码：bit0=1 指、bit1=2 指、bit2=3 指、bit3=4 指。
    /// 默认 0b1110：2/3/4 指显示，单指默认关闭（单指移动最频繁，很多用户不需要）。
    static let defaultTrackpadFingerMask = 0b1110

    static func trackpadFingerCounts(from mask: Int) -> Set<Int> {
        Set((1...4).filter { mask & (1 << ($0 - 1)) != 0 })
    }

    /// 从 UserDefaults（与 @AppStorage 同一批键）读取当前配置。
    /// 浮层据此渲染，不依赖设置窗口是否打开过。
    static func load(from defaults: UserDefaults = .standard) -> KeyOverlayConfiguration {
        func number(_ key: String, _ fallback: Double) -> Double {
            defaults.object(forKey: key) as? Double ?? fallback
        }
        func flag(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) as? Bool ?? fallback
        }
        func text(_ key: String, _ fallback: String) -> String {
            defaults.string(forKey: key) ?? fallback
        }

        let trackpadMask = defaults.object(forKey: "overlay.trackpadFingerMask") as? Int
            ?? Self.defaultTrackpadFingerMask
        // 旧版三个模式共用一个字体大小 / 内边距；新键缺失时用旧值兜底（设置界面还会把旧值写进新键）。
        let legacyFontSize = number("overlay.keyFontSize", 20)
        let legacyPadding = number("overlay.keyPadding", 8)

        var configuration = KeyOverlayConfiguration(
            position: OverlayPosition(rawValue: text("overlay.position", OverlayPosition.bottomCenter.rawValue)) ?? .bottomCenter,
            keycapsFontSize: number("overlay.keycapsFontSize", legacyFontSize),
            keycapsPadding: number("overlay.keycapsPadding", legacyPadding),
            groupedFontSize: number("overlay.groupedFontSize", legacyFontSize),
            groupedPadding: number("overlay.groupedPadding", legacyPadding),
            stageFontSize: number("overlay.stageFontSize", legacyFontSize),
            keycapSpacing: number("overlay.keycapSpacing", 6),
            edgeMargin: number("overlay.edgeMargin", 36),
            releaseDuration: number("overlay.releaseDuration", 0.5),
            groupDuration: number("overlay.groupDuration", 1.5),
            groupWidthRatioPercent: number("overlay.groupWidthRatioPercent", 40),
            stageDuration: number("overlay.stageDuration", 2),
            stageMaxCharacters: Int(number("overlay.stageMaxCharacters", 12)),
            stageWidth: number("overlay.stageWidth", Double(KeyOverlayLayout.defaultStageWidth)),
            stageHeight: number("overlay.stageHeight", Double(KeyOverlayLayout.defaultStageHeight)),
            stageIdleHideDuration: number("overlay.stageIdleHideDuration", 60),
            characterMode: KeyCharacterMode(rawValue: text("overlay.characterMode", KeyCharacterMode.uppercase.rawValue)) ?? .uppercase,
            displayStyle: KeyDisplayStyle(rawValue: text("overlay.displayStyle", KeyDisplayStyle.keycaps.rawValue)) ?? .keycaps,
            fallbackFontFamily: text("overlay.fallbackFontFamily", "PingFang SC"),
            collapseRepeatedKeys: flag("overlay.collapseRepeatedKeys", true),
            keycapPressEffect: flag("overlay.keycapPressEffect", true),
            keycapTheme: KeycapTheme(rawValue: text("overlay.keycapTheme", KeycapTheme.dark.rawValue)) ?? .dark,
            screenTarget: OverlayScreenTarget(storageValue: text("overlay.screenTarget", OverlayScreenTarget.followMouse.storageValue)),
            trackpadIndicatorEnabled: flag("overlay.trackpadIndicatorEnabled", false),
            trackpadVisibleFingerCounts: Self.trackpadFingerCounts(from: trackpadMask),
            mouseClickIndicatorEnabled: flag("overlay.mouseClickIndicatorEnabled", false)
        )
        configuration.stageMaxCharacters = min(max(configuration.stageMaxCharacters, 1), 100)
        configuration.stageWidth = min(
            max(configuration.stageWidth, KeyOverlayLayout.minimumStageWidth),
            KeyOverlayLayout.maximumStageWidth
        )
        configuration.stageHeight = min(
            max(configuration.stageHeight, KeyOverlayLayout.minimumStageHeight),
            KeyOverlayLayout.maximumStageHeight
        )
        return configuration
    }
}
#endif
