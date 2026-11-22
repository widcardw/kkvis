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

    var title: String {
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

    var title: String {
        switch self {
        case .uppercase: "全大写"
        case .lowercase: "全小写"
        case .modified: "跟随 Shift"
        }
    }
}

struct KeyOverlayConfiguration: Equatable {
    var position: OverlayPosition
    var fontSize: CGFloat
    var keyPadding: CGFloat
    var edgeMargin: CGFloat
    var releaseDuration: Double
    var characterMode: KeyCharacterMode
}

@MainActor
@Observable
private final class KeyOverlayPresentation {
    var keys: [DisplayedKey] = []
    var pressedKeyCodes: [UInt16] = []
    var configuration = KeyOverlayConfiguration(
        position: .bottomCenter,
        fontSize: 20,
        keyPadding: 8,
        edgeMargin: 36,
        releaseDuration: 0.5,
        characterMode: .uppercase
    )

    var visibleKeys: [DisplayedKey] {
        guard configuration.characterMode == .modified else { return keys }
        let hasOtherModifier = pressedKeyCodes.contains {
            [54, 55, 58, 59, 61, 62, 63].contains($0)
        }
        return hasOtherModifier ? keys : keys.filter { ![56, 60].contains($0.keyCode) }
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
        configuration: KeyOverlayConfiguration
    ) {
        presentation.configuration = configuration
        presentation.keys = keys
        presentation.pressedKeyCodes = pressedKeyCodes
        let visibleKeys = presentation.visibleKeys

        guard !visibleKeys.isEmpty else {
            panel?.orderOut(nil)
            return
        }

        let panel = makePanelIfNeeded()
        let keySize = configuration.fontSize + configuration.keyPadding * 2 + 12
        let keySpacing: CGFloat = 8
        let panelWidth = CGFloat(visibleKeys.count) * keySize
            + CGFloat(max(0, visibleKeys.count - 1)) * keySpacing
            + 20
        let panelHeight = keySize + 20

        let panelSize = NSSize(width: panelWidth, height: panelHeight)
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
        let frame = screen.visibleFrame
        let margin = min(configuration.edgeMargin, max(0, min(frame.width - panel.frame.width, frame.height - panel.frame.height)))

        let x: CGFloat
        switch configuration.position {
        case .topLeft, .centerLeft, .bottomLeft:
            x = frame.minX + margin
        case .topCenter, .center, .bottomCenter:
            x = frame.midX - panel.frame.width / 2
        case .topRight, .centerRight, .bottomRight:
            x = frame.maxX - panel.frame.width - margin
        }

        let y: CGFloat
        switch configuration.position {
        case .topLeft, .topCenter, .topRight:
            y = frame.maxY - panel.frame.height - margin
        case .centerLeft, .center, .centerRight:
            y = frame.midY - panel.frame.height / 2
        case .bottomLeft, .bottomCenter, .bottomRight:
            y = frame.minY + margin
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
        let keySize = configuration.fontSize + configuration.keyPadding * 2 + 12
        let keySpacing: CGFloat = 8
        let visibleKeys = presentation.visibleKeys
        let panelWidth = CGFloat(visibleKeys.count) * keySize
            + CGFloat(max(0, visibleKeys.count - 1)) * keySpacing
            + 20
        let panelHeight = keySize + 20

        HStack(spacing: keySpacing) {
            ForEach(visibleKeys) { key in
                Text(KeyLabel.name(for: key, mode: configuration.characterMode))
                    .font(.system(size: configuration.fontSize, weight: .semibold, design: .rounded))
                    .monospaced()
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
                        if key.pressCount >= 2 {
                            Text("\(key.pressCount)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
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
        }
        .frame(width: panelWidth, height: panelHeight)
        .background(.clear)
    }
}

private enum KeyLabel {
    private static let labels: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y",
        17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=",
        25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U",
        33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K",
        41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥",
        49: "␣", 50: "`", 51: "⌫", 53: "Esc", 54: "⌘", 55: "⌘", 56: "⇧", 57: "⇪",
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
}
#endif
