import AndroidRelayCore
import Combine
import Foundation

@MainActor final class NotificationPreferenceModel: ObservableObject {
    @Published private(set) var apps: [NotificationSource] = []
    @Published private(set) var matchCount = 0
    @Published private(set) var isLoading = false
    @Published private(set) var sensitiveNotificationAccess: SensitiveNotificationAccess = .unavailable
    @Published private(set) var isUpdatingSensitiveNotificationAccess = false
    @Published private(set) var sensitiveNotificationError: Error?
    private let service: ProductService
    private var sensitiveNotificationSubscription: AnyCancellable?
    private var sensitiveNotificationIdentityEpoch = -1
    private var sensitiveNotificationSerial: String?
    private var sensitiveNotificationRefreshPending = false
    private var matches: [NotificationSource] = []
    private var input: NotificationPreferenceInput?
    private var search = ""
    private var visibleLimit = 50
    private var isActive = false
    private var subscription: AnyCancellable?
    private let builder = NotificationPreferenceBuilder()
    private lazy var worker = makeWorker()
    private func makeWorker() -> LatestSnapshotWorker<NotificationPreferenceRequest, [NotificationSource]> {
        let builder = self.builder
        return LatestSnapshotWorker(
            compute: { request in try await builder.build(request) },
            apply: { [weak self] rows in
                guard let self else { return }
                matches = rows
                isLoading = false
                publish()
            })
    }

    init(collection: ProductCollections, preferences: ProductPreferences, service: ProductService) {
        self.service = service
        subscription = Publishers.CombineLatest4(
            preferences.$policy, collection.$applications,
            collection.$notificationSources, collection.$deliveryPolicy
        )
        .map { policy, applications, sources, delivery in
            NotificationPreferenceInput(
                names: policy.macNotificationAppNames, applications: applications,
                sources: sources, packages: Set(policy.macNotificationOverrides.keys).union(delivery.mutedPackageNames),
                deviceID: collection.notificationDeviceID)
        }
        .removeDuplicates()
        .sink { [weak self] input in
            guard let self else { return }
            if let previous = self.input, previous.deviceID != input.deviceID {
                worker.cancel()
                matches = []
                apps = []
                matchCount = 0
                visibleLimit = 50
            }
            self.input = input
            rebuild()
        }
        sensitiveNotificationSubscription = Publishers.CombineLatest4(
            service.connection.$devices,
            service.connection.$selectedDeviceID, service.connection.$devicesAreStale, service.$identityEpoch
        )
        .dropFirst()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _, _ in
            guard let self else { return }
            let serial = service.connection.devicesAreStale ? nil : service.connection.adbSnapshot?.device.serial
            guard sensitiveNotificationIdentityEpoch != service.identityEpoch || sensitiveNotificationSerial != serial
            else { return }
            sensitiveNotificationIdentityEpoch = service.identityEpoch
            sensitiveNotificationSerial = serial
            sensitiveNotificationAccess = .unavailable
            sensitiveNotificationError = nil
            if isActive { Task { await self.refreshSensitiveNotificationAccess() } }
        }
    }

    func setActive(_ value: Bool) {
        guard value != isActive else { return }
        isActive = value
        if value {
            rebuild()
            Task { await refreshSensitiveNotificationAccess() }
        } else {
            worker.cancel()
            isLoading = false
        }
    }
    func refreshSensitiveNotificationAccess() async {
        await updateSensitiveNotificationAccess(allow: false)
    }
    func allowSensitiveNotifications() async {
        await updateSensitiveNotificationAccess(allow: true)
    }
    private func updateSensitiveNotificationAccess(allow: Bool) async {
        guard !isUpdatingSensitiveNotificationAccess else {
            if !allow { sensitiveNotificationRefreshPending = true }
            return
        }
        sensitiveNotificationIdentityEpoch = service.identityEpoch
        sensitiveNotificationSerial =
            service.connection.devicesAreStale ? nil : service.connection.adbSnapshot?.device.serial
        isUpdatingSensitiveNotificationAccess = true
        sensitiveNotificationError = nil
        defer {
            isUpdatingSensitiveNotificationAccess = false
            if sensitiveNotificationRefreshPending {
                sensitiveNotificationRefreshPending = false
                Task { await refreshSensitiveNotificationAccess() }
            }
        }
        do { sensitiveNotificationAccess = try await service.sensitiveNotificationAccess(allow: allow) } catch {
            sensitiveNotificationAccess = .unavailable
            sensitiveNotificationError = error
        }
    }
    func setSearch(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard search != value else { return }
        search = value
        visibleLimit = 50
        rebuild()
    }
    func showMore() {
        visibleLimit += 50
        publish()
    }
    private func rebuild() {
        guard isActive, let input else { return }
        isLoading = true
        worker.submit(.init(input: input, search: search))
    }
    private func publish() {
        let next = Array(matches.prefix(visibleLimit))
        if apps != next { apps = next }
        if matchCount != matches.count { matchCount = matches.count }
    }
}
