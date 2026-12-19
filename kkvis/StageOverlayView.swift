#if os(macOS)
import SwiftUI

struct StageOverlayView: View {
    let keys: [DisplayedKey]
    let pressedKeyCodes: [UInt16]
    let stageHasFilled: Bool
    let trackpadTouchCount: Int
    let mouseClickState: MouseClickState?
    let configuration: KeyOverlayConfiguration

    var body: some View {
        // 最窄宽度（280）下，底栏居中的四个修饰键用默认 24pt 间距会撞上右侧两个
        // 24pt 固定槽位（⌥ 会被鼠标/触摸图标压住）。窄 Stage 收紧间距并略缩字号。
        let compactModifierRow = configuration.stageWidth < KeyOverlayLayout.stageCompactWidthThreshold
        let modifierSpacing: CGFloat = compactModifierRow ? 12 : 24
        let modifierFontSize: CGFloat = compactModifierRow ? 18 : 20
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
                                    size: configuration.stageFontSize,
                                    weight: .semibold,
                                    fallbackFamily: configuration.fallbackFontFamily
                                )
                            )
                            .foregroundStyle(.white)
                        if key.pressCount >= 2 {
                            Text("×\(key.pressCount)")
                                .font(.system(size: max(10, configuration.stageFontSize * 0.55), weight: .semibold))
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
            // 不对 keys 做动画：每次追加/裁剪都会启动 0.1s 的整行重排版，
            // 是 stage 模式最大的 CPU 来源（实测约 65%）。字符改为瞬时出现/消失。

            Rectangle()
                .fill(.clear)
                .frame(height: 1)
                .accessibilityHidden(true)

            ZStack {
                HStack(spacing: modifierSpacing) {
                    ForEach(StageModifier.allCases) { modifier in
                        let isPressed = pressedKeyCodes.contains {
                            modifier.keyCodes.contains($0)
                        }
                        Text(modifier.symbol)
                            .font(.system(size: modifierFontSize, weight: .medium))
                            // 不画外投影：与 keycaps 统一，避免每个符号一份离屏模糊。
                            .foregroundStyle(isPressed ? Color.white : Color.white.opacity(0.38))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)

                // 鼠标/触摸图标固定在右侧，不挤动居中的修饰键。
                // 两个槽位始终占宽：鼠标在左、触摸在右，出现/消失时图标与修饰键都不会跳。
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    if let mouseClickState {
                        MouseClickIcon(
                            state: mouseClickState,
                            size: 24,
                            tint: .fixed(.white)
                        )
                    } else {
                        Color.clear.frame(width: 24, height: 24)
                    }
                    if trackpadTouchCount > 0 {
                        TrackpadFingerIcon(
                            count: trackpadTouchCount,
                            size: 24,
                            tint: .fixed(.white)
                        )
                    } else {
                        Color.clear.frame(width: 24, height: 24)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(width: configuration.stageWidth, height: configuration.stageHeight)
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
