#if os(macOS)
import SwiftUI

struct KeycapsOverlayView: View {
    let keys: [DisplayedKey]
    let pressedKeyCodes: [UInt16]
    let trackpadTouchCount: Int
    let mouseClickState: MouseClickState?
    let configuration: KeyOverlayConfiguration

    var body: some View {
        let keySize = configuration.keycapsFontSize + configuration.keycapsPadding * 2 + 12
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
            if let mouseClickState {
                mouseKeycap(state: mouseClickState, keySize: keySize)
                    .padding(.leading, keys.isEmpty ? 0 : configuration.keycapSpacing)
            }
            if trackpadTouchCount > 0 {
                trackpadKeycap(keySize: keySize)
                    .padding(
                        .leading,
                        keys.isEmpty && mouseClickState == nil ? 0 : configuration.keycapSpacing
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
                        size: configuration.keycapsFontSize,
                        weight: .semibold,
                        fallbackFamily: configuration.fallbackFontFamily
                    )
                )
                .lineLimit(1)
                .minimumScaleFactor(0.35)
                .foregroundStyle(theme.textColor)
                .padding(configuration.keycapsPadding)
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
        // 不画外投影：阴影要走离屏模糊，而且每个键帽一份 shadow path，
        // 可见键帽多时是明确的热点。立体感由月牙/描边提供，三种模式统一无阴影。
        //
        // 按压效果不做动画：70ms 的缓动改的是主体 frame 高度（布局属性），
        // 每帧都要重跑 keycap 子树布局。多键同时按下时这是 keycaps 的主要开销之一。
        // 现在按下/松开瞬时切换 depth，立体效果保留、动画开销去掉。
        .overlay(alignment: .topTrailing) {
            repeatBadge(for: key)
        }
    }

    /// 触摸板手指：和键帽同尺寸/同主题，但只是状态指示，不参与按压与重复计数。
    private func trackpadKeycap(keySize: CGFloat) -> some View {
        indicatorKeycap(keySize: keySize) {
            TrackpadFingerIcon(
                count: trackpadTouchCount,
                size: keySize * 0.56,
                tint: .keycapTheme(configuration.keycapTheme)
            )
        }
    }

    /// 鼠标点击：形式与触摸板指示格一致，始终排在触摸格左侧。
    private func mouseKeycap(state: MouseClickState, keySize: CGFloat) -> some View {
        indicatorKeycap(keySize: keySize) {
            MouseClickIcon(
                state: state,
                size: keySize * 0.56,
                tint: .keycapTheme(configuration.keycapTheme)
            )
        }
    }

    /// 状态指示键帽（触摸/鼠标）：静止外观，不做按压动画与重复计数。
    private func indicatorKeycap<Icon: View>(
        keySize: CGFloat,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        let pressDepth = configuration.keycapPressEffect ? min(3, keySize * 0.09) : 0
        let depth = pressDepth
        let corner = keySize * 0.25
        let theme = configuration.keycapTheme

        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.sidewallFill)

            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.bodyFill)
                .frame(height: max(0, keySize - depth))

            icon()
                .offset(y: -depth / 2)
                .frame(width: keySize, height: keySize, alignment: .center)
        }
        .frame(width: keySize, height: keySize)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(theme.strokeColor, lineWidth: 1)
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
