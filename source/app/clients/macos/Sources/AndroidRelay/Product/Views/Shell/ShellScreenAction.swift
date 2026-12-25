import AndroidRelayCore
import SwiftUI

struct ShellScreenPresentation {
    let requested: Bool
    var isOpening: Bool = false
    var status: MirrorSessionSummary? = nil
    var connectAction: PhoneConnectAction? = nil
    private var reconnectTitle: String? {
        guard !requested, let connectAction, connectAction != .connect else { return nil }
        return connectAction.title
    }
    var primaryTitle: String { requested ? L10n.render("화면 보기") : reconnectTitle ?? L10n.render("폰 화면 열기") }
    var commandTitle: String {
        requested ? L10n.render("폰 화면 닫기") : reconnectTitle ?? L10n.render("폰 화면 열기")
    }
    var primaryShortcutHint: String? { requested ? nil : "⌘Return" }
    var isEnabled: Bool { !isOpening && (requested || connectAction?.isEnabled != false) }
    var primaryHelp: String {
        if !requested, let connectAction, !connectAction.isEnabled { return connectAction.help }
        if requested, let status { return primaryTitle + ", " + status.text }
        guard let hint = primaryShortcutHint else { return primaryTitle }
        return primaryTitle + " (" + hint + ")"
    }
}

enum ShellScreenAction: Equatable {
    case show, open, close, connect, reconnect, settings
    static func resolve(requested: Bool, connected: Bool, paired: Bool, allowed: Bool, toggling: Bool = false) -> Self {
        if requested { return toggling ? .close : .show }
        if !connected { return paired ? .reconnect : .connect }
        if !allowed { return .settings }
        return .open
    }
}

extension ProductRoot {
    public func showPhoneScreen() { performShellScreenAction(toggling: false) }
    func performShellScreenAction(toggling: Bool) {
        switch ShellScreenAction.resolve(
            requested: mirror.wantsScreen || mirror.state.isActive,
            connected: service.isConnected, paired: pairings.hasSavedDevice, allowed: service.allows(.screen),
            toggling: toggling)
        {
        case .show:
            mirror.presentWindow()
            if mirror.preparationFailure?.offersConnectionRepair == true { repairScreenRequest() }
        case .open:
            if let deviceID = service.status?.deviceID { recordedUnlock.screenOpenRequested(deviceID: deviceID) }
            Task { await openScreen() }
        case .close: Task { await closeScreen() }
        case .connect: ShellNavigation.shared.connectPhone()
        case .reconnect:
            PhoneConnectAction.current(service, paired: true).perform(service: service)
        case .settings: SettingsNavigator.open(feature: .screen)
        }
    }
}
