import AndroidRelayCore
import SwiftUI

enum PhoneDebuggingSwitch: CaseIterable {
    case wireless, usb

    var scope: PhoneConnectionDebugging.Scope { self == .wireless ? .wireless : .usb }

    func isOn(_ state: PhoneConnectionDebugging.State?) -> Bool? {
        self == .wireless ? state?.wirelessEnabled : state?.usbEnabled
    }
}

extension ProductService {
    func debuggingIsOn(_ item: PhoneDebuggingSwitch) -> Bool? { item.isOn(debuggingState) }

    func canSwitchDebugging(_ item: PhoneDebuggingSwitch) -> Bool {
        status?.isPrimaryMac != false && !debuggingBusy && debuggingIsOn(item) != nil
            && (item == .wireless ? canControlWirelessDebugging : isConnected && supportsUSBDebuggingControl == true)
    }

    func switchDebugging(_ item: PhoneDebuggingSwitch) async {
        guard let on = debuggingIsOn(item) else { return }
        await setPhoneDebugging(!on, scope: item.scope)
    }
}

struct PhoneDebuggingControls: View {
    @ObservedObject var service: ProductService
    var switches = false
    var inMenu = false
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            if switches {
                VStack(spacing: 0) {
                    wireless
                    Divider().padding(.horizontal, RelayMetrics.Spacing.l)
                    usb
                }
                .background(
                    RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(
                        Color(nsColor: .windowBackgroundColor)))
            } else {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    wireless
                    usb
                }.fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if usbNeedsUpdate {
                    Text(L10n.render("USB 디버깅은 폰 앱을 업데이트하면 쓸 수 있어요"))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if service.debuggingBusy {
                    ProgressView().controlSize(.small).accessibilityLabel(L10n.render("디버깅 변경 중"))
                }
                if !switches, service.debuggingState?.pausedForApp == true {
                    Text(L10n.render("폰에서 고른 앱을 쓰는 동안 디버깅을 꺼 뒀어요")).font(.callout).foregroundStyle(.secondary)
                }
                if let failure = service.debuggingFailure { Text(failure).font(.callout).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, inMenu ? RelayMetrics.Size.menuInset : 0)
        }
        .task(id: service.isConnected && service.status?.isPrimaryMac != false) {
            await service.refreshPhoneDebugging()
        }
    }
    private var usbNeedsUpdate: Bool { service.isConnected && service.supportsUSBDebuggingControl == false }
    private var wireless: some View {
        control(L10n.render("무선 디버깅"), symbol: "wifi", item: .wireless)
            .accessibilityIdentifier("debugging.wireless")
    }

    private var usb: some View {
        control(L10n.render("USB 디버깅"), symbol: "cable.connector", item: .usb)
            .help(usbNeedsUpdate ? L10n.render("USB 디버깅은 폰 앱을 업데이트하면 쓸 수 있어요") : L10n.render("USB 디버깅"))
            .accessibilityIdentifier("debugging.usb")
    }

    private func control(_ name: String, symbol: String, item: PhoneDebuggingSwitch) -> some View {
        let state = service.debuggingIsOn(item)
        let press = { onSamePhone({ service.mainDeviceID }) { await service.switchDebugging(item) } }
        return Group {
            if switches {
                HStack {
                    Text(name).font(.body)
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    Toggle(name, isOn: Binding(get: { state == true }, set: { _ in press() })).labelsHidden()
                        .settingsSwitch()
                }
                .padding(.horizontal, RelayMetrics.Spacing.l).frame(minHeight: 36)
            } else {
                pill(name: name, state: state, symbol: symbol, action: press)
            }
        }
        .disabled(!service.canSwitchDebugging(item))
    }

    private func pill(name: String, state: Bool?, symbol: String, action: @escaping () -> Void) -> some View {
        let on = state == true
        return Button(action: action) {
            Label(name, systemImage: symbol).labelStyle(RelayButtonLabelStyle()).font(.callout.weight(.semibold))
                .foregroundStyle(on ? Color.white : Color.primary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true).offset(y: -0.5)
                .padding(.horizontal, RelayMetrics.Size.menuInset)
                .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.menuLine, maxHeight: .infinity)
                .background(
                    on ? V4MacColors.fill(service.preferences.policy.accentColor) : Color.clear,
                    in: MenuBarSurface.shape
                )
                .contentShape(MenuBarSurface.shape)
        }
        .buttonStyle(MenuBarButtonStyle(filled: true))
        .accessibilityLabel(name)
        .accessibilityValue(
            state == nil
                ? RelayFeatureState.unchecked.title : on ? RelayFeatureState.on.title : RelayFeatureState.off.title
        )
        .accessibilityHint(state == nil ? "" : on ? L10n.render("누르면 꺼져요") : L10n.render("누르면 켜져요"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
