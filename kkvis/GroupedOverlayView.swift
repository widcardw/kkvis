#if os(macOS)
import SwiftUI

struct GroupedOverlayView: View {
    let keys: [DisplayedKey]
    let configuration: KeyOverlayConfiguration
    let maximumWidth: CGFloat

    var body: some View {
        let rows = KeyOverlayLayout.groupedRows(
            for: keys,
            configuration: configuration,
            maximumWidth: maximumWidth
        )
        let size = KeyOverlayLayout.size(for: keys, configuration: configuration)

        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { index, key in
                        groupedKey(key)
                            .padding(
                                .leading,
                                index == 0
                                    ? 0
                                    : KeyOverlayLayout.spacing(
                                        between: row[index - 1],
                                        and: key
                                    )
                            )
                    }
                }
            }
        }
        .padding(.horizontal, configuration.keyPadding + 10)
        .padding(.vertical, configuration.keyPadding + 6)
        .frame(width: size.width, height: size.height, alignment: .leading)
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
