import AndroidRelayCore
import SwiftUI

enum RelayCardLook {
    static let fill = Color(nsColor: .quaternarySystemFill)
    static let border = Color(nsColor: .separatorColor)
    static let radius = RelayMetrics.Radius.card
}

extension View {
    func relayCard(active: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: RelayCardLook.radius)
        return background(active ? Color.accentColor.opacity(0.09) : RelayCardLook.fill, in: shape)
            .overlay {
                shape.strokeBorder(active ? Color.accentColor.opacity(0.25) : RelayCardLook.border).allowsHitTesting(
                    false)
            }
    }
}

extension RelayMetrics.Size {
    static let toolbarIcon: CGFloat = 28
    static let toolbarItemInset: CGFloat = 4
    static let listInset: CGFloat = 16
    static let formWidth: CGFloat = 744
    static let symbolTiny: CGFloat = 10
    static let symbolSmall: CGFloat = 12
    static let symbolMedium: CGFloat = 16
    static let symbolLarge: CGFloat = 24
    static let symbolHero: CGFloat = 44
    static let dialPadField: CGFloat = 24
    static let dialPadDigit: CGFloat = 22
    static let dialPadLetters: CGFloat = 10
}

struct RelayToolbarIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.body)
            .foregroundStyle(enabled ? Color.primary : Color.secondary)
            .frame(width: RelayMetrics.Size.toolbarIcon, height: RelayMetrics.Size.toolbarIcon)
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.12 : 0),
                in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
            )
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
    }
}

struct RelayButtonLabelStyle: LabelStyle {
    var iconOnly = false

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                configuration.icon
                configuration.title
            }
        }
    }
}

extension View {
    func relayOnFirstLine(_ style: NSFont.TextStyle) -> some View {
        alignmentGuide(.firstTextBaseline) {
            $0[VerticalAlignment.center] + NSFont.preferredFont(forTextStyle: style).capHeight / 2
        }
    }

    func relayPageListRow() -> some View {
        let side = RelayMetrics.Spacing.xxl - RelayMetrics.Size.listInset
        return listRowInsets(EdgeInsets(top: 0, leading: side, bottom: 0, trailing: side)).listRowSeparator(.hidden)
    }

    func relayPageTitleInset() -> some View {
        padding(.leading, RelayMetrics.Spacing.xxl - RelayMetrics.Size.toolbarItemInset)
    }

    func relayFormBar() -> some View {
        padding(.horizontal, RelayMetrics.Spacing.xxl).frame(maxWidth: RelayMetrics.Size.formWidth)
    }

    func relayDefaultAction() -> some View {
        keyboardShortcut(.defaultAction).buttonStyle(RelayActionButtonStyle(prominent: true))
    }

    func relayCancelAction() -> some View {
        keyboardShortcut(.cancelAction).buttonStyle(RelayActionButtonStyle())
    }

    func relaySearchCapsule() -> some View {
        padding(.horizontal, RelayMetrics.Spacing.m)
            .frame(height: RelayMetrics.Size.toolbarIcon)
            .background(Color(nsColor: .tertiarySystemFill), in: Capsule())
    }
}

struct RelaySearchField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .frame(width: RelayMetrics.Size.iconSmall).accessibilityHidden(true)
            ToolbarSearchField(text: $text, prompt: prompt)
        }.relaySearchCapsule()
    }
}

struct RelaySectionReloadButton: View {
    var title = L10n.render("다시 확인")
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "arrow.clockwise") }
            .buttonStyle(RelayActionButtonStyle(iconOnly: true))
            .help(title).accessibilityLabel(title)
    }
}

struct RelayDisclosureChevron: View {
    let open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: open)
            .frame(width: RelayMetrics.Size.iconSmall)
    }
}

struct RelayPopUpLabel: View {
    let value: String
    var wraps = false

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(value).lineLimit(wraps ? nil : 1).foregroundStyle(.primary)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.bold)).foregroundStyle(.primary)
                .frame(width: RelayMetrics.Size.iconMedium, height: RelayMetrics.Size.iconMedium)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
        .contentShape(Rectangle())
    }
}

extension View {
    func relayPopUpMenu() -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
    }
}

struct RelaySettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: RelayMetrics.Spacing.xl) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            configuration.content.foregroundStyle(.secondary)
        }
        .frame(minHeight: RelayMetrics.Size.compactRow)
    }
}

enum RelayFeatureState: Equatable {
    case allowed, needed, off, on, unchecked, afterConnection, partial, ready, primaryMac

    var title: String {
        switch self {
        case .allowed: L10n.render("허용됨")
        case .needed: L10n.render("허용 필요|state")
        case .primaryMac: L10n.render("기본 Mac 필요")
        case .off: L10n.render("꺼짐")
        case .on: L10n.render("켜짐")
        case .unchecked: L10n.render("확인 전")
        case .afterConnection: L10n.render("연결 후 확인")
        case .partial: L10n.render("일부 켜짐")
        case .ready: L10n.render("사용 가능")
        }
    }

    var color: Color {
        switch self {
        case .allowed, .ready: RelayStatusColor.success
        case .needed, .primaryMac: RelayStatusColor.warning
        case .off, .on, .unchecked, .afterConnection, .partial: .secondary
        }
    }
}

struct RelayStateLabel: View {
    let state: RelayFeatureState
    var title: String? = nil

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            if state == .allowed || state == .ready { Image(systemName: "checkmark") }
            if state == .needed { Image(systemName: "exclamationmark.circle") }
            Text(title ?? state.title)
        }
        .font(.callout)
        .foregroundStyle(state.color)
        .accessibilityElement(children: .combine)
    }
}
