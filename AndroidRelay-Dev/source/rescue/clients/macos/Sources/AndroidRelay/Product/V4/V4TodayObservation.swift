import AndroidRelayCore
import Combine

@MainActor final class V4TodayObservation: ObservableObject {
    struct Visible: Equatable {
        let connected: Bool
        let deviceID: String?
        let identityEpoch: Int
        let photosEnabled: Bool
        let clipboardEnabled: Bool
        let notificationUpdatesPaused: Bool
        let allowed: [Bool]
        let reasons: [String?]
        let canSendClipboard: Bool

        static let features: [ProductFeature] = [.notifications, .calls, .clipboard, .photos]

        @MainActor init(_ service: ProductService) {
            connected = service.isConnected
            deviceID = service.status?.deviceID
            identityEpoch = service.identityEpoch
            photosEnabled = service.preferences.policy.permits(.photos)
            clipboardEnabled = service.preferences.policy.permits(.clipboard)
            notificationUpdatesPaused = service.notificationUpdatesPaused
            allowed = Self.features.map { service.allows($0) }
            reasons = Self.features.map { service.featureOffReason($0)?.detail }
            canSendClipboard = service.preferences.policy.permitsClipboard(.macToPhone) && service.allows(.clipboard)
        }
    }

    private(set) var visible: Visible
    private var subscription: AnyCancellable?
    private var policySubscription: AnyCancellable?

    init(service: ProductService) {
        visible = Visible(service)
        subscription = service.objectWillChange.sink { [weak self, weak service] in
            guard let self, let service else { return }
            refresh(service)
        }
        policySubscription = service.preferences.$policy.sink { [weak self, weak service] policy in
            Task { @MainActor [weak self, weak service] in
                guard let service, service.preferences.policy == policy else { return }
                self?.refresh(service)
            }
        }
    }

    private func refresh(_ service: ProductService) {
        let next = Visible(service)
        guard visible != next else { return }
        objectWillChange.send()
        visible = next
    }
}
