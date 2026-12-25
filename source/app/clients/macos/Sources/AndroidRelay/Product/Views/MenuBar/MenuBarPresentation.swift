import AndroidRelayCore
import Foundation

struct MenuBarConnectionActions: Equatable {
    let reconnect: Bool
    let pause: Bool
    let disconnect: Bool

    init(phase: ConnectionPhase, connected: Bool, hasProblem: Bool) {
        reconnect =
            phase == .paused || phase == .disconnected || hasProblem
            || (phase == .connected && !connected)
        pause = connected && phase != .paused
        disconnect = phase != .disconnected
    }
}

struct MenuBarCount {
    enum Evidence {
        case confirmed, unconfirmed, permissionRequired

        static func list(hasRows: Bool, loaded: Bool) -> Self { hasRows || loaded ? .confirmed : .unconfirmed }

        static func messages(_ badge: MessageUnseenBadge) -> Self {
            badge.complete || badge.count > 0 ? .confirmed : .unconfirmed
        }

        static func calls(hasRows: Bool, load: CallListLoadState, historyGranted: Bool?) -> Self {
            historyGranted ?? (load != .permissionRequired)
                ? list(hasRows: hasRows, loaded: load == .loaded) : .permissionRequired
        }
    }

    let title: String
    let state: RelayFeatureState?
    let stateTitle: String?
    let help: String

    init(_ feature: ProductFeature, macPermits: Bool, reason: FeatureOffReason?, evidence: Evidence = .confirmed) {
        let reason = macPermits ? reason : .macOff
        let reconnects = [.phoneRecovering, .phoneDisconnected].map(FeatureOffReason.notificationService).contains(
            reason)
        state =
            switch (reason, evidence) {
            case (.macOff, _), (.phoneOff, _): .off
            case (.phonePermission, _), (nil, .permissionRequired): .needed
            case (.primaryMac, _): .primaryMac
            case (.notificationService, _), (nil, .unconfirmed): .unchecked
            case (nil, .confirmed): nil
            }
        stateTitle = reconnects ? L10n.render("다시 연결 중") : state == .needed ? L10n.render("허용 필요") : nil
        title = feature == .calls && (state == nil || state == .unchecked) ? L10n.render("부재중") : feature.title
        help = reason?.help(feature) ?? (state == .needed ? L10n.render("통화 기록 권한을 허용해 주세요") : title)
    }
}

struct MenuBarFeedback: Equatable {
    private enum Content: Equatable {
        case result(String)
        case player(UUID, ProductMediaController.CommandNotice.Reason)
    }

    private let content: Content
    let deadline: ContinuousClock.Instant
    var noticeID: UUID? {
        if case .player(let id, _) = content { return id }
        return nil
    }
    var text: String { text(in: L10n.language) }
    var playerFailure: String? { noticeID == nil ? nil : text }

    init(_ text: String) {
        content = .result(text)
        deadline = .now.advanced(by: MenuBarPolicy.feedbackDuration)
    }

    private init(_ notice: ProductMediaController.CommandNotice) {
        content = .player(notice.id, notice.reason)
        deadline = notice.issuedAt.advanced(by: MenuBarPolicy.feedbackDuration)
    }

    func text(in language: AppLanguage) -> String {
        switch content {
        case .result(let text): text
        case .player(_, let reason): reason.message(in: language)
        }
    }

    static func updating(
        _ current: Self?, for notice: ProductMediaController.CommandNotice?,
        now: ContinuousClock.Instant = .now
    ) -> Self? {
        if let notice {
            let next = Self(notice)
            if now < next.deadline { return next }
        }
        return current?.noticeID == nil ? current : nil
    }
}

struct MenuBarNotificationPreview: Equatable {
    let appName: String
    let title: String?
    let body: String?

    init(
        _ item: AndroidNotificationSnapshot, policy: NotificationPreviewPolicy,
        customization: NotificationCustomization = NotificationCustomization()
    ) {
        let shown = item.preview(customization.hideContent ? .hideContent : policy).applying(customization)
        appName = shown.appName
        title = shown.title.isEmpty || shown.title == shown.appName || shown.title == item.appName ? nil : shown.title
        body = shown.body.isEmpty ? nil : shown.body
    }

    static func recent(_ items: [AndroidNotificationSnapshot]) -> [AndroidNotificationSnapshot] {
        var result: [AndroidNotificationSnapshot] = []
        result.reserveCapacity(MenuBarPolicy.recentLimit)
        for item in items {
            let index =
                result.firstIndex {
                    item.postedAtEpochMilliseconds == $0.postedAtEpochMilliseconds
                        ? item.id < $0.id : item.postedAtEpochMilliseconds > $0.postedAtEpochMilliseconds
                } ?? result.endIndex
            guard index < MenuBarPolicy.recentLimit else { continue }
            result.insert(item, at: index)
            if result.count > MenuBarPolicy.recentLimit { result.removeLast() }
        }
        return result
    }
}

enum MenuBarFocus: Hashable {
    case reconnect, mirror, clipboard, wake, dnd
    case notifications, messages, calls, preview, notification(String)
    case endCall, previous, playback, next, quickDial, pause, disconnect, main, settings, quit

    static func moved(from current: Self?, in available: [Self], forward: Bool) -> Self? {
        guard !available.isEmpty else { return nil }
        guard let current, let index = available.firstIndex(of: current) else {
            return forward ? available.first : available.last
        }
        return available[(index + (forward ? 1 : available.count - 1)) % available.count]
    }

    static func reconciled(_ current: Self?, in available: [Self]) -> Self? {
        if let current, available.contains(current) { return current }
        return available.first
    }
}

enum MenuBarDndMode: String, CaseIterable {
    case off, priority, alarms, none

    static func isHighlighted(_ actual: String?) -> Bool {
        guard let actual, let mode = Self(rawValue: actual) else { return false }
        return mode != .off
    }

    var title: String {
        switch self {
        case .off: L10n.render("꺼짐")
        case .priority: L10n.render("우선 알림만")
        case .alarms: L10n.render("알람만")
        case .none: L10n.render("모두 차단")
        }
    }
}
