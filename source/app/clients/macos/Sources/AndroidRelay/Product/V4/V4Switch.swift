import AndroidRelayCore
import AppKit
import SwiftUI

struct V4SwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { V4SwitchRow(configuration: configuration) }
}

enum V4SwitchLook {
    static let offTrackValues = (light: 0xC9CED8, dark: 0x3A3F49)
    static let offKnobValues = (light: 0xFFFFFF, dark: 0x9BA1AB)
    static let offTrack = RelayStatusColor.nsColor(light: offTrackValues.light, dark: offTrackValues.dark)
    static let offKnob = RelayStatusColor.nsColor(light: offKnobValues.light, dark: offKnobValues.dark)
    static let size = CGSize(width: 34, height: 20)
}

private struct V4SwitchRow: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.relayActionFill) private var fill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { configuration.isOn.toggle() }
        } label: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                V4SwitchLabel(label: configuration.label)
                track
            }
            .frame(minHeight: RelayMetrics.Size.compactRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(V4SwitchButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isToggle)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityValue(configuration.isOn ? L10n.render("켜짐") : L10n.render("꺼짐"))
    }

    private var track: some View {
        let on = configuration.isOn
        let size = V4SwitchLook.size
        return Capsule()
            .fill(on ? fill : Color(nsColor: V4SwitchLook.offTrack))
            .frame(width: size.width, height: size.height)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(on ? Color.white : Color(nsColor: V4SwitchLook.offKnob))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .padding(RelayMetrics.Spacing.xxs)
            }
            .opacity(enabled ? 1 : 0.45)
            .fixedSize()
    }
}

private struct V4SwitchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private struct V4SwitchLabel<Label: View>: View {
    let label: Label
    var body: some View {
        if #available(macOS 15.0, *) {
            Gate(label: label)
        } else {
            label
            Spacer(minLength: RelayMetrics.Spacing.m)
        }
    }
    @available(macOS 15.0, *)
    private struct Gate: View {
        let label: Label
        @Environment(\.labelsVisibility) private var visibility
        var body: some View {
            if visibility != .hidden {
                label
                Spacer(minLength: RelayMetrics.Spacing.m)
            }
        }
    }
}

extension View {
    func settingsSwitch() -> some View { modifier(SettingsSwitchStyle()) }
}

private struct SettingsSwitchStyle: ViewModifier {
    @Environment(\.settingsV4) private var v4
    func body(content: Content) -> some View {
        if v4 { content.toggleStyle(V4SwitchToggleStyle()) } else { content.toggleStyle(.switch) }
    }
}
