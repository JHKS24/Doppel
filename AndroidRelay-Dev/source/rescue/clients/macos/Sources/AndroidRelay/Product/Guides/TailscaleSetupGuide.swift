import AndroidRelayCore
import AppKit
import Foundation

@MainActor final class TailscaleSetupGuide: GuideSource {
    static let id = "tailscale"
    static let phoneReadyKey = "guides.tailscale.phoneReady.v1"
    enum Step: String, CaseIterable { case install, signIn, https, serve, phone, sendAddress }
    let guideID = TailscaleSetupGuide.id
    let model = GuideOverlayModel(id: TailscaleSetupGuide.id, title: "", summary: "")
    let attention = GuideAttention.none
    let autoShowEligible = false
    var remoteChecksAllowed = false
    var onStatusChange: () -> Void = {}
    private(set) var status: Tailscale.Status?
    private let tailscale: Tailscale
    private let defaults: UserDefaults
    private let installHost: (Bool) async -> Bool
    private let tunnelInstalled: () -> Bool
    private let setAddress: (String) -> Void
    private let addressDelivery: () -> MobileDataController.InternetAddressDelivery
    private let sendAddress: (String) async -> Bool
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
        setAddress: @escaping (String) -> Void,
        addressDelivery: @escaping () -> MobileDataController.InternetAddressDelivery,
        sendAddress: @escaping (String) async -> Bool,
        open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.tailscale = tailscale
        self.defaults = defaults
        self.installHost = installHost
        self.tunnelInstalled = tunnelInstalled
        self.setAddress = setAddress
        self.addressDelivery = addressDelivery
        self.sendAddress = sendAddress
        self.open = open
        model.perform = { [weak self] step, action in self?.perform(step, action) }
        rebuild()
    }

    func refresh() async {
        model.isChecking = true
        do { status = try await tailscale.status() } catch {
            status = nil
            failure = L10n.render("요청을 처리하지 못했어요. 연결과 권한을 확인한 뒤 다시 시도해 주세요.")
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
            defaults.set(true, forKey: Self.phoneReadyKey)
            rebuild()
        case "enable": Task { await enable() }
        case "send":
            guard case .pending(let serial?) = addressDelivery() else { return }
            Task {
                _ = await sendAddress(serial)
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
        var installed = false
        var signedIn = false
        var https = false
        var serving = false
        var dnsName = ""
        if let status {
            installed = status != .notInstalled
            if case .running(let name, let certificates, let active) = status {
                signedIn = true
                dnsName = name
                https = certificates
                serving = active
            }
        }
        let delivery = addressDelivery()
        let completed = [
            installed, signedIn, https, serving, defaults.bool(forKey: Self.phoneReadyKey), delivery.isComplete,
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
                actions: [.init(id: "open", title: L10n.render("Tailscale 받기"), prominent: true), check]),
            GuideStep(
                id: Step.signIn.rawValue, title: L10n.render("Mac에서 Tailscale 연결"),
                detail: !signedIn && installed ? status?.connectionDetail ?? "" : L10n.render("폰과 같은 계정으로 로그인하세요."),
                actions: [check]),
            GuideStep(
                id: Step.https.rawValue, title: L10n.render("HTTPS 인증서 켜기"),
                detail: L10n.render("Tailscale 관리 화면의 DNS에서 MagicDNS와 HTTPS Certificates를 켜세요."),
                actions: [.init(id: "open", title: L10n.render("DNS 설정 열기"), prominent: true), check]),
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
            TunnelSetupGuide.addressStep(delivery),
        ]
        model.steps = GuideStep.resolve(
            steps, completed: completed, problems: Array(repeating: nil, count: steps.count))
        if let failure { model.steps[status == nil ? 0 : 3].state = .failed(failure) }
    }
}
