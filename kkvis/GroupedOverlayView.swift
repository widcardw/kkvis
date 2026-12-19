#if os(macOS)
import SwiftUI

struct GroupedOverlayView: View {
    let groups: [KeyGroup]
    let touchBubble: TouchBubble?
    let mouseBubble: MouseClickBubble?
    let configuration: KeyOverlayConfiguration

    var body: some View {
        // 新气泡在下方，旧气泡被往上推（日志滚屏）；过期气泡淡出。
        // 各气泡按"显示位置"配置的水平对齐方式对齐，而不是一律左对齐。
        VStack(alignment: configuration.position.horizontalAlignment, spacing: 8) {
            ForEach(groups) { group in
                GroupedBubble(keys: group.keys, configuration: configuration)
                    // 过期时先原地淡出（仍占位，布局不变）；淡出结束由 model 移除。
                    // 不用 transition 淡出：最后一个气泡被移除时容器会收起，
                    // SwiftUI 的布局动画会让淡出的气泡朝容器中心偏一点。
                    .opacity(group.isExpiring ? 0 : 1)
                    .animation(.easeInOut(duration: KeyDisplayModel.groupFadeOutDuration), value: group.isExpiring)
            }
            // 鼠标点击气泡放在触摸气泡上方，保证已有的触摸气泡仍在最底部。
            if let mouseBubble {
                IndicatorBubbleView(configuration: configuration) {
                    MouseClickIcon(
                        state: mouseBubble.state,
                        size: max(14, configuration.fontSize * 1.2),
                        tint: .fixed(.white)
                    )
                }
                .transition(.opacity)
            }
            if let touchBubble {
                IndicatorBubbleView(configuration: configuration) {
                    TrackpadFingerIcon(
                        count: touchBubble.fingerCount,
                        size: max(14, configuration.fontSize * 1.2),
                        tint: .fixed(.white)
                    )
                }
                .transition(.opacity)
            }
        }
        // 气泡在固定高度的面板内始终底部对齐：新气泡从底部插入，
        // 旧气泡向上堆叠；旧气泡到期原地淡出，剩余气泡位置不动。
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: Alignment(horizontal: configuration.position.horizontalAlignment, vertical: .bottom)
        )
        .animation(.easeInOut(duration: 0.28), value: animationIDs)
        // 不按 keys.count 做动画：每按一个键都触发一次 0.15s 的整行重排版，
        // 是 grouped 模式最大的 CPU 来源（实测约 80%）。宽度增长改为瞬时。
    }

    private var animationIDs: [UUID] {
        groups.map(\.id)
            + (mouseBubble.map { [$0.id] } ?? [])
            + (touchBubble.map { [$0.id] } ?? [])
    }
}

/// 触摸/鼠标状态气泡：与按键气泡同背景、圆角、描边；内容只有图标。
private struct IndicatorBubbleView<Icon: View>: View {
    let configuration: KeyOverlayConfiguration
    let icon: Icon

    init(configuration: KeyOverlayConfiguration, @ViewBuilder icon: () -> Icon) {
        self.configuration = configuration
        self.icon = icon()
    }

    var body: some View {
        icon
            .fixedSize()
            .padding(.horizontal, configuration.keyPadding + 10)
            .padding(.vertical, configuration.keyPadding + 6)
            .background(
                .black.opacity(0.76),
                in: RoundedRectangle(cornerRadius: 16, style: .circular)
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .circular))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .circular)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 1)
            }
    }
}

private struct GroupedBubble: View {
    let keys: [DisplayedKey]
    let configuration: KeyOverlayConfiguration
    @State private var hasAppeared = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(keys.enumerated()), id: \.element.id) { index, key in
                // 只用 HStack 的 spacing 承担间距，且仅对需要间隔的位置生效，
                // 不再给每个键挂一层 .padding（间距为 0 时那是纯浪费的布局节点）。
                groupedKey(key)
                    .fixedSize()
                    .padding(.leading, leadingSpacing(at: index))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, configuration.keyPadding + 10)
        .padding(.vertical, configuration.keyPadding + 6)
        .background(
            .black.opacity(0.76),
            in: RoundedRectangle(cornerRadius: 16, style: .circular)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .circular))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .circular)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        }
        .opacity(hasAppeared ? 1 : 0)
        .onAppear {
            withAnimation(.easeInOut(duration: KeyDisplayModel.groupFadeOutDuration)) {
                hasAppeared = true
            }
        }
    }

    private func leadingSpacing(at index: Int) -> CGFloat {
        guard index > 0 else { return 0 }
        return KeyOverlayLayout.groupedSpacing(
            between: keys[index - 1],
            and: keys[index],
            fontSize: configuration.fontSize
        )
    }

    private func groupedKey(_ key: DisplayedKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(KeyLabel.name(for: key, mode: configuration.characterMode))
                .font(
                    KeyOverlayFont.font(
                        size: configuration.fontSize,
                        weight: .semibold,
                        fallbackFamily: configuration.fallbackFontFamily
                    )
                )
            if key.pressCount >= 2 {
                Text("×\(key.pressCount)")
                    .font(.system(size: max(9, configuration.fontSize * 0.58), weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            }
        }
        .foregroundStyle(.white)
    }
}
#endif
