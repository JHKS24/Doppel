import AndroidRelayCore
import Combine
import Foundation

@MainActor final class NotificationPreferenceModel: ObservableObject {
    @Published private(set) var apps: [NotificationSource] = []
    @Published private(set) var matchCount = 0
    @Published private(set) var isLoading = true
    @Published private(set) var destinationIDs = Set<String>()
    @Published private(set) var onlyRowIDs = Set<String>()
    @Published private var inventoryDevice: String?
    @Published private(set) var inventoryFailed = false
    var waitingForApps: Bool {
        !isActive || isLoading || (input?.applications.isEmpty == true && inventoryDevice != browsableDevice)
    }
    @Published private(set) var browsableDevice: String?
    let codes: SensitiveCodesAccess
    private var matches: [NotificationSource] = []
    private var input: NotificationPreferenceInput?
    private var search = ""
    private var visibleLimit = 50
    private var isActive = false
    private var subscription: AnyCancellable?
    private let builder = NotificationPreferenceBuilder()
    private lazy var worker = makeWorker()
    private func makeWorker() -> LatestSnapshotWorker<
        NotificationPreferenceRequest, NotificationPreferenceBuilder.Result
    > {
        let builder = self.builder
        return LatestSnapshotWorker(
            compute: { request in try await builder.build(request) },
            apply: { [weak self] rows in
                guard let self else { return }
                if destinationIDs != rows.destinationIDs { destinationIDs = rows.destinationIDs }
                if onlyRowIDs != rows.onlyRowIDs { onlyRowIDs = rows.onlyRowIDs }
                matches = rows.matches
                publish()
                isLoading = false
            })
    }

    init(collection: ProductCollections, preferences: ProductPreferences, codes: SensitiveCodesAccess) {
        self.codes = codes
        collection.applicationAccess.map { $0.canBrowse ? $0.deviceID : nil }
            .removeDuplicates().assign(to: &$browsableDevice)
        subscription = Publishers.CombineLatest4(
            preferences.$policy, collection.$applications,
            collection.$notificationSources, collection.$deliveryPolicy
        )
        .combineLatest(collection.notificationCustomizations.$revision)
        .map { values, _ in
            let (policy, applications, sources, delivery) = values
            return NotificationPreferenceInput(
                names: policy.macNotificationAppNames, applications: applications,
                sources: sources, packages: Set(policy.macNotificationOverrides.keys).union(delivery.mutedPackageNames),
                deviceID: collection.notificationDeviceID,
                displayNames: Dictionary(
                    sources.compactMap { source in
                        collection.customization(for: source).displayName.map { (source.id, $0) }
                    }, uniquingKeysWith: { first, _ in first }))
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
    func loadInventory(_ collection: ProductCollections) async {
        guard let device = browsableDevice else {
            inventoryDevice = nil
            return
        }
        inventoryFailed = false
        guard collection.applications.isEmpty else {
            inventoryDevice = device
            return
        }
        inventoryDevice = nil
        let result = await collection.refreshApplications(loadIcons: false)
        if !Task.isCancelled, device == browsableDevice {
            inventoryDevice = device
            inventoryFailed = result == .failed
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
