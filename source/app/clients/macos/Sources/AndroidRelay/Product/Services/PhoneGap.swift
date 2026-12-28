import AndroidRelayCore
import Foundation

enum PhoneGap: Equatable, Sendable {
    case macOffline, pairingMissing, securityMismatch
    case notResponding(last: Date?), notFoundNearby(last: Date?)
    case observed(String)

    static let patience = PathManager.Kind.relayWSS.heartbeatInterval * 3

    struct Evidence: Equatable {
        var pairingMissing = false
        var needsNearby = false
        var usbUnready = false
        var usbSilent = false
        var macOnline: Bool?
        var internetRefusals = 0
        var blocked: String?
        var nearbyOnly = false
        var absentFromServer = false
        var patienceSpent = false
        var last: Date?
    }

    static func resolve(_ evidence: Evidence) -> Self? {
        if evidence.pairingMissing { return .pairingMissing }
        if evidence.needsNearby { return .observed(L10n.render("이 페어링은 서버 없이 USB나 같은 Wi-Fi에서 쓸 수 있어요.")) }
        if evidence.usbUnready { return .observed(L10n.render("USB 감지됨, 폰 허용 또는 연결 확인 필요")) }
        if evidence.usbSilent {
            return evidence.patienceSpent
                ? .notResponding(last: evidence.last) : .observed(L10n.render("USB 감지됨, 앱 응답 기다리는 중"))
        }
        if !evidence.nearbyOnly {
            if evidence.macOnline == false { return .macOffline }
            if evidence.internetRefusals >= InternetAuthenticationBackoff.failuresBeforeNotice {
                return .securityMismatch
            }
            if evidence.internetRefusals > 0 { return evidence.blocked.map { .observed($0) } }
            if evidence.absentFromServer, evidence.patienceSpent { return .notResponding(last: evidence.last) }
        }
        if let blocked = evidence.blocked { return .observed(blocked) }
        guard evidence.patienceSpent, evidence.macOnline != nil else { return nil }
        return evidence.nearbyOnly ? .notFoundNearby(last: evidence.last) : .notResponding(last: evidence.last)
    }

    var title: String {
        switch self {
        case .macOffline: L10n.render("Mac이 인터넷에 연결돼 있지 않아요")
        case .pairingMissing: ConnectionEngineError.pairingMissing.localizedDescription
        case .securityMismatch: L10n.render("폰과 보안 정보가 맞지 않아요")
        case .notResponding: L10n.render("폰이 응답하지 않아요")
        case .notFoundNearby: L10n.render("같은 Wi-Fi에서 폰을 찾지 못했어요")
        case .observed(let text): text
        }
    }

    var line: String {
        switch self {
        case .notResponding(let last?): L10n.render("폰이 응답하지 않아요. 마지막 응답 \(Self.moment(last))")
        case .notFoundNearby(let last?): L10n.render("같은 Wi-Fi에서 폰을 찾지 못했어요. 마지막 응답 \(Self.moment(last))")
        default: title
        }
    }

    var advice: String? {
        switch self {
        case .macOffline: L10n.render("연결되면 자동으로 이어져요.")
        case .pairingMissing, .securityMismatch: L10n.render("다시 페어링하면 이어져요.")
        case .notResponding: L10n.render("폰이 켜져 있고 인터넷에 연결돼 있는지 확인해 주세요. 폰을 다시 켰다면 잠금을 한 번 풀어야 이어져요.")
        case .notFoundNearby: L10n.render("폰이 켜져 있고 이 Mac과 같은 Wi-Fi에 있는지 확인해 주세요. 폰을 다시 켰다면 잠금을 한 번 풀어야 이어져요.")
        case .observed: nil
        }
    }

    static func moment(_ date: Date) -> String {
        let time = Date.FormatStyle(locale: L10n.language.locale).hour().minute()
        return date.formatted(Calendar.current.isDateInToday(date) ? time : time.month(.abbreviated).day())
            .replacingOccurrences(of: " ", with: "\u{00A0}")
    }
}
