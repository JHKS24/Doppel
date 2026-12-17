import AndroidRelayCore
import Combine

@MainActor final class V4TodayObservation: ObservableObject {
    struct Visible: Equatable {
        let connected: Bool
        let deviceID: String?
        let identityEpoch: Int
        let allowed: [Bool]
        let reasons: [String?]

        static let features: [ProductFeature] = [.notifications, .calls, .clipboard]

        @MainActor init(_ service: ProductService) {
            connected = service.isConnected
            deviceID = service.status?.deviceID
            identityEpoch = service.identityEpoch
            allowed = Self.features.map { service.allows($0) }
            reasons = Self.features.map { service.featureOffReason($0)?.detail }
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
