#if os(macOS)
import AppKit
import Foundation

enum KeyOverlayLayout {
    static let defaultStageWidth: CGFloat = 620
    static let minimumStageWidth: CGFloat = 360
    static let maximumStageWidth: CGFloat = 1200
    static let stageHeight: CGFloat = 116
    static let stageHorizontalPadding: CGFloat = 24

    static func stageUsableWidth(_ width: CGFloat) -> CGFloat {
        width - stageHorizontalPadding * 2
    }

    static func maximumOverlayWidth(configuration: KeyOverlayConfiguration) -> CGFloat {
        let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first
        guard let screen else { return 800 }
        return max(120, screen.visibleFrame.width - configuration.edgeMargin * 2)
    }

    static func groupedItemWidth(for key: DisplayedKey, configuration: KeyOverlayConfiguration) -> CGFloat {
        keyItemWidth(
            for: key,
            characterMode: configuration.characterMode,
            fontSize: configuration.fontSize,
            fallbackFontFamily: configuration.fallbackFontFamily
        )
    }

    static func measuredStageContentWidth(
        for keys: [DisplayedKey],
        characterMode: KeyCharacterMode,
        fontSize: CGFloat,
        fallbackFontFamily: String
    ) -> CGFloat {
        keys.reduce(CGFloat.zero) { total, key in
            total + KeyLabel.stageWidth(
                for: key,
                characterMode: characterMode,
                fontSize: fontSize,
                fallbackFontFamily: fallbackFontFamily
            )
        }
    }

    static func spacing(
        between first: DisplayedKey,
        and second: DisplayedKey,
        additionalSpacing: CGFloat = 0,
        specialKeySpacing: CGFloat = 6
    ) -> CGFloat {
        if KeyLabel.needsExtraSpacing(first.keyCode) || KeyLabel.needsExtraSpacing(second.keyCode) {
            return additionalSpacing + specialKeySpacing
        }
        return additionalSpacing
    }

    static func size(for keys: [DisplayedKey], configuration: KeyOverlayConfiguration) -> NSSize {
        if configuration.displayStyle == .stage {
            return NSSize(width: configuration.stageWidth, height: stageHeight)
        }

        if configuration.displayStyle == .grouped {
            // grouped 模式已不再使用 keys，改为基于 KeyGroup 的多气泡布局，由 size(forGroups:) 处理
            return .zero
        }

        let keySize = configuration.fontSize + configuration.keyPadding * 2 + 12
        let spacing = keys.indices.dropFirst().reduce(CGFloat.zero) { total, index in
            total + Self.spacing(
                between: keys[index - 1],
                and: keys[index],
                additionalSpacing: configuration.keycapSpacing,
                specialKeySpacing: 0
            )
        }
        return NSSize(
            width: CGFloat(keys.count) * keySize + spacing + 20,
            height: keySize + 20
        )
    }

    /// 分组模式同时可见的气泡槽位数上限。面板高度按此固定，
    /// 使气泡增减时面板尺寸不变，旧气泡消失后剩余气泡位置保持稳定。
    static let groupedMaxVisibleBubbles = 4

    static func size(forGroups groups: [KeyGroup], configuration: KeyOverlayConfiguration) -> NSSize {
        guard !groups.isEmpty else { return .zero }

        let bubbleSpacing: CGFloat = 8
        // 面板宽度固定为"屏幕可用宽度 × 最大宽度占比"，避免气泡增减导致左右跳动。
        let panelWidth = min(
            maximumOverlayWidth(configuration: configuration),
            groupedMaxWidth(
                ratioPercent: configuration.groupWidthRatioPercent,
                fontSize: configuration.fontSize,
                characterMode: configuration.characterMode,
                fallbackFontFamily: configuration.fallbackFontFamily
            )
        )

        // 面板高度按固定槽位数计算（不随实际气泡数量变化）。
        let singleBubbleHeight = bubbleHeight(for: KeyGroup(), configuration: configuration)
        let slotCount = CGFloat(groupedMaxVisibleBubbles)
        let fixedHeight = slotCount * singleBubbleHeight + (slotCount - 1) * bubbleSpacing

        return NSSize(
            width: max(80, panelWidth),
            height: max(1, fixedHeight)
        )
    }

    static func groupWidth(for group: KeyGroup, configuration: KeyOverlayConfiguration) -> CGFloat {
        groupWidth(
            forKeys: group.keys,
            characterMode: configuration.characterMode,
            fontSize: configuration.fontSize,
            fallbackFontFamily: configuration.fallbackFontFamily
        )
    }

    static func bubbleHeight(for group: KeyGroup, configuration: KeyOverlayConfiguration) -> CGFloat {
        // 与 GroupedBubble 视图一致：字体行高 + 上下各 keyPadding + 6
        let font = KeyOverlayFont.nsFont(
            size: configuration.fontSize,
            weight: .semibold,
            fallbackFamily: configuration.fallbackFontFamily
        )
        let textHeight = font.ascender - font.descender + font.leading
        return textHeight + (configuration.keyPadding + 6) * 2
    }

    /// 单个气泡允许的最大内容宽度（屏幕可用宽度 × 百分比）。
    /// 分组气泡内相邻按键的水平间距：普通字符之间给一个基于字号的字距，
    /// 修饰键/特殊键额外再加间距，避免字符挤在一起。
    static func groupedSpacing(
        between first: DisplayedKey,
        and second: DisplayedKey,
        fontSize: CGFloat
    ) -> CGFloat {
        let base = fontSize * 0.08
        return spacing(between: first, and: second, additionalSpacing: base)
    }

    static func groupedMaxWidth(
        ratioPercent: Double,
        fontSize: CGFloat,
        characterMode: KeyCharacterMode,
        fallbackFontFamily: String
    ) -> CGFloat {
        let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first
        let screenWidth = screen?.visibleFrame.width ?? 1440
        let ratio = min(max(ratioPercent, 20), 100) / 100
        return screenWidth * ratio
    }

    /// 计算一组按键（尚未构成 KeyGroup 时）的水平内容宽度。
    static func groupWidth(
        forKeys keys: [DisplayedKey],
        characterMode: KeyCharacterMode,
        fontSize: CGFloat,
        fallbackFontFamily: String
    ) -> CGFloat {
        var width: CGFloat = 0
        for (index, key) in keys.enumerated() {
            if index > 0 {
                width += groupedSpacing(between: keys[index - 1], and: key, fontSize: fontSize)
            }
            width += keyItemWidth(for: key, characterMode: characterMode, fontSize: fontSize, fallbackFontFamily: fallbackFontFamily)
        }
        return width
    }

    private static func keyItemWidth(
        for key: DisplayedKey,
        characterMode: KeyCharacterMode,
        fontSize: CGFloat,
        fallbackFontFamily: String
    ) -> CGFloat {
        let font = KeyOverlayFont.nsFont(size: fontSize, weight: .semibold, fallbackFamily: fallbackFontFamily)
        let labelWidth = (KeyLabel.name(for: key, mode: characterMode) as NSString)
            .size(withAttributes: [.font: font])
            .width
        guard key.pressCount >= 2 else { return labelWidth }

        let badgeFont = NSFont.systemFont(ofSize: max(9, fontSize * 0.58), weight: .bold)
        let badgeWidth = ("×\(key.pressCount)" as NSString)
            .size(withAttributes: [.font: badgeFont])
            .width
        return labelWidth + badgeWidth + 3
    }

    static func verticalBubblePadding(configuration: KeyOverlayConfiguration) -> CGFloat {
        configuration.keyPadding + 3
    }
}
#endif
