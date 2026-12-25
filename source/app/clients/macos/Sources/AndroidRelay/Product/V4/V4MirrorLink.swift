import AndroidRelayCore
import Foundation

enum MirrorLinkPath: String, Codable, CaseIterable, Sendable {
    case wifi, hotspot, usb, lan, internet, fiveG = "5g", lte

    static func resolve(internet: Bool, usb: Bool, lan: Bool, phoneNetwork: String?) -> Self {
        if usb { return .usb }
        if internet {
            let network = (phoneNetwork ?? "").uppercased()
            if network.contains("5G") || network.contains("NR") { return .fiveG }
            if network.contains("LTE") || network.contains("4G") { return .lte }
            return .internet
        }
        return lan ? .lan : .wifi
    }

    static func current(carrier: PathManager.Kind?, internet: Bool, phoneNetwork: String?, onPhoneHotspot: Bool = false)
        -> Self
    {
        switch carrier {
        case .usb: .usb
        case .wirelessADB: onPhoneHotspot ? .hotspot : .wifi
        case .lan: onPhoneHotspot ? .hotspot : phoneNetwork == "Wi-Fi" ? .wifi : .lan
        case .relayDirect, .relayWSS: resolve(internet: true, usb: false, lan: false, phoneNetwork: phoneNetwork)
        case nil:
            onPhoneHotspot && !internet
                ? .hotspot : resolve(internet: internet, usb: false, lan: false, phoneNetwork: phoneNetwork)
        }
    }

    @MainActor static func current(_ service: ProductService) -> Self {
        current(
            carrier: service.paths?.current?.kind, internet: service.activeTransport == .mobileData,
            phoneNetwork: service.status?.network, onPhoneHotspot: service.onPhoneHotspot)
    }

    var connectedSentence: String {
        switch self {
        case .hotspot: L10n.render("폰 핫스팟으로 연결됨")
        case .internet: L10n.render("인터넷으로 연결됨")
        case .lan: L10n.render("\(label)으로 연결됨")
        default: L10n.render("\(label)로 연결됨")
        }
    }

    var symbolName: String {
        switch self {
        case .wifi: "wifi"
        case .hotspot: "personalhotspot"
        case .internet, .fiveG, .lte: "antenna.radiowaves.left.and.right"
        case .usb, .lan: "cable.connector"
        }
    }

    var label: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .hotspot: L10n.render("폰 핫스팟")
        case .usb: "USB"
        case .lan: "LAN"
        case .internet: L10n.render("인터넷")
        case .fiveG: "5G"
        case .lte: "LTE"
        }
    }
}

enum MirrorLinkAction: String, Codable, CaseIterable, Sendable {
    case connect, reconnect, retry, disconnect, lift

    var cardAction: V4DeviceCard.Action {
        switch self {
        case .connect: .connect
        case .reconnect: .reconnect
        case .retry: .retry
        case .disconnect: .disconnect
        case .lift: .liftPhoneStop
        }
    }

    init?(_ action: V4DeviceCard.Action) {
        switch action {
        case .connect: self = .connect
        case .reconnect: self = .reconnect
        case .retry: self = .retry
        case .disconnect: self = .disconnect
        case .liftPhoneStop: self = .lift
        case .openScreen, .pause: return nil
        }
    }
}

struct MirrorLinkPresentation: Codable, Equatable, Sendable {
    var path: String
    var state: String
    var tone: String
    var chip: String
    var title: String
    var detail: String
    var action: String
    var actionLabel: String
    var disconnectLabel: String
    var info: [String]
    var help: String = ""

    static func make(
        _ state: V4DeviceCard.State, path: MirrorLinkPath,
        remoteResume: Bool = ConnectionControlsModel.phoneHoldLiftAvailable,
        search: MirrorLinkSearch = .local
    ) -> Self {
        let action = V4DeviceCard.buttons(state, remoteResume: remoteResume).compactMap(MirrorLinkAction.init).first
        let tone: String =
            switch V4DeviceCard.tone(state) {
            case .on: "on"
            case .stopped: "stopped"
            case .off: "off"
            case .trying: "trying"
            }
        var value = Self(
            path: path.rawValue, state: "", tone: tone, chip: "", title: "", detail: "",
            action: "", actionLabel: "", disconnectLabel: "", info: [])
        switch state {
        case .connected:
            value.state = "connected"
            value.chip = path.label
            value.info = [L10n.render("연결 경로: \(path.label)")]
            value.disconnectLabel = V4DeviceCard.label(.disconnect)
            value.help = path.connectedSentence
            return value
        case .pausedHere(let minutes):
            value.state = "paused"
            value.chip = L10n.render("잠시 멈춤|state")
            value.title = L10n.render("연결을 1시간 멈췄어요")
            value.detail = L10n.render("\(minutes)분 뒤 자동으로 다시 연결해요")
        case .phoneStopped(.paused(let minutes)):
            value.state = "phoneStopped"
            value.chip = L10n.render("잠시 멈춤|state")
            value.title = L10n.render("폰에서 연결을 1시간 멈췄어요")
            value.detail =
                minutes.map { L10n.render("\($0)분 뒤 자동으로 다시 연결해요") } ?? V4DeviceCard.hint(
                    state, remoteResume: remoteResume) ?? ""
        case .phoneStopped(let stop):
            value.state = "phoneStopped"
            value.chip = stop == .disconnected ? L10n.render("끊김") : L10n.render("연결 안 됨")
            value.title = V4DeviceCard.detail(state)
            value.detail = V4DeviceCard.hint(state, remoteResume: remoteResume) ?? L10n.render("폰에서 허용해 두어 여기서 풀 수 있어요")
        case .disconnected:
            value.state = "disconnected"
            value.chip = L10n.render("꺼짐")
            value.title = L10n.render("연결을 끊었어요")
        case .noDevice:
            value.state = "disconnected"
            value.chip = L10n.render("꺼짐")
            value.title = L10n.render("연결된 폰이 없어요")
        case .searching(let phase, let gap):
            value.state = "searching"
            value.chip = L10n.render("찾는 중")
            switch gap {
            case nil where phase == .reconnecting:
                value.chip = phase.title
                value.title = phase.title
                value.detail = search.hint
            case nil:
                value.title = L10n.render("폰을 찾는 중이에요")
                value.detail = search.hint
            case .observed(let text)?:
                value.title = L10n.render("폰을 찾는 중이에요")
                value.detail = text
            case let gap?:
                value.title = gap.title
                value.detail = gap.advice ?? ""
            }
        }
        if let action {
            value.action = action.rawValue
            value.actionLabel = V4DeviceCard.label(action.cardAction, paired: state != .noDevice)
        }
        value.info = [value.chip]
        value.help = value.chip
        return value
    }
}

extension ProductRoot {
    func connectionState(at now: Date = Date()) -> V4DeviceCard.State {
        V4DeviceCard.state(
            paired: pairings.hasSavedDevice, phase: service.phase, connected: service.isConnected, gap: service.gap,
            pauseDeadline: pauseDeadline, now: now,
            phoneStop: phoneHoldLift.held ? (service.phoneOff ? .off : .held) : nil)
    }

    func connectionLine(at now: Date = Date()) -> String {
        V4DeviceCard.detail(connectionState(at: now), route: service.isConnected ? .current(service) : nil)
    }

    var mirrorLink: MirrorLinkPresentation {
        let path = MirrorLinkPath.current(service)
        return .make(
            connectionState(), path: path, remoteResume: phoneHoldLift.offered,
            search: .from(preferences.policy))
    }

    func mirrorLinkChanged(_ link: MirrorLinkPresentation?) {
        mirror.refreshPresentation()
        mirrorLinkTick?.cancel()
        mirrorLinkTick = nil
        guard link?.state == "paused" else { return }
        mirrorLinkTick = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard let self else { return }
            self.mirrorLinkChanged(self.mirrorLink)
        }
    }

    func performMirrorLink(_ action: MirrorLinkAction) {
        if action == .connect, !pairings.hasSavedDevice {
            ShellNavigation.shared.connectPhone()
            return
        }
        if let shared = V4DeviceCard.shared(action.cardAction) {
            ConnectionControlsRunner.perform(shared, service: service)
        }
    }
}

enum MirrorLinkSearch: Equatable, Sendable {
    case automatic, local, internet

    static func from(_ policy: ProductPolicy) -> Self {
        if policy.automaticTransport { return .automatic }
        return policy.connectionMode == .mobileData ? .internet : .local
    }

    var hint: String {
        switch self {
        case .local: L10n.render("같은 Wi-Fi인지 확인해 주세요")
        case .internet: L10n.render("폰이 인터넷에 연결돼 있는지 확인해 주세요")
        case .automatic: L10n.render("같은 Wi-Fi나 인터넷으로 폰을 찾고 있어요")
        }
    }
}
