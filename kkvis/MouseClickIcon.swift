#if os(macOS)
import SwiftUI

extension MouseClickState {
    var assetName: String {
        switch self {
        case .left: "MouseClickLeft"
        case .right: "MouseClickRight"
        case .both: "MouseClickBoth"
        }
    }

    var accessibilityLabel: LocalizedStringKey {
        switch self {
        case .left: "鼠标左键"
        case .right: "鼠标右键"
        case .both: "鼠标左右键"
        }
    }
}

/// 鼠标点击图标：左键 / 右键 / 左右键同时按下。
/// template 资源只提供形状，颜色由 `tint` 决定；
/// original 资源（preservesColors == true）直接使用 PDF 自带颜色（黑边+白填充），忽略 tint。
struct MouseClickIcon: View {
    let state: MouseClickState
    let size: CGFloat
    let tint: OverlayIconTint
    /// 为 true 时保留 PDF/SVG 自带颜色（例如黑边 + 白色填充），此时忽略 tint。
    /// 默认值由 convert.sh 自动生成到 MouseClickIconArtworkMode.swift。
    var preservesColors: Bool = MouseClickIconArtworkMode.preservesColors

    @ViewBuilder
    var body: some View {
        let base = Image(state.assetName)
            .renderingMode(preservesColors ? .original : .template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel(Text(state.accessibilityLabel))

        if preservesColors {
            base
        } else {
            base.foregroundStyle(tint.color)
        }
    }
}

#endif
