#if os(macOS)
import AppKit
import Foundation

enum KeyOverlayLayout {
    static let defaultStageWidth: CGFloat = 620
    static let minimumStageWidth: CGFloat = 280
    static let maximumStageWidth: CGFloat = 1200
    static let defaultStageHeight: CGFloat = 116
    static let minimumStageHeight: CGFloat = 80
    static let maximumStageHeight: CGFloat = 240
    /// 低于该宽度时，Stage 底栏的修饰键改用更紧的间距和略小的字号，
    /// 避免和右侧两个 24pt 的鼠标/触摸固定槽位重叠。
    static let stageCompactWidthThreshold: CGFloat = 320
    static let stageHorizontalPadding: CGFloat = 24

    static func stageUsableWidth(_ width: CGFloat) -> CGFloat {
        width - stageHorizontalPadding * 2
    }

    /// 解析浮层应显示在哪块屏幕上。
    /// - `followMouse`：鼠标所在屏幕；找不到（鼠标不在任何屏上）时回退主显示器。
    /// - `screen(name:)`：按名字匹配；该屏已断开时回退主显示器。
    @MainActor
    static func resolveScreen(
        target: OverlayScreenTarget,
        mouseLocation: NSPoint = NSEvent.mouseLocation
    ) -> NSScreen? {
        let screens = NSScreen.screens
        let mainScreen = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first

        switch target {
        case .followMouse:
            // 鼠标仍停留在上次命中的屏幕时，直接复用（避免遍历 + frame 比较）。
            if let cached = cachedScreen, screens.contains(where: { $0 === cached }),
               cached.frame.contains(mouseLocation) {
                return cached
            }
            if let hit = screens.first(where: { $0.frame.contains(mouseLocation) }) {
                cachedScreen = hit
                return hit
            }
            return mainScreen
        case .screen(let id):
            // displayID 需要读 NSScreen.deviceDescription（字典构造），
            // 先用上次命中的屏幕做对象同一性命中，避免每次 update 都查一遍。
            if let cached = cachedScreen, screens.contains(where: { $0 === cached }), cached.displayID == id {
                return cached
            }
            if let matched = screens.first(where: { $0.displayID == id }) {
                cachedScreen = matched
                return matched
            }
            return mainScreen
        }
    }

    /// 上次解析命中的屏幕（快速命中用）。屏幕配置变化时需置空。
    @MainActor private static var cachedScreen: NSScreen?

    /// 屏幕参数变化时调用，清除缓存。
    @MainActor static func invalidateScreenCache() {
        cachedScreen = nil
    }


    static func maximumOverlayWidth(configuration: KeyOverlayConfiguration) -> CGFloat {
        let screen = resolveScreen(target: configuration.screenTarget)
        guard let screen else { return 800 }
        return max(120, screen.visibleFrame.width - configuration.edgeMargin * 2)
    }

    static func groupedItemWidth(for key: DisplayedKey, configuration: KeyOverlayConfiguration) -> CGFloat {
        keyItemWidth(
            for: key,
            characterMode: configuration.characterMode,
            fontSize: configuration.groupedFontSize,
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
            return NSSize(width: configuration.stageWidth, height: configuration.stageHeight)
        }

        if configuration.displayStyle == .grouped {
            // grouped 模式已不再使用 keys，改为基于 KeyGroup 的多气泡布局，由 size(forGroups:) 处理
            return .zero
        }

        let keySize = keycapSize(configuration: configuration)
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

    /// 单个键帽的边长（与 KeycapsOverlayView 中一致）。
    static func keycapSize(configuration: KeyOverlayConfiguration) -> CGFloat {
        configuration.keycapsFontSize + configuration.keycapsPadding * 2 + 12
    }

    /// keycaps 面板的**固定**尺寸。
    /// 键数变化只影响内容，不再触发窗口 `setContentSize`——否则每次按键都会在 update 里
    /// 触发一次 `_oldPlaceWindow` → 同步 `layoutViewTree` → `NSHostingView.layout`，
    /// 等于把整棵树布局两遍。内容按 `position` 的水平对齐方式贴边/居中。
    static func keycapsPanelSize(configuration: KeyOverlayConfiguration) -> NSSize {
        let screen = resolveScreen(target: configuration.screenTarget)
        let visibleWidth = screen?.visibleFrame.width ?? 1440
        let width = max(120, visibleWidth - configuration.edgeMargin * 2)
        return NSSize(width: width, height: keycapSize(configuration: configuration) + 20)
    }

    /// 分组模式同时可见的气泡槽位数上限。面板高度按此固定，
    /// 使气泡增减时面板尺寸不变，旧气泡消失后剩余气泡位置保持稳定。
    static let groupedMaxVisibleBubbles = 4

    static func size(forGroups groups: [KeyGroup], configuration: KeyOverlayConfiguration) -> NSSize {
        // 面板尺寸固定，不依赖实际气泡数量：只有触摸气泡、没有按键气泡时也要有尺寸。
        let bubbleSpacing: CGFloat = 8
        // 面板宽度固定为"屏幕可用宽度 × 最大宽度占比"，避免气泡增减导致左右跳动。
        let panelWidth = min(
            maximumOverlayWidth(configuration: configuration),
            groupedMaxWidth(
                ratioPercent: configuration.groupWidthRatioPercent,
                fontSize: configuration.groupedFontSize,
                characterMode: configuration.characterMode,
                fallbackFontFamily: configuration.fallbackFontFamily,
                screenTarget: configuration.screenTarget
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
            fontSize: configuration.groupedFontSize,
            fallbackFontFamily: configuration.fallbackFontFamily
        )
    }

    static func bubbleHeight(for group: KeyGroup, configuration: KeyOverlayConfiguration) -> CGFloat {
        // 与 GroupedBubble 视图一致：字体行高 + 上下各 keyPadding + 6
        let font = KeyOverlayFont.nsFont(
            size: configuration.groupedFontSize,
            weight: .semibold,
            fallbackFamily: configuration.fallbackFontFamily
        )
        let textHeight = font.ascender - font.descender + font.leading
        return textHeight + (configuration.groupedPadding + 6) * 2
    }

    /// 单个气泡允许的最大内容宽度（屏幕可用宽度 × 百分比）。
    /// 分组气泡内相邻按键的水平间距：普通字符之间给一个基于字号的字距，
    /// 修饰键/特殊键额外再加间距，避免字符挤在一起。
    static func groupedSpacing(
        between first: DisplayedKey,
        and second: DisplayedKey,
        fontSize: CGFloat
    ) -> CGFloat {
        // 普通字符之间不再额外加字距（与 stage 一致）；仅修饰键/特殊键保留 6pt 间隔，
        // 避免 ⌘A 这类组合粘在一起。
        return spacing(between: first, and: second, additionalSpacing: 0)
    }

    static func groupedMaxWidth(
        ratioPercent: Double,
        fontSize: CGFloat,
        characterMode: KeyCharacterMode,
        fallbackFontFamily: String,
        screenTarget: OverlayScreenTarget = .followMouse
    ) -> CGFloat {
        let screen = resolveScreen(target: screenTarget)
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

    /// 单个字符的宽度缓存：文字测量（NSString.size）是高频按键时的主要开销之一，
    /// 相同字符/字号/字体/徽章数直接复用结果。
    private struct KeyWidthCacheKey: Hashable {
        let label: String
        let fontSize: CGFloat
        let fallbackFamily: String
        let pressCount: Int
    }

    private static var keyWidthCache: [KeyWidthCacheKey: CGFloat] = [:]
    private static let keyWidthCacheLimit = 256

    static func keyItemWidth(
        for key: DisplayedKey,
        characterMode: KeyCharacterMode,
        fontSize: CGFloat,
        fallbackFontFamily: String
    ) -> CGFloat {
        let label = KeyLabel.name(for: key, mode: characterMode)
        let cacheKey = KeyWidthCacheKey(
            label: label,
            fontSize: fontSize,
            fallbackFamily: fallbackFontFamily,
            // 不能截断：×99 和 ×100 的徽章宽度不同（三位数更宽），
            // 截断后两者会命中同一条缓存，实际宽度被低估。
            pressCount: key.pressCount
        )
        if let cached = keyWidthCache[cacheKey] {
            return cached
        }
        let width = measureKeyItemWidth(label: label, pressCount: key.pressCount,
                                        fontSize: fontSize, fallbackFontFamily: fallbackFontFamily)
        if keyWidthCache.count >= keyWidthCacheLimit { keyWidthCache.removeAll(keepingCapacity: false) }
        keyWidthCache[cacheKey] = width
        return width
    }

    private static func measureKeyItemWidth(
        label: String,
        pressCount: Int,
        fontSize: CGFloat,
        fallbackFontFamily: String
    ) -> CGFloat {
        let font = KeyOverlayFont.nsFont(size: fontSize, weight: .semibold, fallbackFamily: fallbackFontFamily)
        let labelWidth = (label as NSString).size(withAttributes: [.font: font]).width
        guard pressCount >= 2 else { return labelWidth }

        let badgeFont = KeyOverlayFont.badgeNSFont(size: max(9, fontSize * 0.58), weight: .bold)
        let badgeWidth = ("×\(pressCount)" as NSString)
            .size(withAttributes: [.font: badgeFont])
            .width
        return labelWidth + badgeWidth + 3
    }

    /// 配置变化（字号、字符模式、字体）时清空宽度缓存。
    static func invalidateKeyWidthCache() {
        keyWidthCache.removeAll(keepingCapacity: false)
    }

    static func verticalBubblePadding(configuration: KeyOverlayConfiguration) -> CGFloat {
        configuration.groupedPadding + 3
    }
}
extension NSScreen {
    /// 屏幕的唯一显示标识（`CGDirectDisplayID`）。
    var displayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

#endif
