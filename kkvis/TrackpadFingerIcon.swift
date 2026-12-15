#if os(macOS)
import SwiftUI

/// 浮层指示图标的着色方式（template 资源用；original 资源忽略 tint）。
enum OverlayIconTint {
    /// 跟随键帽的深色/浅色主题（keycaps 模式默认）。
    case keycapTheme(KeycapTheme)
    /// 深浅主题共用一套颜色：适用于 light/dark 下设计一致的图标。
    case fixed(Color)
}

/// 兼容旧名字，触摸板调用点仍可使用。
typealias TrackpadFingerIconTint = OverlayIconTint

/// 1–4 指触摸板图标。
/// template 资源只提供形状，颜色由 `tint` 决定；
/// original 资源（preservesColors == true）直接使用 PDF 自带颜色，忽略 tint。
struct TrackpadFingerIcon: View {
    let count: Int
    let size: CGFloat
    let tint: OverlayIconTint
    /// 为 true 时保留 PDF/SVG 自带颜色（例如黑边 + 白色填充），此时忽略 tint。
    /// 默认值由 convert.sh 自动生成到 TrackpadIconArtworkMode.swift。
    var preservesColors: Bool = TrackpadIconArtworkMode.preservesColors

    @ViewBuilder
    var body: some View {
        let clamped = min(max(count, 1), 4)
        let base = Image("TrackpadFinger\(clamped)")
            .renderingMode(preservesColors ? .original : .template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            // 48 画布的 2/3 指图标视觉上略满，收缩一点与 24 画布统一。
            .scaleEffect(clamped == 2 || clamped == 3 ? 0.92 : 1.0)
            .accessibilityLabel(Text("触摸板 \(clamped) 指"))

        if preservesColors {
            base
        } else {
            base.foregroundStyle(tint.color)
        }
    }
}

extension OverlayIconTint {
    var color: Color {
        switch self {
        case .keycapTheme(let theme): theme.textColor
        case .fixed(let color): color
        }
    }
}
#endif
