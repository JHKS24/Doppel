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

struct MenuBarNotificationPreview: Equatable {
    let appName: String
    let title: String?
    let body: String?

    init(_ item: AndroidNotificationSnapshot, showBodies: Bool) {
        appName = item.appName
        title = showBodies && !item.title.isEmpty ? item.title : nil
        body = showBodies && !item.body.isEmpty ? item.body : nil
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
