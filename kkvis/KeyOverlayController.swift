#if os(macOS)
import AppKit
import Observation
import SwiftUI

enum OverlayPosition: String, CaseIterable, Identifiable {
    case topLeft
    case topCenter
    case topRight
    case centerLeft
    case center
    case centerRight
    case bottomLeft
    case bottomCenter
    case bottomRight

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .topLeft: "左上"
        case .topCenter: "上方居中"
        case .topRight: "右上"
        case .centerLeft: "左侧居中"
        case .center: "屏幕中央"
        case .centerRight: "右侧居中"
        case .bottomLeft: "左下"
        case .bottomCenter: "下方居中"
        case .bottomRight: "右下"
        }
    }

    var symbol: String {
        switch self {
        case .topLeft: "arrow.up.left"
        case .topCenter: "arrow.up"
        case .topRight: "arrow.up.right"
        case .centerLeft: "arrow.left"
        case .center: "circle.fill"
        case .centerRight: "arrow.right"
        case .bottomLeft: "arrow.down.left"
        case .bottomCenter: "arrow.down"
        case .bottomRight: "arrow.down.right"
        }
    }
}

enum KeyCharacterMode: String, CaseIterable, Identifiable {
    case uppercase
    case lowercase
    case modified

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .uppercase: "全大写"
        case .lowercase: "全小写"
        case .modified: "跟随 Modifier"
        }
    }
}

enum KeyDisplayStyle: String, CaseIterable, Identifiable {
    case keycaps
    case grouped
    case stage

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .keycaps: "独立键帽"
        case .grouped: "按键分组"
        case .stage: "Stage"
        }
    }
}

struct KeyOverlayConfiguration: Equatable {
    var position: OverlayPosition
    var fontSize: CGFloat
    var keyPadding: CGFloat
    var keycapSpacing: CGFloat
    var edgeMargin: CGFloat
    var releaseDuration: Double
    var groupDuration: Double
    var stageDuration: Double
    var stageMaxCharacters: Int
    var stageWidth: CGFloat
    var stageIdleHideDuration: Double
    var characterMode: KeyCharacterMode
    var displayStyle: KeyDisplayStyle
    var fallbackFontFamily: String
}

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

    static func groupedRows(
        for keys: [DisplayedKey],
        configuration: KeyOverlayConfiguration,
        maximumWidth: CGFloat
    ) -> [[DisplayedKey]] {
        guard !keys.isEmpty else { return [] }

        let horizontalPadding = configuration.keyPadding + 10
        let contentWidth = max(40, maximumWidth - horizontalPadding * 2)
        var rows: [[DisplayedKey]] = [[]]
        var rowWidth: CGFloat = 0

        for key in keys {
            let itemWidth = groupedItemWidth(for: key, configuration: configuration)
            let gap = rows[rows.count - 1].last.map {
                spacing(between: $0, and: key)
            } ?? 0
            if !rows[rows.count - 1].isEmpty, rowWidth + gap + itemWidth > contentWidth {
                rows.append([key])
                rowWidth = itemWidth
            } else {
                rows[rows.count - 1].append(key)
                rowWidth += gap + itemWidth
            }
        }
        return rows
    }

    static func groupedItemWidth(for key: DisplayedKey, configuration: KeyOverlayConfiguration) -> CGFloat {
        let font = KeyOverlayFont.nsFont(
            size: configuration.fontSize,
            weight: .semibold,
            fallbackFamily: configuration.fallbackFontFamily
        )
        let labelWidth = (KeyLabel.name(for: key, mode: configuration.characterMode) as NSString)
            .size(withAttributes: [.font: font])
            .width
        guard key.pressCount >= 2 else { return labelWidth }

        let badgeFont = NSFont.systemFont(
            ofSize: max(9, configuration.fontSize * 0.58),
            weight: .bold
        )
        let badgeWidth = ("×\(key.pressCount)" as NSString)
            .size(withAttributes: [.font: badgeFont])
            .width
        return labelWidth + badgeWidth + 3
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
}

@MainActor
@Observable
private final class KeyOverlayPresentation {
    var keys: [DisplayedKey] = []
    var pressedKeyCodes: [UInt16] = []
    var stageHasFilled = false
    var configuration = KeyOverlayConfiguration(
        position: .bottomCenter,
        fontSize: 20,
        keyPadding: 8,
        keycapSpacing: 6,
        edgeMargin: 36,
        releaseDuration: 0.5,
        groupDuration: 1.5,
        stageDuration: 2,
        stageMaxCharacters: 12,
        stageWidth: KeyOverlayLayout.defaultStageWidth,
        stageIdleHideDuration: 60,
        characterMode: .uppercase,
        displayStyle: .keycaps,
        fallbackFontFamily: "PingFang SC"
    )

    var visibleKeys: [DisplayedKey] {
        guard configuration.characterMode == .modified else { return keys }
        let hasOtherModifier = pressedKeyCodes.contains {
            [54, 55, 58, 59, 61, 62, 63].contains($0)
        }
        return hasOtherModifier ? keys : keys.filter { ![56, 60].contains($0.keyCode) }
    }
}

extension KeyOverlayLayout {
    static func size(for keys: [DisplayedKey], configuration: KeyOverlayConfiguration) -> NSSize {
        if configuration.displayStyle == .stage {
            return NSSize(width: configuration.stageWidth, height: stageHeight)
        }

        if configuration.displayStyle == .grouped {
            let horizontalPadding = configuration.keyPadding + 10
            let verticalPadding = configuration.keyPadding + 6
            let maximumWidth = maximumOverlayWidth(configuration: configuration)
            let rows = groupedRows(
                for: keys,
                configuration: configuration,
                maximumWidth: maximumWidth
            )
            let textWidth = rows.map { row in
                row.enumerated().reduce(CGFloat.zero) { total, item in
                    total + groupedItemWidth(for: item.element, configuration: configuration)
                        + (item.offset > 0 ? spacing(between: row[item.offset - 1], and: item.element) : 0)
                }
            }.max() ?? 0
            let rowSpacing = CGFloat(max(0, rows.count - 1)) * 4
            let height = CGFloat(rows.count) * configuration.fontSize
                + rowSpacing
                + verticalPadding * 2
            return NSSize(
                width: min(maximumWidth, max(80, textWidth + horizontalPadding * 2)),
                height: height
            )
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
}

@MainActor
@Observable
final class KeyOverlayController {
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var presentation = KeyOverlayPresentation()
    @ObservationIgnored private var pendingUpdateTask: Task<Void, Never>?

    func scheduleUpdate(
        keys: [DisplayedKey],
        pressedKeyCodes: [UInt16],
        stageHasFilled: Bool,
        stageIsHidden: Bool,
        configuration: KeyOverlayConfiguration
    ) {
        pendingUpdateTask?.cancel()
        pendingUpdateTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 16_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.update(
                keys: keys,
                pressedKeyCodes: pressedKeyCodes,
                stageHasFilled: stageHasFilled,
                stageIsHidden: stageIsHidden,
                configuration: configuration
            )
            self.pendingUpdateTask = nil
        }
    }

    func update(
        keys: [DisplayedKey],
        pressedKeyCodes: [UInt16],
        stageHasFilled: Bool,
        stageIsHidden: Bool,
        configuration: KeyOverlayConfiguration
    ) {
        presentation.configuration = configuration
        presentation.keys = keys
        presentation.pressedKeyCodes = pressedKeyCodes
        presentation.stageHasFilled = stageHasFilled
        let visibleKeys = presentation.visibleKeys

        if configuration.displayStyle == .stage, stageIsHidden {
            panel?.orderOut(nil)
            return
        }

        guard !visibleKeys.isEmpty || configuration.displayStyle == .stage else {
            panel?.orderOut(nil)
            return
        }

        let panel = makePanelIfNeeded()
        let panelSize = KeyOverlayLayout.size(for: visibleKeys, configuration: configuration)
        if panel.frame.size != panelSize {
            panel.setContentSize(panelSize)
        }

        if let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first {
            position(panel, on: screen, configuration: configuration)
        }

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func position(_ panel: NSPanel, on screen: NSScreen, configuration: KeyOverlayConfiguration) {
        let screenFrame = screen.frame
        let visibleFrame = screen.visibleFrame
        let horizontalMargin = min(configuration.edgeMargin, max(0, (screenFrame.width - panel.frame.width) / 2))
        let verticalMargin = min(configuration.edgeMargin, max(0, (visibleFrame.height - panel.frame.height) / 2))

        let x: CGFloat
        switch configuration.position {
        case .topLeft, .centerLeft, .bottomLeft:
            x = screenFrame.minX + horizontalMargin
        case .topCenter, .center, .bottomCenter:
            x = screenFrame.midX - panel.frame.width / 2
        case .topRight, .centerRight, .bottomRight:
            x = screenFrame.maxX - panel.frame.width - horizontalMargin
        }

        let y: CGFloat
        switch configuration.position {
        case .topLeft, .topCenter, .topRight:
            y = visibleFrame.maxY - panel.frame.height - verticalMargin
        case .centerLeft, .center, .centerRight:
            y = visibleFrame.midY - panel.frame.height / 2
        case .bottomLeft, .bottomCenter, .bottomRight:
            y = visibleFrame.minY + verticalMargin
        }

        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let panel {
            return panel
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: KeyOverlayView(presentation: presentation))
        self.panel = panel
        return panel
    }
}

private struct KeyOverlayView: View {
    @Bindable var presentation: KeyOverlayPresentation

    var body: some View {
        let configuration = presentation.configuration
        let visibleKeys = presentation.visibleKeys
        let panelSize = KeyOverlayLayout.size(for: visibleKeys, configuration: configuration)
        Group {
            if configuration.displayStyle == .stage {
                StageOverlayView(
                    keys: visibleKeys,
                    pressedKeyCodes: presentation.pressedKeyCodes,
                    stageHasFilled: presentation.stageHasFilled,
                    configuration: configuration
                )
            } else if configuration.displayStyle == .grouped {
                GroupedOverlayView(
                    keys: visibleKeys,
                    configuration: configuration,
                    maximumWidth: KeyOverlayLayout.maximumOverlayWidth(configuration: configuration)
                )
            } else {
                KeycapsOverlayView(keys: visibleKeys, configuration: configuration)
            }
        }
        .frame(width: panelSize.width, height: panelSize.height)
        .background(.clear)
    }
}

enum KeyOverlayFont {
    private struct CacheKey: Hashable {
        let size: CGFloat
        let weight: CGFloat
        let fallbackFamily: String
    }

    private static var cachedFonts: [CacheKey: Font] = [:]
    private static var cachedNSFonts: [CacheKey: NSFont] = [:]

    static let fallbackFamilies: [String] = {
        let familyHints = ["pingfang", "songti", "heiti", "kaiti", "hiragino", "noto", "source han", "wenquanyi", "lxgw"]
        let availableFamilies = NSFontManager.shared.availableFontFamilies
        let matchingFamilies = availableFamilies.filter { family in
            familyHints.contains { family.localizedCaseInsensitiveContains($0) }
        }
        return (matchingFamilies + ["PingFang SC"]).reduce(into: [String]()) { result, family in
            if !result.contains(family) {
                result.append(family)
            }
        }
        .sorted {
            if $0 == "PingFang SC" { return true }
            if $1 == "PingFang SC" { return false }
            return $0.localizedStandardCompare($1) == .orderedAscending
        }
    }()

    static func font(size: CGFloat, weight: NSFont.Weight, fallbackFamily: String) -> Font {
        let key = CacheKey(size: size, weight: weight.rawValue, fallbackFamily: fallbackFamily)
        if let cachedFont = cachedFonts[key] {
            return cachedFont
        }

        let font = Font(nsFont(size: size, weight: weight, fallbackFamily: fallbackFamily))
        cachedFonts[key] = font
        return font
    }

    static func nsFont(size: CGFloat, weight: NSFont.Weight, fallbackFamily: String) -> NSFont {
        let key = CacheKey(size: size, weight: weight.rawValue, fallbackFamily: fallbackFamily)
        if let cachedFont = cachedNSFonts[key] {
            return cachedFont
        }

        let systemFont = NSFont.systemFont(ofSize: size, weight: weight)
        let familyDescriptor = NSFontDescriptor(fontAttributes: [.family: fallbackFamily])
        let primaryFont = NSFontManager.shared.font(
            withFamily: fallbackFamily,
            traits: .boldFontMask,
            weight: 9,
            size: size
        ) ?? NSFont(descriptor: familyDescriptor, size: size) ?? systemFont
        let descriptor = primaryFont.fontDescriptor.addingAttributes([.cascadeList: [systemFont.fontDescriptor]])
        let font = NSFont(descriptor: descriptor, size: size) ?? primaryFont
        cachedNSFonts[key] = font
        return font
    }
}

enum KeyLabel {
    private static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    private static let specialKeyCodes: Set<UInt16> = [
        36, 48, 51, 53, 64, 71, 76, 96, 97, 98, 99, 100, 101, 103, 105, 106,
        107, 109, 111, 113, 114, 115, 116, 117, 118, 119, 120, 121, 122, 123,
        124, 125, 126
    ]

    private static let labels: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y",
        17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=",
        25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U",
        33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥",
        49: "␣", 50: "`", 51: "⌫", 53: "⎋", 54: "⌘", 55: "⌘", 56: "⇧", 57: "⇪",
        58: "⌥", 59: "⌃", 60: "⇧", 61: "⌥", 62: "⌃", 63: "Fn", 64: "F17",
        65: ".", 67: "*", 69: "+", 71: "Clear", 75: "/", 76: "Enter", 78: "-",
        81: "=", 82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6",
        89: "7", 91: "8", 92: "9", 96: "F5", 97: "F6", 98: "F7", 99: "F3",
        100: "F8", 101: "F9", 103: "F11", 105: "F13", 106: "F16", 107: "F14",
        109: "F10", 111: "F12", 113: "F15", 114: "Help", 115: "Home",
        116: "PgUp", 117: "⌦", 118: "F4", 119: "End", 120: "F2", 121: "PgDn",
        122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    private static let shiftedSymbols: [UInt16: String] = [
        18: "!", 19: "@", 20: "#", 21: "$", 22: "^", 23: "%",
        25: "(", 26: "&", 27: "_", 28: "*", 29: ")", 24: "+",
        30: "}", 33: "{", 39: "\"", 41: ":", 42: "|", 43: "<",
        44: "?", 47: ">", 50: "~"
    ]

    static func name(for key: DisplayedKey, mode: KeyCharacterMode) -> String {
        guard let label = labels[key.keyCode] else {
            return "Key \(key.keyCode)"
        }

        if let scalar = label.unicodeScalars.first,
           label.unicodeScalars.count == 1,
           (65...90).contains(scalar.value) {
            switch mode {
            case .uppercase:
                return label
            case .lowercase:
                return label.lowercased()
            case .modified:
                return key.isModified ? label : label.lowercased()
            }
        }

        if mode == .modified, key.isModified {
            return shiftedSymbols[key.keyCode] ?? label
        }
        return label
    }

    static func isModifier(_ keyCode: UInt16) -> Bool {
        modifierKeyCodes.contains(keyCode)
    }

    static func needsExtraSpacing(_ keyCode: UInt16) -> Bool {
        isModifier(keyCode) || specialKeyCodes.contains(keyCode)
    }

    static func stageWidth(
        for key: DisplayedKey,
        characterMode: KeyCharacterMode,
        fontSize: CGFloat,
        fallbackFontFamily: String
    ) -> CGFloat {
        let label = name(for: key, mode: characterMode) as NSString
        let font = KeyOverlayFont.nsFont(
            size: fontSize,
            weight: .semibold,
            fallbackFamily: fallbackFontFamily
        )
        let labelWidth = label.size(withAttributes: [.font: font]).width
        guard key.pressCount >= 2 else { return labelWidth }

        let badge = "×\(key.pressCount)" as NSString
        let badgeFont = NSFont.systemFont(
            ofSize: max(10, fontSize * 0.55),
            weight: .semibold
        )
        return labelWidth + badge.size(withAttributes: [.font: badgeFont]).width
    }
}
#endif
