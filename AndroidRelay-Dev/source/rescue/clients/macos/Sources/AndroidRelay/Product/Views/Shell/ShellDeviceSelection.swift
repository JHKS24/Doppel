import AndroidRelayCore

enum ShellDeviceSelection: Equatable {
    case mode(PairedDeviceMode)
    case device(String)

    static func resolve(_ id: String, in devices: PairedDevices) -> Self? {
        guard devices.devices.contains(where: { $0.id == id }) else { return nil }
        if devices.normal?.id == id { return .mode(.normal) }
        if devices.test?.id == id { return .mode(.test) }
        return .device(id)
    }
}

extension ProductRoot {
    func selectShellDevice(_ id: String) {
        guard let action = ShellDeviceSelection.resolve(id, in: pairings.value) else { return }
        switch action {
        case .mode(let mode): setDeviceMode(mode)
        case .device(let id): selectMainDevice(id)
        }
    }
}

extension ShellSection {
    func badgeAccessibilityValue(_ count: Int) -> String {
        guard count > 0 else { return "" }
        switch self {
        case .notifications: return L10n.render("새 알림 \(count)개")
        case .messages: return MessageUnseenBadge(count: count, complete: true).accessibilityValue
        case .calls: return L10n.render("부재중 전화 \(count)건")
        default: return ""
        }
    }
}
