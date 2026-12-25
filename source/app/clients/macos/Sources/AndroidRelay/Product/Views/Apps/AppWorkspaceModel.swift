import AndroidRelayCore
import Combine
import Foundation

struct AppAccessSnapshot: Equatable {
    var deviceID: String?
    var isConnected = false
    var canBrowse = false
    var viewOnly = false
    var canLaunch: Bool { canBrowse && !viewOnly }

    @MainActor init(_ service: ProductService) {
        self.init(
            status: service.status, phase: service.phase, policy: service.preferences.policy,
            selectedDeviceID: service.mainDeviceID)
        viewOnly = service.viewOnlyProjection
    }

    init(
        status: ProductStatus? = nil, phase: ConnectionPhase = .searching,
        policy: ProductPolicy = ProductPolicy(), selectedDeviceID: String? = nil
    ) {
        deviceID = selectedDeviceID
        isConnected =
            policy.connectionPermitted && phase == .connected && status != nil
            && status?.deviceID == selectedDeviceID
        canBrowse =
            isConnected && policy.permits(.screen)
            && status?.policy[ProductFeature.screen.rawValue] == true
    }
}

enum AppWorkspaceState: Equatable {
    case disconnected, permission, loading, failed, empty, noFavorites, noResults, content

    static func resolve(
        access: AppAccessSnapshot, hasItems: Bool, isLoading: Bool,
        failed: Bool, query: String, favoritesOnly: Bool, hasInventory: Bool = false
    ) -> Self {
        if !access.isConnected && !hasItems && !hasInventory { return .disconnected }
        if access.isConnected && !access.canBrowse { return .permission }
        if hasItems { return .content }
        if isLoading { return .loading }
        if failed { return .failed }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noResults }
        return favoritesOnly ? .noFavorites : .empty
    }
}

struct AppLaunchState: Equatable {
    private(set) var feedback: [String: AppLaunchFeedback] = [:]
    private(set) var now = Date()

    mutating func begin(_ package: String, at date: Date = Date()) {
        feedback[package] = AppLaunchFeedback()
        feedback[package]?.update(.opening, at: date)
        now = date
    }

    mutating func reconcile(_ states: [String: String], at date: Date = Date()) {
        reconcile(Set(feedback.keys).union(states.keys), at: date) { AppLaunchPresentation.phase(for: states[$0]) }
    }

    mutating func reconcile(
        packageStates states: [String: AndroidAppWindowLauncher.PackageState], at date: Date = Date()
    ) {
        reconcile(Set(feedback.keys).union(states.keys), at: date) { AppLaunchPresentation.phase(of: states[$0]) }
    }

    private mutating func reconcile(_ packages: Set<String>, at date: Date, phase: (String) -> AppLaunchPhase) {
        now = date
        for package in packages {
            let phase = phase(package)
            if phase == .idle, feedback[package]?.showsError(at: date) == true { continue }
            feedback[package, default: AppLaunchFeedback()].update(phase, at: date)
            if phase == .idle { feedback.removeValue(forKey: package) }
        }
    }

    mutating func fail(_ package: String, at date: Date = Date()) {
        now = date
        feedback[package, default: AppLaunchFeedback()].update(.failed, at: date)
    }

    mutating func settle(_ package: String, at date: Date = Date()) {
        now = date
        if feedback[package]?.phase == .opening { feedback.removeValue(forKey: package) }
    }

    mutating func expire(at date: Date) { now = date }
    var nextExpiry: Date? { feedback.values.compactMap(\.errorExpiresAt).filter { $0 > now }.min() }
    func showsError(_ package: String) -> Bool { feedback[package]?.showsError(at: now) == true }
}

struct AppLaunchAttemptTracker: Equatable {
    struct Pending: Equatable {
        let id: UUID
        let deviceID: String
        let package: String
    }
    enum Result: Equatable {
        case opened(package: String, deviceID: String)
        case failed(package: String)
        case superseded(package: String)
    }
    private(set) var pendingByPackage: [String: Pending] = [:]
    private var lastTracked: String?
    var pending: Pending? { lastTracked.flatMap { pendingByPackage[$0] } }

    mutating func track(
        _ attempts: [ApplicationLaunchAttempts.Attempt], before: Set<UUID>,
        deviceID: String?, package: String
    ) {
        lastTracked = package
        pendingByPackage[package] = attempts.last {
            !before.contains($0.id) && $0.deviceID == deviceID && $0.package == package && $0.state == .pending
        }.map { Pending(id: $0.id, deviceID: $0.deviceID, package: $0.package) }
    }

    mutating func reconcile(_ attempts: [ApplicationLaunchAttempts.Attempt]) -> [Result] {
        var results: [Result] = []
        for package in pendingByPackage.keys.sorted() {
            guard let tracked = pendingByPackage[package], let result = Self.outcome(tracked, attempts) else {
                continue
            }
            pendingByPackage[package] = nil
            results.append(result)
        }
        return results
    }

    private static func outcome(_ tracked: Pending, _ attempts: [ApplicationLaunchAttempts.Attempt]) -> Result? {
        guard let attempt = attempts.first(where: { $0.id == tracked.id }) else {
            return .superseded(package: tracked.package)
        }
        switch attempt.state {
        case .pending: return nil
        case .acknowledged:
            return attempt.deviceID == tracked.deviceID && attempt.package == tracked.package
                ? .opened(package: tracked.package, deviceID: tracked.deviceID) : .superseded(package: tracked.package)
        case .failed: return .failed(package: tracked.package)
        case .superseded: return .superseded(package: tracked.package)
        }
    }

    mutating func cancel() {
        pendingByPackage = [:]
        lastTracked = nil
    }
}

enum AppRefreshResult: Equatable {
    case updated, failedEmpty, failedKeepingList
    static func resolve(_ result: ProductCollections.ApplicationRefreshResult, hasItems: Bool) -> Self {
        switch result {
        case .updated, .reused: .updated
        case .failed, .unavailable: hasItems ? .failedKeepingList : .failedEmpty
        }
    }
}

@MainActor final class AppWorkspaceModel: ObservableObject {
    @Published private(set) var projection = AppListProjection()
    @Published private(set) var access = AppAccessSnapshot()
    @Published private(set) var favorites = Set<String>()
    @Published private(set) var launches = AppLaunchState()
    @Published private(set) var isRefreshing = false
    @Published private(set) var isIndexing = false
    @Published private(set) var loadFailed = false
    @Published private(set) var refreshFailed = false
    @Published private(set) var developer = false
    private var recentData = Data()
    @Published var selected: String?

    let collection: ProductCollections
    private let service: ProductService
    private let windows: AndroidAppWindowLauncher
    private let mirror: MirroringController
    private let launchAttempts: ApplicationLaunchAttempts
    private var launchTracker = AppLaunchAttemptTracker()
    private var subscriptions = Set<AnyCancellable>()
    private var index = AppSearchIndex()
    private var applications: [AndroidApplication] = []
    private var lastReadRevision: UInt64 = 0
    private var history = RecentAppHistory()
    private var storedFavorites: String?
    private var query = ""
    private var favoritesOnly = false
    private var language = L10n.language
    private var indexTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var generation = UUID()
    private var active = false
    private var indexIsCurrent = true

    init(root: ProductRoot) {
        collection = root.collections
        service = root.service
        windows = root.appWindows
        mirror = root.mirror
        launchAttempts = root.applicationLaunchAttempts
        access = AppAccessSnapshot(
            status: root.service.status, phase: root.service.phase,
            policy: root.preferences.policy, selectedDeviceID: root.service.mainDeviceID)
        access.viewOnly = mirror.options.viewOnlyProjection
    }

    var selectedApp: AndroidApplication? { projection.app(selected) }
    var state: AppWorkspaceState {
        .resolve(
            access: access, hasItems: !projection.items.isEmpty, isLoading: isRefreshing || isIndexing,
            failed: loadFailed, query: query, favoritesOnly: favoritesOnly, hasInventory: !applications.isEmpty)
    }

    func activate() {
        guard !active else { return }
        active = true
        collection.$applicationReadRevision.sink { [weak self] revision in
            guard let self, lastReadRevision != revision else { return }
            lastReadRevision = revision
            if loadFailed { loadFailed = false }
            if refreshFailed { refreshFailed = false }
        }.store(in: &subscriptions)
        collection.$applications.sink { [weak self] apps in
            guard let self else { return }
            if !access.isConnected, apps.isEmpty, !applications.isEmpty { return }
            replaceApplications(apps)
        }.store(in: &subscriptions)
        collection.applicationAccess.combineLatest(mirror.$options.map(\.viewOnlyProjection).removeDuplicates())
            .sink { [weak self] value, viewOnly in
                var next = value
                next.viewOnly = viewOnly
                self?.updateAccess(next)
            }.store(in: &subscriptions)
        service.preferences.$policy.map(\.developer).removeDuplicates()
            .sink { [weak self] value in self?.developer = value }.store(in: &subscriptions)
        launches.reconcile(packageStates: windows.packageStates, at: .distantPast)
        windows.$packageStates.removeDuplicates().sink { [weak self] states in self?.updateLaunches(states) }
            .store(in: &subscriptions)
        launchAttempts.$attempts.sink { [weak self] attempts in self?.updateAttempts(attempts) }
            .store(in: &subscriptions)
        launches.expire(at: Date())
        refresh()
    }

    func deactivate() {
        active = false
        subscriptions.removeAll()
        generation = UUID()
        indexTask?.cancel()
        indexTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
        isIndexing = false
    }

    func configure(favorites raw: String, recent: Data, query: String, favoritesOnly: Bool, language: AppLanguage) {
        var changed = false
        if storedFavorites != raw {
            storedFavorites = raw
            favorites = Set(raw.split(separator: "|").map(String.init))
            changed = true
        }
        if recentData != recent {
            recentData = recent
            history = (try? JSONDecoder().decode(RecentAppHistory.self, from: recent)) ?? RecentAppHistory()
            changed = true
        }
        if self.query != query || self.favoritesOnly != favoritesOnly {
            self.query = query
            self.favoritesOnly = favoritesOnly
            changed = true
        }
        if self.language != language {
            self.language = language
            rebuildIndex()
        } else if changed {
            project()
        }
    }

    func refresh(force: Bool = false) {
        guard active, access.canBrowse, !isRefreshing else { return }
        isRefreshing = true
        loadFailed = false
        refreshFailed = false
        let token = generation
        refreshTask = Task { [weak self] in
            guard let self else { return }
            let result = await ContentDownloadExecution.$userInitiated.withValue(force) {
                await collection.refreshApplications(force: force)
            }
            guard !Task.isCancelled, token == generation, active else { return }
            isRefreshing = false
            switch AppRefreshResult.resolve(result, hasItems: !applications.isEmpty) {
            case .updated: break
            case .failedEmpty: loadFailed = true
            case .failedKeepingList: refreshFailed = true
            }
            refreshTask = nil
        }
    }

    func beginLaunch(_ app: AndroidApplication) {
        guard access.canLaunch else { return }
        selected = app.id
        launches.begin(app.packageName)
    }

    func trackLaunch(of app: AndroidApplication, since before: Set<UUID>) {
        launchTracker.track(
            launchAttempts.attempts, before: before, deviceID: access.deviceID, package: app.packageName)
        if launchTracker.pending == nil { launches.settle(app.packageName) }
        updateAttempts(launchAttempts.attempts)
    }

    func expireErrors() { launches.expire(at: Date()) }

    private func updateAccess(_ next: AppAccessSnapshot) {
        let changedDevice = access.deviceID != next.deviceID
        let wasBrowsable = access.canBrowse
        access = next
        if changedDevice {
            generation = UUID()
            refreshTask?.cancel()
            refreshTask = nil
            isRefreshing = false
            indexTask?.cancel()
            indexTask = nil
            isIndexing = false
            selected = nil
            launches = AppLaunchState()
            loadFailed = false
            refreshFailed = false
            launchTracker.cancel()
            applications = []
            index = AppSearchIndex(locale: language.locale)
            project()
            if next.isConnected { replaceApplications(collection.applications) }
        }
        if !next.canBrowse {
            refreshTask?.cancel()
            refreshTask = nil
            isRefreshing = false
            refreshFailed = false
            selected = nil
        } else if !wasBrowsable || changedDevice {
            refresh()
        }
    }

    private func replaceApplications(_ next: [AndroidApplication]) {
        guard applications != next || (!indexIsCurrent && indexTask == nil) else { return }
        applications = next
        rebuildIndex()
    }

    private func rebuildIndex() {
        indexTask?.cancel()
        indexIsCurrent = false
        let apps = applications
        let locale = language.locale
        let token = generation
        isIndexing = true
        let work = Task.detached(priority: .userInitiated) { AppSearchIndex(apps, locale: locale) }
        indexTask = Task { [weak self] in
            let next = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, !Task.isCancelled, generation == token else { return }
            index = next
            indexIsCurrent = true
            isIndexing = false
            indexTask = nil
            project()
        }
    }

    private func project() {
        let items = index.matching(query, favorites: favorites, favoritesOnly: favoritesOnly)
        let next = AppListProjection(items: items, recentPackages: history.packages(for: access.deviceID ?? ""))
        if projection != next { projection = next }
        if projection.app(selected) == nil { selected = nil }
    }

    private func updateLaunches(_ states: [String: AndroidAppWindowLauncher.PackageState]) {
        launches.reconcile(packageStates: states)
    }

    private func updateAttempts(_ attempts: [ApplicationLaunchAttempts.Attempt]) {
        for result in launchTracker.reconcile(attempts) {
            switch result {
            case .opened(let package, _): launches.settle(package)
            case .failed(let package): launches.fail(package)
            case .superseded(let package): launches.settle(package)
            }
        }
    }
}
