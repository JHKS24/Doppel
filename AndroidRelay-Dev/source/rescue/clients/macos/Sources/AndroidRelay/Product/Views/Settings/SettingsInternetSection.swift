import AndroidRelayCore
import SwiftUI

@MainActor final class TunnelSwitchModel: ObservableObject {
    @Published private(set) var state: RelayHostInstallation.TunnelSwitch?
    @Published private(set) var pending: Bool?
    @Published private(set) var failure: String?
    @Published private(set) var checked = false
    private let installation: RelayHostInstallation
    private let changed: @MainActor () -> Void

    init(installation: RelayHostInstallation = .current, changed: @escaping @MainActor () -> Void = {}) {
        self.installation = installation
        self.changed = changed
    }

    func refresh() async {
        let installation = installation
        state = try? await installation.tunnelSwitch()
        checked = true
    }

    func set(on: Bool) {
        guard pending == nil, state != nil, state != .notInstalled else { return }
        pending = on
        failure = nil
        let installation = installation
        Task {
            let done = (try? await installation.setTunnel(on: on)) == true
            await refresh()
            pending = nil
            if !done {
                failure =
                    on
                    ? L10n.render("터널을 켜지 못했어요. 터널 설정 안내에서 상태를 확인해 주세요.")
                    : L10n.render("터널을 끄지 못했어요. 다시 시도해 주세요.")
            }
            changed()
        }
    }

    var isOn: Bool { pending ?? (state == .on) }
    var canSwitch: Bool { pending == nil && state != nil && state != .notInstalled }

    var detail: String {
        if let pending { return pending ? L10n.render("켜는 중") : L10n.render("끄는 중") }
        guard checked else { return L10n.render("확인 중") }
        return switch state {
        case .on: L10n.render("켜져 있어요. 폰이 다른 네트워크에 있어도 이 Mac에 연결할 수 있어요.")
        case .off: L10n.render("Cloudflare 터널이 꺼져 있어요. 다른 연결 방식은 그대로 쓸 수 있어요.")
        case .stopped: L10n.render("실행 중이 아니에요. 켜면 다시 시작해요.")
        case .notInstalled: L10n.render("설정 안내에서 토큰을 넣으면 켤 수 있어요.")
        case nil: L10n.render("터널 상태를 확인하지 못했어요.")
        }
    }
}

@MainActor final class TailscaleSwitchModel: ObservableObject {
    @Published private(set) var status: Tailscale.Status?
    @Published private(set) var pending: Bool?
    @Published private(set) var failure: String?
    @Published private(set) var checked = false
    private let tailscale: Tailscale
    private let enable: @MainActor () async -> String?
    private let changed: @MainActor () -> Void

    init(
        tailscale: Tailscale = Tailscale(), enable: @escaping @MainActor () async -> String?,
        changed: @escaping @MainActor () -> Void = {}
    ) {
        self.tailscale = tailscale
        self.enable = enable
        self.changed = changed
    }

    func refresh() async {
        status = try? await tailscale.status()
        checked = true
    }

    func set(on: Bool) {
        guard canSwitch else { return }
        pending = on
        failure = nil
        let tailscale = tailscale
        Task {
            let failure =
                on
                ? await enable()
                : (try? await tailscale.setServe(on: false)) == nil
                    ? L10n.render("요청을 처리하지 못했어요. 연결과 권한을 확인한 뒤 다시 시도해 주세요.") : nil
            await refresh()
            pending = nil
            self.failure = failure
            changed()
        }
    }

    var isOn: Bool {
        if let pending { return pending }
        if case .running(_, _, true) = status { return true }
        return false
    }
    var canSwitch: Bool {
        if case .running = status { return pending == nil }
        return false
    }

    var detail: String {
        if let pending { return pending ? L10n.render("켜는 중") : L10n.render("끄는 중") }
        guard checked else { return L10n.render("확인 중") }
        return (status ?? .unknown).connectionDetail
    }
}

extension Tailscale.Status {
    var connectionDetail: String {
        switch self {
        case .stopped: L10n.render("Mac에서 Tailscale이 꺼져 있어요. Tailscale을 열어 연결해 주세요.")
        case .needsApproval: L10n.render("이 Mac을 Tailscale에 연결하려면 관리자 승인이 필요해요.")
        case .starting: L10n.render("Mac에서 Tailscale을 연결하고 있어요.")
        case .otherUser: L10n.render("다른 Mac 사용자가 Tailscale에 연결되어 있어요.")
        case .needsLogin: L10n.render("Tailscale에 로그인해 주세요.")
        case .notInstalled: L10n.render("이 Mac에 Tailscale이 없어요.")
        case .unknown: L10n.render("Tailscale 상태를 확인하지 못했어요. 앱에서 연결을 확인해 주세요.")
        case .running(_, false, _): L10n.render("Tailscale은 연결됐어요. 관리 화면에서 HTTPS 인증서를 켜 주세요.")
        case .running(_, true, false): L10n.render("Tailscale은 연결됐고 이 Mac의 공유 주소는 꺼져 있어요.")
        case .running(_, true, true): L10n.render("이 Mac의 공유 주소가 켜져 있어요. 폰에서도 Tailscale을 연결해 주세요.")
        }
    }
}

struct SettingsInternetSection: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var mobile: MobileDataController
    @ObservedObject private var service: ProductService
    @ObservedObject private var enrollment: RelayEnrollmentController
    @StateObject private var tunnel: TunnelSwitchModel
    @StateObject private var tailscale: TailscaleSwitchModel
    @State private var sending = false
    @State private var confirmingRemoval = false

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
        mobile = root.mobileData
        service = root.service
        enrollment = root.relayEnrollment
        _tunnel = StateObject(
            wrappedValue: TunnelSwitchModel(changed: { [weak root] in
                Task { @MainActor in await root?.tunnelGuide.source.refresh() }
            }))
        _tailscale = StateObject(
            wrappedValue: TailscaleSwitchModel(
                enable: { [weak root] in
                    let guide = root?.tailscaleGuide.source as? TailscaleSetupGuide
                    await guide?.enable()
                    return guide?.failure
                },
                changed: { [weak root] in
                    Task { @MainActor in await root?.tailscaleGuide.source.refresh() }
                }))
    }

    private var addresses: [String] {
        var cloudflare: String?
        if tunnel.state != nil, tunnel.state != .notInstalled,
            let hostname = (root.tunnelGuide.source as? TunnelSetupGuide)?.verification?.hostname
        {
            cloudflare = "wss://" + hostname
        }
        var result: [String] = []
        for address in [
            prefs.policy.relayServerURL.trimmingCharacters(in: .whitespacesAndNewlines), cloudflare,
            tailscale.status?.relayURL,
        ]
        .compactMap({ $0 }) where !address.isEmpty && !result.contains(address) { result.append(address) }
        return result
    }

    private func hostname(_ address: String) -> String { URL(string: address)?.host() ?? address }

    var body: some View {
        Section {
            if !root.isPhone {
                SettingsAdaptiveRow {
                    Toggle(isOn: Binding(get: { tunnel.isOn }, set: { tunnel.set(on: $0) })) {
                        SettingsExplanation(title: L10n.render("Cloudflare 터널"), detail: tunnel.detail)
                    }
                    .disabled(!prefs.isAuthority || !tunnel.canSwitch)
                } trailing: {
                    Button(L10n.render("설정 안내")) { root.tunnelGuide.openManually() }
                }
                .settingsSearchTarget("internet-tunnel")
                if let failure = tunnel.failure {
                    Text(failure).font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(
                        horizontal: false, vertical: true)
                }
                SettingsAdaptiveRow {
                    Toggle(isOn: Binding(get: { tailscale.isOn }, set: { tailscale.set(on: $0) })) {
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                            Text(L10n.render("Tailscale"))
                            Text(tailscale.detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                                horizontal: false, vertical: true)
                            Text(L10n.render("Mac과 휴대폰은 같은 Tailscale 계정이어야 해요."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .disabled(!prefs.isAuthority || !tailscale.canSwitch)
                } trailing: {
                    Button(L10n.render("설정 안내")) { root.tailscaleGuide.openManually() }
                }
                if let failure = tailscale.failure {
                    Text(failure).font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(
                        horizontal: false, vertical: true)
                }
                if addresses.count > 1 {
                    Picker(
                        L10n.render("폰에 보낼 주소"),
                        selection: Binding(get: { prefs.policy.relayServerURL }, set: { prefs.setRelayServerURL($0) })
                    ) {
                        ForEach(addresses, id: \.self) { Text(verbatim: hostname($0)).tag($0) }
                    }
                    .disabled(!prefs.isAuthority)
                } else if let address = addresses.first {
                    LabeledContent(L10n.render("폰에 보낼 주소"), value: hostname(address))
                }
                if case .pending(let serial) = mobile.internetAddressDelivery {
                    SettingsAdaptiveRow {
                        SettingsExplanation(
                            title: "", detail: serial == nil ? L10n.render("폰을 USB로 연결하거나 같은 Wi-Fi에 두면 보낼 수 있어요.") : "")
                    } trailing: {
                        Button(L10n.render("폰에 주소 보내기")) {
                            sending = true
                            Task {
                                _ = await mobile.pairUsingLocalConnection(serial: serial, updatingInternetAddress: true)
                                sending = false
                            }
                        }
                        .disabled(!prefs.isAuthority || serial == nil || sending)
                    }
                }
            }
            LabeledContent(
                L10n.render("연결 상태"),
                value: mobile.internetConnectionSuspended
                    ? L10n.render("쉬는 중, Mac이 폰 핫스팟에 연결됨") : mobile.state.label)
            if mobile.phoneUpdateRequired { Text(L10n.render("폰 앱을 업데이트해 주세요. 현재 인터넷 연결은 이전 프로토콜을 써요.")) }
            RelayEnrollmentNotice(mobile: mobile, enrollment: root.isPhone ? nil : enrollment, showsReady: true)
            if !root.isPhone,
                ![.unavailable(.hostNotInstalled), .unavailable(.notConfigured), .checking].contains(
                    mobile.relayEnrollmentAvailability)
            {
                Button(L10n.render("인터넷 연결 지우기"), role: .destructive) { confirmingRemoval = true }
                    .disabled(
                        !prefs.isAuthority || enrollment.hostOperation == .installing
                            || enrollment.hostOperation == .removing
                    )
                    .settingsTrailing()
            }
            if !root.isPhone, enrollment.hostOperation == .failed {
                Text(L10n.render("요청을 처리하지 못했어요. 연결과 권한을 확인한 뒤 다시 시도해 주세요."))
                    .font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(
                        horizontal: false, vertical: true)
            }
            SettingsConnectionButton(
                service: service,
                alsoRefresh: {
                    if !root.isPhone {
                        await mobile.refreshInternetRelayAddresses?()
                        await tunnel.refresh()
                        await tailscale.refresh()
                    }
                }
            ).disabled(mobile.isBusy && !mobile.isReceivingClipboard)
        } header: {
            Text(L10n.render("인터넷 연결"))
        } footer: {
            if !root.isPhone {
                Text(L10n.render("폰이 밖에 있을 때 쓰는 연결이에요. 꺼도 USB, 같은 Wi-Fi, 폰 핫스팟 연결은 그대로예요."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            if !root.isPhone {
                await mobile.refreshInternetRelayAddresses?()
                await tunnel.refresh()
                await tailscale.refresh()
            }
        }
        .confirmationDialog(L10n.render("인터넷 연결 지우기"), isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(L10n.render("지우기"), role: .destructive) {
                Task {
                    _ = await enrollment.removeHost()
                    await tunnel.refresh()
                    await tailscale.refresh()
                }
            }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("이 Mac의 릴레이와 터널 서비스를 지워요. 폰 등록과 터널 토큰은 남아요."))
        }
    }
}
