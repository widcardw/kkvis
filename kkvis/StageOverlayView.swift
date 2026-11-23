#if os(macOS)
import SwiftUI

struct StageOverlayView: View {
    let keys: [DisplayedKey]
    let pressedKeyCodes: [UInt16]
    let stageHasFilled: Bool
    let configuration: KeyOverlayConfiguration

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !stageHasFilled {
                    Spacer(minLength: 0)
                }
                ForEach(keys) { key in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(KeyLabel.name(for: key, mode: configuration.characterMode))
                            .font(
                                KeyOverlayFont.font(
                                    size: configuration.fontSize,
                                    weight: .semibold,
                                    fallbackFamily: configuration.fallbackFontFamily
                                )
                            )
                            .foregroundStyle(.white)
                        if key.pressCount >= 2 {
                            Text("×\(key.pressCount)")
                                .font(.system(size: max(10, configuration.fontSize * 0.55), weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .fixedSize()
                }
                if !stageHasFilled {
                    Spacer(minLength: 0)
                }
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: stageHasFilled ? .leading : .center
            )
            .clipped()
            .animation(.linear(duration: 0.1), value: keys)

            Rectangle()
                .fill(.clear)
                .frame(height: 1)
                .accessibilityHidden(true)

            HStack(spacing: 24) {
                ForEach(StageModifier.allCases) { modifier in
                    let isPressed = pressedKeyCodes.contains {
                        modifier.keyCodes.contains($0)
                    }
                    Text(modifier.symbol)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isPressed ? Color.white : Color.white.opacity(0.38))
                        .shadow(
                            color: isPressed ? Color.white.opacity(0.8) : .clear,
                            radius: 5
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(width: KeyOverlayLayout.stageSize.width, height: KeyOverlayLayout.stageSize.height)
        .background(
            .black.opacity(0.78),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        }
    }
}

private enum StageModifier: String, CaseIterable, Identifiable {
    case control
    case command
    case shift
    case option

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .command: "⌘"
        case .shift: "⇧"
        case .option: "⌥"
        }
    }

    var keyCodes: Set<UInt16> {
        switch self {
        case .control: [59, 62]
        case .command: [54, 55]
        case .shift: [56, 60]
        case .option: [58, 61]
        }
    }
}
#endif
