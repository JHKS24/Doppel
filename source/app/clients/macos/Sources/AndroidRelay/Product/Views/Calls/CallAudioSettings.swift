import AndroidRelayCore
import AppKit
import SwiftUI

struct CallAudioSettings: View {
    @ObservedObject var bluetooth: BluetoothCallController
    @ObservedObject var listen: CallOverlayPreferences
    var root: ProductRoot?
    var service: ProductService? = nil
    var openPhoneBluetoothSettings: (() async -> PhoneBluetoothSettingsResult)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                FeatureTitle(title: L10n.render("Mac 통화 설정"), beta: true).font(.headline)
                Spacer()
                Button {
                    bluetooth.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help(L10n.render("새로고침")).accessibilityLabel(L10n.render("새로고침"))
            }
            Toggle(
                L10n.render("Mac에서 통화 듣기"),
                isOn: Binding(
                    get: { listen.listenOnMac },
                    set: { allowed in
                        listen.listenOnMac = allowed
                        if !allowed { root?.moveCallAudioToPhone() }
                        root?.updateBluetoothLifecycle(createIfEnabled: allowed)
                    })
            ).toggleStyle(.switch)
            if let service, listen.listenOnMac {
                CallAudioHealthNotice(
                    bluetooth: bluetooth, service: service,
                    openPhoneBluetoothSettings: openPhoneBluetoothSettings, compact: true)
            }
            Picker(L10n.render("Mac으로 받을 폰"), selection: $bluetooth.selectedPhoneID) {
                Text(L10n.render("선택 안 함")).tag(String?.none)
                ForEach(bluetooth.phones) { phone in Text(phone.name).tag(Optional(phone.id)) }
                if let selected = bluetooth.selectedPhoneID, !bluetooth.phones.contains(where: { $0.id == selected }) {
                    Text(L10n.render("선택한 폰을 찾을 수 없어요")).tag(Optional(selected))
                }
            }
            if bluetooth.phones.isEmpty {
                Text(L10n.render("폰을 Mac과 블루투스로 연결해 주세요."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message = bluetooth.audioRouteMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button(L10n.render("블루투스 설정 열기")) {
                guard let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") else { return }
                NSWorkspace.shared.open(url)
            }
        }.padding(RelayMetrics.Spacing.xl)
            .frame(minWidth: RelayMetrics.Size.inspectorMinWidth)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { bluetooth.refresh() }
    }
}
