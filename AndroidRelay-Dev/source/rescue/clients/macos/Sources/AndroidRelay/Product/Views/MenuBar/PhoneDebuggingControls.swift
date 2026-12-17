import AndroidRelayCore
import SwiftUI

struct PhoneDebuggingControls: View {
    @ObservedObject var service: ProductService
    var switches = false
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            if switches {
                VStack(spacing: 0) {
                    wireless
                    Divider().padding(.horizontal, RelayMetrics.Spacing.l)
                    all
                }
                .background(
                    RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(
                        Color(nsColor: .windowBackgroundColor)))
            } else {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    wireless
                    all
                }
            }
            if service.isConnected && !service.supportsFullDebuggingControl {
                Text(L10n.render("전체 제어: 폰 앱 업데이트 필요")).font(.callout).foregroundStyle(.secondary)
            }
            if service.debuggingBusy { ProgressView().controlSize(.small).accessibilityLabel(L10n.render("디버깅 변경 중")) }
            if let failure = service.debuggingFailure { Text(failure).font(.callout).foregroundStyle(.secondary) }
        }
        .task(id: service.isConnected) { await service.refreshPhoneDebugging() }
    }
    private var wireless: some View {
        control(
            L10n.render("무선"), name: L10n.render("무선 디버깅"), symbol: "wifi",
            on: service.debuggingState?.wirelessEnabled == true
        ) {
            Task { await service.setPhoneDebugging(service.debuggingState?.wirelessEnabled != true, scope: .wireless) }
        }
        .disabled(
            service.debuggingBusy || !service.canControlWirelessDebugging
                || service.debuggingState?.wirelessEnabled == nil
        )
        .accessibilityIdentifier("debugging.wireless")
    }

    private var all: some View {
        control(
            L10n.render("전체"), name: L10n.render("USB와 무선 디버깅"), symbol: "cable.connector",
            on: service.debuggingState?.anyEnabled == true
        ) {
            Task { await service.setPhoneDebugging(service.debuggingState?.anyEnabled != true, scope: .all) }
        }
        .disabled(
            service.debuggingBusy || !service.isConnected || !service.supportsFullDebuggingControl
                || service.debuggingState?.anyEnabled == nil
        )
        .help(service.supportsFullDebuggingControl ? L10n.render("USB와 무선 디버깅") : L10n.render("폰 앱 업데이트가 필요해요"))
        .accessibilityIdentifier("debugging.all")
    }

    @ViewBuilder private func control(
        _ title: String, name: String, symbol: String, on: Bool, action: @escaping () -> Void
    ) -> some View {
        if switches {
            HStack {
                Text(name).font(.body)
                Spacer(minLength: RelayMetrics.Spacing.m)
                Toggle(name, isOn: Binding(get: { on }, set: { _ in action() })).labelsHidden().toggleStyle(.switch)
                    .controlSize(.mini)
            }
            .padding(.horizontal, RelayMetrics.Spacing.l).frame(minHeight: 36)
        } else {
            pill(title, name: name, on: on, symbol: symbol, action: action)
        }
    }

    private func pill(_ title: String, name: String, on: Bool, symbol: String, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Color.white : Color.secondary)
                .padding(.horizontal, RelayMetrics.Spacing.m).frame(height: 24)
                .background(Capsule().fill(on ? V4MacColors.fill(service.preferences.policy.accentColor) : Color.clear))
                .overlay(
                    Capsule().strokeBorder(
                        on ? Color.clear : Color(nsColor: RelayStatusColor.nsColor(light: 0x86868B, dark: 0x8E8E93)))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(on ? L10n.render("켜짐") : L10n.render("꺼짐"))
        .accessibilityHint(on ? L10n.render("누르면 꺼져요") : L10n.render("누르면 켜져요"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
