import AndroidRelayCore
import Combine
import Foundation

@MainActor final class ShellCommandsObservation: ObservableObject {
    struct Visible: Equatable {
        let language: AppLanguage
        let screenRequested: Bool
        let screenAllowed: Bool
        let connected: Bool
        let phase: ConnectionPhase
        let connect: PhoneConnectAction
        let reconnect: PhoneHoldPresentation.Reconnect?
        let cover: PhoneMenuGuardCommand
        let pause: PhoneMenuPauseCommand
        let developer: Bool
        let debugging: PhoneConnectionDebugging.State?
        let debuggingAllowed: [Bool]
        let audioRequested: Bool
        let canToggleAudio: Bool

        @MainActor init(_ root: ProductRoot) {
            let service = root.service
            let protection = root.mirror.protection
            language = AppLocalization.shared.language
            screenRequested = root.mirror.wantsScreen || root.mirror.state.isActive
            screenAllowed = service.allows(.screen)
            connected = service.isConnected
            phase = service.phase
            connect = PhoneConnectAction.current(service, paired: root.pairings.hasSavedDevice)
            reconnect = PhoneHoldPresentation.reconnect(
                held: root.phoneHoldLift.held, offered: root.phoneHoldLift.offered,
                phase: service.phase)
            cover = PhoneMenuGuardCommand(
                phase: protection.phase, enabled: protection.enabled, hasOwners: protection.hasOwners,
                adbRequestable: PhoneMenuGuardCommand.requestable(service.adbFeatureStates[.screenCover]),
                openingFailed: protection.openingFailure != nil)
            pause = PhoneMenuPauseCommand(
                phase: service.phase, connected: service.isConnected, hasProblem: service.problem != nil)
            developer = root.preferences.policy.developer
            debugging = service.debuggingState
            debuggingAllowed = PhoneDebuggingSwitch.allCases.map(service.canSwitchDebugging)
            audioRequested = root.audio.isRequested
            canToggleAudio = SidebarPlaybackPresentation.canToggleAudio(
                requested: root.audio.isRequested,
                screenAllowed: service.allows(.screen), routeAvailable: service.playbackRoute != nil)
        }
    }

    @Published private(set) var visible: Visible
    private var subscription: AnyCancellable?
    private var askedDebugging: String?
    private var debuggingUnanswered = false
    private var unansweredStatus: ProductStatus?

    init(_ root: ProductRoot) {
        visible = Visible(root)
        let changes: [AnyPublisher<Void, Never>] = [
            root.service.uiPublication.changes.eraseToAnyPublisher(),
            root.mirror.protection.uiPublication.changes.eraseToAnyPublisher(),
            root.mirror.objectWillChange.eraseToAnyPublisher(), root.audio.objectWillChange.eraseToAnyPublisher(),
            root.pairings.objectWillChange.eraseToAnyPublisher(),
            root.phoneHoldLift.objectWillChange.eraseToAnyPublisher(),
            root.preferences.objectWillChange.eraseToAnyPublisher(),
            DistributedNotificationCenter.default().publisher(for: AppLanguagePreference.changedNotification)
                .map { _ in () }.eraseToAnyPublisher(),
        ]
        subscription = Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { [weak self, weak root] in
            MainActor.assumeIsolated {
                guard let self, let root else { return }
                let next = Visible(root)
                if self.visible != next { self.visible = next }
                self.askDebugging(root.service)
            }
        }
        askDebugging(root.service)
    }

    func askDebugging(_ service: ProductService) {
        guard visible.connected, service.status?.isPrimaryMac != false else {
            askedDebugging = nil
            debuggingUnanswered = false
            return
        }
        let phone = service.mainDeviceID
        let status = service.status
        guard visible.developer, askedDebugging != phone || (debuggingUnanswered && unansweredStatus != status),
            service.supportsFullDebuggingControl
        else { return }
        askedDebugging = phone
        debuggingUnanswered = false
        Task { [weak self] in
            let answered = await service.refreshPhoneDebugging()
            if let self, !answered, askedDebugging == phone {
                debuggingUnanswered = true
                unansweredStatus = status
            }
        }
    }
}
