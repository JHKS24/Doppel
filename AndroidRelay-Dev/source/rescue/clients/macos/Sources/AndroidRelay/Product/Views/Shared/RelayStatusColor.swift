import AppKit
import SwiftUI

enum RelayStatusColor {
    static let success = dynamic(light: 0x16794A, dark: 0x57D392)
    static let warning = dynamic(light: 0x9D5A00, dark: 0xF0B75A)
    static let warningFill = dynamic(light: 0xFFF5E3, dark: 0x392E20)
    static let warningBorder = dynamic(light: 0xE0BE88, dark: 0x79572B)
    static let warningText = dynamic(light: 0x56370D, dark: 0xFFF1DC)
    static let danger = dynamic(light: 0xC62828, dark: 0xFF8A80)
    static let supporting = dynamic(light: 0x484A50, dark: 0xC8CACF)
    static let metadata = dynamic(light: 0x53555C, dark: 0xB9BBC1)
    static let actionFill = dynamic(light: 0xF5F5F6, dark: 0x3A3B3E)
    static let deleteFill = dynamic(light: 0xB32926, dark: 0xB53632)

    static func nsColor(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
    }

    private static func dynamic(light: Int, dark: Int) -> Color { Color(nsColor: nsColor(light: light, dark: dark)) }

    static let values: [(light: Int, dark: Int)] = [(0x16794A, 0x57D392), (0x9D5A00, 0xF0B75A), (0xC62828, 0xFF8A80)]
}

struct RelayActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
        configuration.label
            .font(.callout.weight(.medium)).lineLimit(1)
            .foregroundStyle(enabled ? Color.primary : Color.secondary)
            .padding(.horizontal, RelayMetrics.Spacing.m)
            .frame(minWidth: RelayMetrics.Size.compactRow, minHeight: RelayMetrics.Size.compactRow)
            .background(RelayStatusColor.actionFill, in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(configuration.isPressed ? 0.45 : 0.2)) }
            .opacity(enabled ? 1 : 0.6)
            .contentShape(shape)
    }
}
