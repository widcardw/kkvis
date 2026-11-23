#if os(macOS)
import SwiftUI

struct KeycapsOverlayView: View {
    let keys: [DisplayedKey]
    let configuration: KeyOverlayConfiguration

    var body: some View {
        let keySize = configuration.fontSize + configuration.keyPadding * 2 + 12
        HStack(spacing: 0) {
            ForEach(Array(keys.enumerated()), id: \.element.id) { index, key in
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
                    .foregroundStyle(.white)
                    .padding(configuration.keyPadding)
                    .frame(width: keySize, height: keySize)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: keySize * 0.25))
                    .overlay {
                        RoundedRectangle(cornerRadius: keySize * 0.25)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                    .overlay(alignment: .topTrailing) {
                        repeatBadge(for: key)
                    }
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
                .offset(x: 5, y: -5)
                .zIndex(1)
        }
    }
}
#endif
