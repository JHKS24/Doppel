import AndroidRelayCore
import Combine
import Foundation

@MainActor final class MacOperationalStatusProducer: ObservableObject {
    @Published var enabled: Bool { didSet { defaults?.set(enabled, forKey: Self.preference) } }
    static let preference = "macOwnStatusNotificationsEnabled"
    private let defaults: UserDefaults?
    private let producer: RelayUserNotifications
    private let now: () -> TimeInterval
    private var policy = MacOperationalNotificationPolicy()
    private var subscriptions: Set<AnyCancellable> = []
    private(set) var publishing = false
    init(
        producer: RelayUserNotifications, defaults: UserDefaults? = nil,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.producer = producer
        self.defaults = defaults
        self.now = now
        enabled = defaults?.bool(forKey: Self.preference) ?? false
    }
    func attach(
        connection: AnyPublisher<ConnectionPhase, Never>, errors: AnyPublisher<Bool, Never>,
        transfers: AnyPublisher<[FileTransferWork], Never>
    ) {
        subscriptions.removeAll()
        connection.removeDuplicates().sink { [weak self] phase in
            guard let self else { return }
            if let event = policy.connection(phase) { submit(event) }
        }.store(in: &subscriptions)
        errors.removeDuplicates().sink { [weak self] present in
            guard let self else { return }
            if let event = policy.error(present) { submit(event) }
        }.store(in: &subscriptions)
        transfers.sink { [weak self] rows in
            guard let self else { return }
            for event in policy.transfers(rows) { submit(event) }
        }.store(in: &subscriptions)
    }
    private func submit(_ event: MacOperationalNotificationEvent) {
        guard enabled, !publishing, policy.admit(event, now: now()) else { return }
        publishing = true
        Task { [weak self] in
            guard let self else { return }
            defer { publishing = false }
            guard enabled else { return }
            await producer.postStatus(
                title: L10n.render("\(RelayIdentity.current.name) 상태"), body: event.body,
                audible: false, mayRequestPermission: false, statusID: event.notificationID)
        }
    }
}
