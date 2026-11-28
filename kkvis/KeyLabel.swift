#if os(macOS)
import AppKit
import SwiftUI

enum KeyOverlayFont {
    private struct CacheKey: Hashable {
        let size: CGFloat
        let weight: CGFloat
        let fallbackFamily: String
    }

    private static var cachedFonts: [CacheKey: Font] = [:]
    private static var cachedNSFonts: [CacheKey: NSFont] = [:]
    /// 缓存上限：拖动字号滑杆会产生大量 (size, weight, family) 组合，
    /// 每个 NSFont 都持有字形数据，不设上限会持续增长。超过阈值直接清空重建
    /// （字体创建本身很便宜，命中率主要来自稳定字号下的重复调用）。
    private static let maxCacheEntries = 32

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
        if cachedFonts.count >= maxCacheEntries { cachedFonts.removeAll(keepingCapacity: false) }
        cachedFonts[key] = font
        return font
    }

    /// 系统字体（用于 ×N 徽章），同样走缓存，避免每次测量都新建 NSFont。
    static func badgeNSFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = CacheKey(size: size, weight: weight.rawValue, fallbackFamily: "__system__")
        if let cached = cachedNSFonts[key] {
            return cached
        }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        if cachedNSFonts.count >= maxCacheEntries { cachedNSFonts.removeAll(keepingCapacity: false) }
        cachedNSFonts[key] = font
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
        if cachedNSFonts.count >= maxCacheEntries { cachedNSFonts.removeAll(keepingCapacity: false) }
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

        // 规则顺序：
        // 1) 含 ⌘/⌃/⌥ 等非 shift 修饰键 → 字母大写、其它字符保持原样（如 ⌘1 → 1，⌘a → A）。
        // 2) 只有 ⇧ shift（含 caps lock）→ 显示上档符号（如 ⇧1 → !，⇧a → A）。
        // 3) 无修饰 → 由 characterMode 决定大小写，符号保持原样。

        if key.hasNonShiftModifier {
            // labels 中的字母本身就是大写；非字母（数字/符号）保持原样。
            return label
        }

        if key.isModified {
            if isUppercaseLetter(label) {
                return label
            }
            return shiftedSymbols[key.keyCode] ?? label
        }

        switch mode {
        case .uppercase:
            return label
        case .lowercase, .modified:
            // 没有 shift 时字母按小写显示，其它保持原样
            return isUppercaseLetter(label) ? label.lowercased() : label
        }
    }

    private static func isUppercaseLetter(_ label: String) -> Bool {
        guard let scalar = label.unicodeScalars.first, label.unicodeScalars.count == 1 else {
            return false
        }
        return (65...90).contains(scalar.value)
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
        let badgeFont = KeyOverlayFont.badgeNSFont(
            size: max(10, fontSize * 0.55),
            weight: .semibold
        )
        return labelWidth + badge.size(withAttributes: [.font: badgeFont]).width
    }
}
#endif
