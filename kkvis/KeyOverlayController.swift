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
        case .modified: "跟随 Shift"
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
    var characterMode: KeyCharacterMode
    var displayStyle: KeyDisplayStyle
    var fallbackFontFamily: String
}

enum KeyOverlayLayout {
    static let stageSize = NSSize(width: 620, height: 116)
    static let stageUsableWidth = stageSize.width - 28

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

private extension KeyOverlayLayout {
    static func size(for keys: [DisplayedKey], configuration: KeyOverlayConfiguration) -> NSSize {
        if configuration.displayStyle == .stage {
            return stageSize
        }

        if configuration.displayStyle == .grouped {
            let horizontalPadding = configuration.keyPadding + 10
            let verticalPadding = configuration.keyPadding + 6
            let textWidth = keys.reduce(CGFloat.zero) { total, key in
                let label = KeyLabel.name(for: key, mode: configuration.characterMode)
                let badgeCount = key.pressCount >= 2 ? ("×\(key.pressCount)" as NSString).length : 0
                let textCount = (label as NSString).length + badgeCount
                return total + CGFloat(textCount) * configuration.fontSize * 0.62
                    + (badgeCount > 0 ? 3 : 0)
            }
            let spacing = keys.indices.dropFirst().reduce(CGFloat.zero) { total, index in
                total + Self.spacing(
                    between: keys[index - 1],
                    and: keys[index]
                )
            }
            return NSSize(
                width: max(80, textWidth + spacing + horizontalPadding * 2),
                height: configuration.fontSize + verticalPadding * 2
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

    func update(
        keys: [DisplayedKey],
        pressedKeyCodes: [UInt16],
        stageHasFilled: Bool,
        configuration: KeyOverlayConfiguration
    ) {
        presentation.configuration = configuration
        presentation.keys = keys
        presentation.pressedKeyCodes = pressedKeyCodes
        presentation.stageHasFilled = stageHasFilled
        let visibleKeys = presentation.visibleKeys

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
                stage(configuration: configuration)
            } else if configuration.displayStyle == .grouped {
                HStack(spacing: 0) {
                    ForEach(Array(visibleKeys.enumerated()), id: \.element.id) { index, key in
                        groupedKey(key, configuration: configuration)
                            .padding(
                                .leading,
                                index == 0
                                    ? 0
                                    : KeyOverlayLayout.spacing(
                                        between: visibleKeys[index - 1],
                                        and: key
                                    )
                            )
                    }
                }
                .padding(.horizontal, configuration.keyPadding + 10)
                .padding(.vertical, configuration.keyPadding + 6)
                .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                }
            } else {
                let keySize = configuration.fontSize + configuration.keyPadding * 2 + 12
                HStack(spacing: 0) {
                    ForEach(Array(visibleKeys.enumerated()), id: \.element.id) { index, key in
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
                                        between: visibleKeys[index - 1],
                                        and: key,
                                        additionalSpacing: configuration.keycapSpacing,
                                        specialKeySpacing: 0
                                    )
                            )
                    }
                }
            }
        }
        .frame(width: panelSize.width, height: panelSize.height)
        .background(.clear)
    }

    private func stage(configuration: KeyOverlayConfiguration) -> some View {
        let isAtCapacity = presentation.stageHasFilled

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !isAtCapacity {
                    Spacer(minLength: 0)
                }
                ForEach(presentation.visibleKeys) { key in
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
                if !isAtCapacity {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isAtCapacity ? .leading : .center)
            .clipped()
            .animation(.linear(duration: 0.1), value: presentation.visibleKeys)

            Rectangle()
                .fill(.clear)
                .frame(height: 1)
                .accessibilityHidden(true)

            HStack(spacing: 24) {
                ForEach(StageModifier.allCases) { modifier in
                    let isPressed = presentation.pressedKeyCodes.contains {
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
        .padding(14)
        .background(.black, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        }
    }

    private func groupedKey(_ key: DisplayedKey, configuration: KeyOverlayConfiguration) -> some View {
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
                return key.shiftPressed ? label : label.lowercased()
            }
        }

        if mode == .modified, key.shiftPressed {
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
