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

struct KeyOverlayConfiguration: Equatable {
    var position: OverlayPosition
    var fontSize: CGFloat
    var keyPadding: CGFloat
    var keycapSpacing: CGFloat
    var edgeMargin: CGFloat
    var releaseDuration: Double
    var groupDuration: Double
    var groupWidthRatioPercent: Double
    var stageDuration: Double
    var stageMaxCharacters: Int
    var stageWidth: CGFloat
    var stageIdleHideDuration: Double
    var characterMode: KeyCharacterMode
    var displayStyle: KeyDisplayStyle
    var fallbackFontFamily: String
    /// grouped / stage 下是否把连续重复按键折叠为 ×N。关闭时逐个独立显示。
    var collapseRepeatedKeys: Bool
    /// keycaps 模式下是否让键帽有"被按下"的立体效果。
    var keycapPressEffect: Bool
}
#endif
