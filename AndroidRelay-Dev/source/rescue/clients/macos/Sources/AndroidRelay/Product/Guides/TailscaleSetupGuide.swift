import AndroidRelayCore
import AppKit
import Foundation

@MainActor final class TailscaleSetupGuide: GuideSource {
    static let id = "tailscale"
    private static let phoneReady = "guides.tailscale.phoneReady.v1"
    private var phoneReadyKey: String { Self.phoneReady + (phone().map { "." + $0 } ?? "") }
    enum Step: String, CaseIterable { case install, signIn, https, serve, phone, apps, sendAddress }
    let guideID = TailscaleSetupGuide.id
    let model = GuideOverlayModel(id: TailscaleSetupGuide.id, title: "", summary: "")
    let attention = GuideAttention.none
    let autoShowEligible = false
    let offersSuppression = false
    private(set) var routeSetUp = false
    var remoteChecksAllowed = false
    var onStatusChange: () -> Void = {}
    private(set) var status: Tailscale.Status?
    private let tailscale: Tailscale
    private let defaults: UserDefaults
    private let installHost: (Bool) async -> Bool
    private let tunnelInstalled: () -> Bool
    private let setAddress: (String) -> Void
    private let phone: () -> String?
    private let addressDelivery: () -> MobileDataController.InternetAddressDelivery
    private let phoneHasAddress: (String) -> Bool
    private let sendAddress: (String) async -> String?
    private var addressError: String?
    private let open: (URL) -> Void
    private(set) var failure: String?
    private var enabling = false

    init(
        tailscale: Tailscale = Tailscale(),
        defaults: UserDefaults = UserDefaults(suiteName: RelayIdentity.current.scoped("local.androidrelay.product"))
            ?? .standard,
        installHost: @escaping (Bool) async -> Bool,
        tunnelInstalled: @escaping () -> Bool = {
            FileManager.default.fileExists(atPath: RelayHostInstallation.current.tunnelPlist.path)
        },
        phone: @escaping () -> String? = { nil },
        setAddress: @escaping (String) -> Void,
        addressDelivery: @escaping () -> MobileDataController.InternetAddressDelivery,
        phoneHasAddress: @escaping (String) -> Bool = { _ in true },
        sendAddress: @escaping (String) async -> String?,
        open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.tailscale = tailscale
        self.defaults = defaults
        self.installHost = installHost
        self.tunnelInstalled = tunnelInstalled
        self.phone = phone
        self.setAddress = setAddress
        self.addressDelivery = addressDelivery
        self.phoneHasAddress = phoneHasAddress
        self.sendAddress = sendAddress
        self.open = open
        model.perform = { [weak self] step, action in self?.perform(step, action) }
        rebuild()
    }

    func refresh() async {
        model.isChecking = true
        do {
            let checked = try await tailscale.status()
            if status != checked { failure = nil }
            status = checked
            routeSetUp = checked.relayURL != nil
        } catch {
            status = nil
            failure = Tailscale.Status.unknown.connectionDetail
        }
        model.isChecking = false
        rebuild()
        onStatusChange()
    }

    func perform(_ step: String, _ action: String) {
        switch action {
        case "open":
            open(
                URL(
                    string: step == Step.install.rawValue
                        ? "https://tailscale.com/download/mac" : "https://login.tailscale.com/admin/dns")!)
        case "check":
            Task {
                failure = nil
                await refresh()
            }
        case "done":
            defaults.set(true, forKey: phoneReadyKey)
            rebuild()
        case "enable": Task { await enable() }
        case "send":
            guard case .pending(let serial?) = addressDelivery() else { return }
            Task {
                addressError = await sendAddress(serial)
                await refresh()
            }
        default: break
        }
    }

    func enable() async {
        guard !enabling else { return }
        enabling = true
        failure = nil
        rebuild()
        if await installHost(tunnelInstalled()) {
            do {
                try await tailscale.setServe(on: true)
                status = try await tailscale.status()
                routeSetUp = status?.relayURL != nil
                if let address = status?.relayURL {
                    setAddress(address)
                } else {
                    failure = L10n.render("요청을 처리하지 못했어요. 연결과 권한을 확인한 뒤 다시 시도해 주세요.")
                }
            } catch { failure = L10n.render("요청을 처리하지 못했어요. 연결과 권한을 확인한 뒤 다시 시도해 주세요.") }
        } else {
            failure = L10n.render("이 Mac의 릴레이 파일을 복구해야 해요.")
        }
        enabling = false
        rebuild()
        onStatusChange()
    }

    private func rebuild() {
        if phone() != nil, defaults.bool(forKey: Self.phoneReady) {
            defaults.set(true, forKey: phoneReadyKey)
            defaults.removeObject(forKey: Self.phoneReady)
        }
        let installed = status.map { $0 != .notInstalled } ?? tailscale.isInstalled
        let delivery = addressDelivery()
        var signedIn = false
        var https = false
        var serving = false
        var dnsName = ""
        if case .running(let name, let certificates, let active) = status {
            signedIn = true
            dnsName = name
            https = certificates
            serving = active && delivery != .noAddress
        }
        let otherAddress = delivery == .delivered && status?.relayURL.map(phoneHasAddress) == false
        let completed = [
            installed, signedIn, https, serving, defaults.bool(forKey: phoneReadyKey),
            delivery.isComplete && !otherAddress,
        ]
        model.isComplete = completed.allSatisfy { $0 }
        model.title = L10n.render("Tailscale 설정")
        model.summary =
            model.isComplete
            ? L10n.render("Tailscale 설정이 끝났어요. 휴대폰의 Tailscale이 켜져 있으면 밖에서도 연결돼요.")
            : L10n.render("도메인 없이 밖에서 연결해요. Mac과 휴대폰에 Tailscale이 필요해요.")
        model.note =
            L10n.render(
                "Mac과 휴대폰은 같은 Tailscale 계정이어야 해요. 휴대폰은 한 번에 한 계정에만 연결되니, 휴대폰에서 이미 쓰는 계정이 있다면 Mac도 그 계정으로 로그인하세요.")
            + " " + L10n.render("회사나 학교 Wi-Fi처럼 Tailscale이 막힌 곳에서는 Cloudflare 터널이 더 잘 연결돼요.")
        let check = GuideStep.Action(id: "check", title: L10n.render("다시 확인"))
        let steps = [
            GuideStep(
                id: Step.install.rawValue, title: L10n.render("Mac에 Tailscale 설치"),
                detail: L10n.render("Tailscale을 설치하고 여세요."),
                actions: [check, .init(id: "open", title: L10n.render("Tailscale 받기"), prominent: true)]),
            GuideStep(
                id: Step.signIn.rawValue, title: L10n.render("Mac에서 Tailscale 연결"),
                detail: !signedIn && installed ? status?.connectionDetail ?? "" : L10n.render("폰과 같은 계정으로 로그인하세요."),
                actions: [check]),
            GuideStep(
                id: Step.https.rawValue, title: L10n.render("HTTPS 인증서 켜기"),
                detail: L10n.render("Tailscale 관리 화면의 DNS에서 MagicDNS와 HTTPS Certificates를 켜세요."),
                actions: [check, .init(id: "open", title: L10n.render("DNS 설정 열기"), prominent: true)]),
            GuideStep(
                id: Step.serve.rawValue, title: L10n.render("이 Mac 주소 켜기"),
                detail: L10n.render("릴레이 서비스를 설치하고 Tailscale 주소에 연결해요."),
                accessories: serving ? [.copyValue(label: L10n.render("주소"), value: dnsName)] : [],
                actions: serving
                    ? [] : [.init(id: "enable", title: L10n.render("켜기"), prominent: true, enabled: https && !enabling)]
            ),
            GuideStep(
                id: Step.phone.rawValue, title: L10n.render("휴대폰에 Tailscale 설치"),
                detail: L10n.render("휴대폰에 Tailscale을 설치하고 Mac과 같은 계정으로 로그인하세요. 휴대폰의 Tailscale이 켜져 있을 때만 연결돼요."),
                actions: [.init(id: "done", title: L10n.render("완료"))]),
            TunnelSetupGuide.addressStep(
                delivery,
                detail: otherAddress
                    ? L10n.render("설정의 ‘폰에 보낼 주소’에서 Tailscale 주소를 고르고 폰에 보내 주세요.") : nil),
        ]
        model.steps = GuideStep.resolve(
            steps, completed: completed, problems: Array(repeating: nil, count: steps.count - 1) + [addressError])
        model.steps.insert(
            GuideStep(
                id: Step.apps.rawValue, title: L10n.render("Tailscale을 쓸 앱 고르기 (선택)"),
                detail: L10n.render(
                    "폰의 Tailscale에서 맨 위 프로필 사진 > App split tunneling을 열어 골라 주세요. 폰의 \(ProductName.app)에서 연결 > Tailscale을 쓸 앱 고르기를 누르면 작은 창으로 따라 할 수 있어요."
                ),
                optional: true), at: model.steps.count - 1)
        if let failure { model.steps[status != nil ? 3 : installed ? 1 : 0].state = .failed(failure) }
    }
}
