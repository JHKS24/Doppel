import AndroidRelayCore
import Foundation

public enum ShellSection: String, CaseIterable, Identifiable, Sendable {
    case home, notifications, messages, calls, apps, photos, files, clipboard

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .home: L10n.render("홈")
        case .notifications: L10n.render("알림")
        case .messages: L10n.render("문자")
        case .calls: L10n.render("전화")
        case .apps: L10n.render("앱")
        case .photos: L10n.render("사진")
        case .files: L10n.render("파일")
        case .clipboard: L10n.render("클립보드")
        }
    }
    public var systemImage: String {
        switch self {
        case .home: "house"
        case .notifications: "bell"
        case .messages: "bubble.left"
        case .calls: "phone"
        case .apps: "square.grid.2x2"
        case .photos: "photo"
        case .files: "folder"
        case .clipboard: "doc.on.clipboard"
        }
    }
    public var shortcut: String { String(Self.allCases.firstIndex(of: self)! + 1) }

    public static func badge(_ count: Int) -> String? { count > 0 ? String(count) : nil }

    static func restored(_ value: String?) -> Self {
        if let value, let section = Self(rawValue: value) { return section }
        switch value {
        case "앱": return .apps
        case "사진": return .photos
        case "파일": return .files
        case "클립보드": return .clipboard
        case "문자": return .messages
        case "전화", "최근 통화", "연락처": return .calls
        case "알림": return .notifications
        default: return .home
        }
    }
}

struct ShellURLDestination: Equatable {
    let section: ShellSection
    let number: String?

    static func parse(_ url: URL) -> Self? {
        if let route = PhoneURLRoute.parse(url) {
            switch route.kind {
            case .phone: return Self(section: .calls, number: route.number)
            case .message: return Self(section: .messages, number: route.number)
            case .quick: return nil
            }
        }
        guard url.scheme?.lowercased() == RelayIdentity.current.appURLScheme,
            let host = url.host?.lowercased(), ["phone", "message", "messages", "notifications"].contains(host),
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let section: ShellSection = host == "phone" ? .calls : host == "notifications" ? .notifications : .messages
        let raw =
            parts.queryItems?.first(where: { $0.name == "number" })?.value
            ?? url.path.split(separator: "/").first.map(String.init)
        guard let raw, !raw.isEmpty else { return Self(section: section, number: nil) }
        let digits = PhoneNumberFormatting.withoutDisplayFormatting(raw)
        guard section != .notifications, raw.count <= 120, !digits.isEmpty,
            digits.allSatisfy({ $0.isASCII && ($0.isNumber || "+*#".contains($0)) })
        else { return nil }
        return Self(section: section, number: raw)
    }
}

enum ShellConnectionPresentation {
    static func status(connected: Bool, phase: ConnectionPhase, pauseUntil: Date? = nil, now: Date = Date()) -> String {
        if connected { return L10n.render("연결됨") }
        switch phase {
        case .searching, .connecting, .reconnecting, .disconnected: return phase.title
        case .connected: return L10n.render("연결 끊김")
        case .paused:
            guard let pauseUntil, pauseUntil > now else { return phase.title }
            return L10n.render(
                "\(pauseUntil.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.language.locale)))까지 멈췄어요"
            )
        }
    }
    static func route(snapshot: ShellRouteSnapshot?, internet: Bool, device: AndroidDevice?) -> ConnectionRouteLabel {
        let fallback = ConnectionRouteLabel.current(connected: true, local: !internet, device: device)
        guard let snapshot, snapshot != .disconnected else { return fallback }
        let observed = ConnectionRouteLabel(path: snapshot.control)
        return observed == .unknown || observed == .notUsed ? fallback : observed
    }
    static func encryption(_ snapshot: ShellRouteSnapshot?) -> String? {
        guard let snapshot, snapshot != .disconnected, snapshot.productEncrypted else { return nil }
        return L10n.render("앱 데이터 암호화됨")
    }
    static func latency(_ diagnostics: [String: String]) -> Int? {
        guard let text = diagnostics["peerRTTMilliseconds"], let value = Double(text),
            value.isFinite, value >= 0, value < Double(Int.max)
        else { return nil }
        return Int(value.rounded(.down))
    }
    static func sentence(
        connected: Bool, phase: ConnectionPhase, battery: Int?, pauseUntil: Date? = nil,
        charging: Bool = false, chargeCompletionEpochMilliseconds: Int64? = nil,
        lastKnown: Bool = false, now: Date = Date()
    ) -> String {
        let state = status(connected: connected, phase: phase, pauseUntil: pauseUntil, now: now)
        guard connected, let battery, (0...100).contains(battery) else { return state }
        return state + ", " + (lastKnown ? L10n.render("마지막 상태") + ", " : "")
            + batteryText(battery, charging: charging, completion: chargeCompletionEpochMilliseconds, now: now)
    }
    static func batteryText(_ battery: Int, charging: Bool, completion: Int64?, now: Date = Date()) -> String {
        var text = L10n.render("배터리 \(battery)%")
        guard charging else { return text }
        if battery >= 100 { return text + ", " + L10n.render("충전 완료") }
        text += ", " + L10n.render("충전 중")
        if let milliseconds = completion {
            let eta = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
            if eta > now, eta.timeIntervalSince(now) <= 48 * 3_600 {
                text +=
                    ", "
                    + L10n.render(
                        "충전 완료 예상: \(eta.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.language.locale)))"
                    )
            }
        }
        return text
    }
}

extension ProductRoot {
    var pauseDeadline: Date? {
        let seconds = preferences.policy.pauseUntilEpochSeconds
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }
}
