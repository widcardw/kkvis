#if os(macOS)
import SwiftUI

struct KeycapsOverlayView: View {
    let keys: [DisplayedKey]
    let pressedKeyCodes: [UInt16]
    let configuration: KeyOverlayConfiguration

    var body: some View {
        let keySize = configuration.fontSize + configuration.keyPadding * 2 + 12
        HStack(spacing: 0) {
            ForEach(Array(keys.enumerated()), id: \.element.id) { index, key in
                keycap(for: key, keySize: keySize)
                    .padding(
                        .leading,
                        index == 0
                            ? 0
                            : KeyOverlayLayout.spacing(
                                between: keys[index - 1],
                                and: key,
                                additionalSpacing: configuration.keycapSpacing,
                                specialKeySpacing: 0
                            )
                    )
            }
        }
    }

    private func keycap(for key: DisplayedKey, keySize: CGFloat) -> some View {
        let isPressed = pressedKeyCodes.contains(key.keyCode)
        let isEffectPressed = configuration.keycapPressEffect && isPressed
        let pressDepth = configuration.keycapPressEffect ? min(3, keySize * 0.09) : 0
        let corner = keySize * 0.25
        // 静止：露出 depth 高的底部月牙；按下：depth 归零，两层重合。
        let depth = isEffectPressed ? 0 : pressDepth
        // 深色主体居中于 (keySize - depth)，因此其中心比键帽中心上移 depth/2；
        // 文字跟随主体中心，实现"静止略偏上、按下回到正中"。
        let textOffsetY = -depth / 2

        let theme = configuration.keycapTheme

        return ZStack(alignment: .top) {
            // 底层：不透明色，就是露出的"月牙"（键帽侧壁）。
            // 用固定实色而不是半透明：比主体亮一档，深/浅背景下都能看出立体层次。
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.sidewallFill)

            // 上层：主体。整体高度比键帽矮 depth，圆角保持不变，
            // 于是底部露出一道随圆角自然收窄的月牙，吸附在键帽下沿。
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.bodyFill)
                .frame(height: max(0, keySize - depth))

            Text(KeyLabel.name(for: key, mode: configuration.characterMode))
                .font(
                    KeyOverlayFont.font(
                        size: configuration.fontSize,
                        weight: .semibold,
                        fallbackFamily: configuration.fallbackFontFamily
                    )
                )
                .lineLimit(1)
                .minimumScaleFactor(0.35)
                .foregroundStyle(theme.textColor)
                .padding(configuration.keyPadding)
                // 深色主体比键帽矮 depth，其中心上移 depth/2 → 文字随之上浮。
                .offset(y: textOffsetY)
                .frame(width: keySize, height: keySize, alignment: .center)
        }
        .frame(width: keySize, height: keySize)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(theme.strokeColor, lineWidth: 1)
        }
        // 立体效果开启时不画外投影：投影会从底边往下投 3px、正好盖住底部月牙，
        // 在浅色背景下让月牙"消失"。关闭立体效果时保留投影，让纯色键帽更有层次。
        .shadow(
            color: configuration.keycapPressEffect
                ? .clear
                : theme.shadowColor.opacity(isEffectPressed ? 0.6 : 1),
            radius: isEffectPressed ? 5 : 8,
            y: isEffectPressed ? 1 : 3
        )
        .animation(.easeOut(duration: 0.07), value: isEffectPressed)
        .overlay(alignment: .topTrailing) {
            repeatBadge(for: key)
        }
    }

    @ViewBuilder
    private func repeatBadge(for key: DisplayedKey) -> some View {
        if key.pressCount >= 2 {
            Text("×\(key.pressCount)")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.accentColor, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(.white.opacity(0.8), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.15), radius: 1.5, y: 0.5)
                .offset(x: 5, y: -5)
                .zIndex(1)
        }
    }
}
#endif
