#if os(macOS)
import SwiftUI

/// 1–4 指触摸板图标。资源是矢量 PDF + template，颜色由调用方决定。
struct TrackpadFingerIcon: View {
    let count: Int
    let size: CGFloat
    let color: Color

    var body: some View {
        let clamped = min(max(count, 1), 4)
        Image("TrackpadFinger\(clamped)")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(color)
            // 48 画布的 2/3 指图标视觉上略满，收缩一点与 24 画布统一。
            .scaleEffect(clamped == 2 || clamped == 3 ? 0.92 : 1.0)
            .accessibilityLabel(Text("触摸板 \(clamped) 指"))
    }
}
#endif
