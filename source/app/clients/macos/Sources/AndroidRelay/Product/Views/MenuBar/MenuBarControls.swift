import SwiftUI

enum MenuBarSurface {
    static let fill = Color.primary.opacity(0.045)
    static let shape = RoundedRectangle(cornerRadius: RelayMetrics.Radius.card)
}

struct MenuBarButtonStyle: ButtonStyle {
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, filled: filled)
    }

    private struct Surface: View {
        let configuration: ButtonStyle.Configuration
        let filled: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: filled ? RelayMetrics.Radius.card : RelayMetrics.Radius.small)
                        .fill(
                            enabled && (hovered || configuration.isPressed || focused)
                                ? Color.accentColor.opacity(configuration.isPressed ? 0.22 : 0.13)
                                : filled ? MenuBarSurface.fill : Color.clear)
                }
                .overlay {
                    if focused && enabled {
                        RoundedRectangle(cornerRadius: filled ? RelayMetrics.Radius.card : RelayMetrics.Radius.small)
                            .strokeBorder(Color.accentColor, lineWidth: RelayMetrics.Size.menuFocusStroke)
                    }
                }
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

extension View {
    func menuBarFocus(_ focus: FocusState<MenuBarFocus?>.Binding, equals value: MenuBarFocus) -> some View {
        focusable().focused(focus, equals: value).id(value)
    }
}
