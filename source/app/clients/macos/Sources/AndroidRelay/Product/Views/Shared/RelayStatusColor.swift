import AppKit
import SwiftUI

enum RelayStatusColor {
    static let success = dynamic(light: 0x16794A, dark: 0x57D392)
    static let warning = dynamic(light: 0x9D5A00, dark: 0xF0B75A)
    static let warningFill = dynamic(light: 0xFFF5E3, dark: 0x392E20)
    static let warningBorder = dynamic(light: 0xE0BE88, dark: 0x79572B)
    static let warningText = dynamic(light: 0x56370D, dark: 0xFFF1DC)
    static let danger = dynamic(light: 0xC62828, dark: 0xFF8A80)
    static let dangerFill = dynamic(light: 0xC62828, dark: 0xC62828)
    static let supporting = dynamic(light: 0x484A50, dark: 0xC8CACF)
    static let metadata = dynamic(light: 0x53555C, dark: 0xB9BBC1)
    static let choiceFill = dynamic(light: 0xC2C4C9, dark: 0x5E6065)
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

extension EnvironmentValues {
    @Entry var relayActionFill: Color = V4MacColors.fill(.blue)
}

struct FloatingActionButtonStyle: ButtonStyle {
    @Environment(\.relayActionFill) private var fill

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.medium)).foregroundStyle(Color.white)
            .frame(width: RelayMetrics.Size.largeRow, height: RelayMetrics.Size.largeRow)
            .background(fill, in: Circle())
            .shadow(color: .black.opacity(0.25), radius: RelayMetrics.Spacing.xs, y: RelayMetrics.Spacing.xxs)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Circle())
    }
}

struct RelayActionButtonStyle: ButtonStyle {
    var prominent = false
    var selected = false
    var iconOnly = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.relayActionFill) private var primaryFill

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = enabled && prominent
        let fill =
            highlighted
            ? primaryFill : enabled && selected ? Color.accentColor.opacity(0.2) : RelayStatusColor.actionFill
        let shape = RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
        configuration.label
            .labelStyle(RelayButtonLabelStyle(iconOnly: iconOnly))
            .font(.callout.weight(.medium)).lineLimit(1)
            .foregroundStyle(highlighted ? Color.white : enabled ? Color.primary : Color.secondary)
            .padding(.horizontal, iconOnly ? 0 : RelayMetrics.Spacing.m)
            .frame(minWidth: RelayMetrics.Size.compactRow, maxWidth: iconOnly ? RelayMetrics.Size.compactRow : nil)
            .frame(height: RelayMetrics.Size.compactRow)
            .background(fill, in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(configuration.isPressed ? 0.45 : 0.2)) }
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.6)
            .contentShape(shape)
    }
}
