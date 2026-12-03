#if os(macOS)
import AppKit
import SwiftUI
import CoreText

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

    /// 系统内置、且适合显示按键的字体家族，在"推荐字体"分组里置顶（PingFang SC 永远第一）。
    nonisolated static let builtInFamilies: Set<String> = ["PingFang SC", "Helvetica Neue", "SF Pro"]

    /// 中文字体家族名关键字。只用于追加"推荐字体"（常见中文字体），不用于把"全部字体"过滤成子集。
    nonisolated static let cjkFamilyHints: [String] = [
        "pingfang", "songti", "heiti", "kaiti", "hiragino", "noto sans cjk", "noto serif cjk",
        "source han", "wenquanyi", "lxgw", "sarasa", "黑", "宋", "楷", "仿", "思源", "冬青", "方正"
    ]

    /// 判定"中文字体"用的探测字符：常用汉字。只要有一个字没有字形，就认为它不是中文字体。
    nonisolated private static let chineseProbeCharacters = "的中是国人不一有大年在和"

    /// 常见中文字体候选，界面"推荐字体"分组由它 + 内置字体组成。
    /// 按名字关键字筛选（不做字形探测），所以"中文字体"分组里仍可能出现名字没提示词的家族。
    nonisolated static let fallbackFamilies: [String] = {
        let matchingFamilies = NSFontManager.shared.availableFontFamilies.filter { family in
            cjkFamilyHints.contains { family.localizedCaseInsensitiveContains($0) }
        }
        return sortFamilies(matchingFamilies)
    }()

    /// 系统中所有可用字体家族（含用户安装的字体），按本地化顺序排序。
    /// 注意：`availableFontFamilies` 只枚举"家族"（一个家族内的 Regular/Bold/Italic 等
    /// face 不会单独出现）；安装后新增的字体需要重启 App 才会出现在这里。
    nonisolated static func allFamilies() -> [String] {
        sortFamilies(NSFontManager.shared.availableFontFamilies.filter(isPickableFamily))
    }

    /// 字体家族是否真的可用于绘制：空、以 "." 开头的私有家族（系统内部 alias）排除。
    nonisolated static func isPickableFamily(_ family: String) -> Bool {
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix(".")
    }

    /// 按本地化（自然）顺序排序并去重；内置字体置顶，其中 PingFang SC 永远第一。
    nonisolated static func sortFamilies(_ families: some Sequence<String>) -> [String] {
        var seen = Set<String>()
        let unique = families.filter { seen.insert($0).inserted }
        let sorted = unique.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let builtIn = sorted.filter { builtInFamilies.contains($0) }
        return builtIn.filter { $0 == "PingFang SC" }
            + builtIn.filter { $0 != "PingFang SC" }
            + sorted.filter { !builtInFamilies.contains($0) }
    }

    /// 按字形判断字体是否覆盖常用汉字，也就是"中文字体"。
    /// 不能只靠家族名关键字：`Hannotate SC`、`HarmonyOS Sans SC`、`思源黑体` 这类名字里
    /// 不一定有提示词，而 `Noto Sans Batak` 之类只沾了 "noto" 的并不是中文字体。
    nonisolated static func coversChinese(_ family: String) -> Bool {
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontFamilyNameAttribute: family] as CFDictionary
        )
        let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
        for character in chineseProbeCharacters {
            let units = Array(character.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count),
                  glyphs.allSatisfy({ $0 != 0 }) else {
                return false
            }
        }
        return true
    }

    /// "全部字体"分组里按首字母归组的键：A–Z，非拉丁字母/数字等其它归入 "#"。
    nonisolated static func indexKey(for family: String) -> String {
        // 取第一个字母，忽略开头的空白/符号（"2x Studio" → "#"，"《X》" → "X"）。
        guard let first = family.unicodeScalars.first(where: CharacterSet.letters.contains) else { return "#" }
        guard first.isASCII else { return "#" }
        return String(Character(first)).uppercased()
    }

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

/// 外观页"首选字体"菜单的分组数据：推荐字体 / 中文字体 / 其它字体（按首字母）。
/// 纯数据，不依赖 SwiftUI；全量字形探测只在构造时做一次。
nonisolated struct FontFamilyCatalog {
    nonisolated struct Section: Hashable {
        let key: String
        let families: [String]
    }

    /// 系统内置、适合显示按键的字体，放进推荐分组。
    let recommended: [String]
    /// 字形覆盖常用汉字、且不在推荐分组里的字体。
    let chinese: [String]
    /// 其余字体按首字母归组：A–Z，其余归入 "#"（排在最后）。
    let otherSections: [Section]

    private let installedFamilies: Set<String>

    nonisolated init(installed: [String], recommended: [String], builtIn: Set<String>) {
        var recommendedFamilies = recommended
        for family in installed where builtIn.contains(family) {
            if !recommendedFamilies.contains(family) { recommendedFamilies.append(family) }
        }
        self.recommended = recommendedFamilies

        let recommendedSet = Set(recommendedFamilies)
        let chineseFamilies = installed.filter {
            !recommendedSet.contains($0) && KeyOverlayFont.coversChinese($0)
        }
        self.chinese = chineseFamilies

        let excluded = recommendedSet.union(chineseFamilies)
        var sections: [String: [String]] = [:]
        for family in installed where !excluded.contains(family) {
            sections[KeyOverlayFont.indexKey(for: family), default: []].append(family)
        }
        self.otherSections = sections.keys
            .sorted { a, b in
                if a == "#" { return b != "#" }
                if b == "#" { return false }
                return a < b
            }
            .map { Section(key: $0, families: sections[$0] ?? []) }

        self.installedFamilies = Set(installed)
    }

    /// 当前所选字体是否仍安装（卸载后菜单里查不到它，需要提示用户）。
    nonisolated func isInstalled(_ family: String) -> Bool {
        installedFamilies.contains(family)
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
