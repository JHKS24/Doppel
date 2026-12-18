import AndroidRelayCore
import Combine
import Foundation

@MainActor final class NotificationPreferenceModel: ObservableObject {
    @Published private(set) var apps: [NotificationSource] = []
    @Published private(set) var matchCount = 0
    @Published private(set) var isLoading = false
    let codes: SensitiveCodesAccess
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

    init(collection: ProductCollections, preferences: ProductPreferences, codes: SensitiveCodesAccess) {
        self.codes = codes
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
    }

    func setActive(_ value: Bool) {
        guard value != isActive else { return }
        isActive = value
        if value {
            rebuild()
        } else {
            worker.cancel()
            isLoading = false
        }
        codes.watch(value)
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
