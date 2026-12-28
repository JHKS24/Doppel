import AndroidRelayCore
import Combine
import Foundation

enum StorageCachePolicy {
    static let bookmarkKey = "previewCacheLocationBookmark"
    static func limit(_ d: UserDefaults = .standard) -> Int {
        let value = d.object(forKey: "previewCacheLimitMiB") as? Int ?? 128
        return min(16384, max(16, value))
    }
    static func automatic(_ d: UserDefaults = .standard) -> Bool {
        d.object(forKey: "previewCacheAutomaticCleanup") as? Bool ?? true
    }
    static func days(_ d: UserDefaults = .standard) -> Int {
        let v = d.object(forKey: "previewCacheRetentionDays") as? Int ?? 7
        return [1, 7, 30, 90].contains(v) ? v : 7
    }
}
@MainActor final class StorageManagementController: ObservableObject {
    static let shared = StorageManagementController()
    @Published private(set) var snapshot: StorageUsageSnapshot?
    @Published private(set) var isBusy = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var usageFailure: String?
    private var scanTask: Task<StorageUsageSnapshot, Error>?
    private var scanRevision = 0
    private var refreshAfterScan = false
    private var sampledAt: TimeInterval?
    private let uptime: @Sendable () -> TimeInterval
    private let scanUsage: @Sendable (URL, [URL], URL) async throws -> StorageUsageSnapshot
    @Published private(set) var failure: String?
    @Published private(set) var limitMiB = StorageCachePolicy.limit()
    @Published private(set) var automaticCleanup = StorageCachePolicy.automatic()
    @Published private(set) var retentionDays = StorageCachePolicy.days()
    @Published private(set) var cachePath = PreviewDiskCache.defaultDirectory.path
    private let cache: PreviewDiskCache
    private let application: URL
    private let dataRoots: [URL]
    init(
        cache: PreviewDiskCache = .shared, application: URL = Bundle.main.bundleURL, dataRoots: [URL]? = nil,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        scanUsage: @escaping @Sendable (URL, [URL], URL) async throws -> StorageUsageSnapshot = { app, roots, cache in
            try await BackgroundWork.run {
                let start = ProcessInfo.processInfo.systemUptime
                defer {
                    RelayRuntimeMetrics.shared.record(
                        "settings.storageScanMs", maximum: (ProcessInfo.processInfo.systemUptime - start) * 1_000)
                }
                return try StorageUsageScanner.snapshot(application: app, dataRoots: roots, cache: cache)
            }
        }
    ) {
        self.cache = cache
        self.application = application
        self.uptime = uptime
        self.scanUsage = scanUsage
        self.dataRoots =
            dataRoots ?? [
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent(RelayIdentity.current.storageName),
                FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(
                    Bundle.main.bundleIdentifier ?? RelayIdentity.current.scoped("local.androidrelay.app")),
            ]
    }
    func refreshIfNeeded() async {
        if let sampledAt, snapshot != nil, usageFailure == nil {
            let age = uptime() - sampledAt
            if age >= 0 && age < 30 { return }
        }
        await refresh()
    }
    func refresh() async {
        guard !isBusy, !Task.isCancelled else { return }
        guard scanTask == nil else { return }
        refreshAfterScan = false
        isRefreshing = true
        usageFailure = nil
        let revision = scanRevision
        let cache = cache
        let app = application
        let roots = dataRoots
        let scanUsage = scanUsage
        let task = Task {
            try Task.checkCancellation()
            let directory = try await cache.currentDirectory()
            try Task.checkCancellation()
            if cachePath != directory.path { cachePath = directory.path }
            return try await scanUsage(app, roots, directory)
        }
        scanTask = task
        defer {
            scanTask = nil
            isRefreshing = false
            if refreshAfterScan && !isBusy {
                refreshAfterScan = false
                Task { [weak self] in await self?.refresh() }
            }
        }
        do {
            let next = try await task.value
            guard revision == scanRevision, !isBusy else { return }
            if snapshot != next { snapshot = next }
            sampledAt = uptime()
        } catch is CancellationError {
            return
        } catch {
            if revision == scanRevision {
                usageFailure = L10n.render("저장소 작업을 완료하지 못했어요")
            }
        }
    }
    private func invalidateUsage() {
        scanRevision += 1
        sampledAt = nil
        scanTask?.cancel()
    }
    private func refreshAfterChange() async {
        if scanTask != nil { refreshAfterScan = true } else { await refresh() }
    }
    func clearHistory(_ monitor: ResourceMonitorController) async {
        await monitor.clearHistory()
        invalidateUsage()
        await refreshAfterChange()
    }
    private func run(_ work: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        failure = nil
        invalidateUsage()
        do { try await work() } catch PreviewDiskCache.Failure.occupied {
            failure = L10n.render("이미 미리보기 캐시가 있어요. 다른 폴더를 선택해 주세요.")
        } catch { failure = L10n.render("저장소 작업을 완료하지 못했어요") }
        isBusy = false
        await refreshAfterChange()
    }
    private func configure(limit: Int, automatic: Bool, days: Int) async {
        await run {
            try await cache.configure(limitMiB: limit, automaticCleanup: automatic, retentionDays: days)
            UserDefaults.standard.set(limit, forKey: "previewCacheLimitMiB")
            UserDefaults.standard.set(automatic, forKey: "previewCacheAutomaticCleanup")
            UserDefaults.standard.set(days, forKey: "previewCacheRetentionDays")
            limitMiB = limit
            automaticCleanup = automatic
            retentionDays = days
        }
    }
    func setLimitMiB(_ value: Int) async {
        await configure(limit: value, automatic: automaticCleanup, days: retentionDays)
    }
    func setAutomaticCleanup(_ value: Bool) async {
        await configure(limit: limitMiB, automatic: value, days: retentionDays)
    }
    func setRetentionDays(_ value: Int) async {
        await configure(limit: limitMiB, automatic: automaticCleanup, days: value)
    }
    func cleanCache() async { await run { try await cache.clear() } }
    func relocateCache(to root: URL) async {
        await run {
            let acquired = root.startAccessingSecurityScopedResource()
            do {
                let bookmark = try root.bookmarkData(
                    options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
                let remaining = try await cache.relocate(
                    to: root.appendingPathComponent("\(RelayIdentity.current.storageName) Cache", isDirectory: true),
                    scope: acquired ? root : nil, bookmark: bookmark)
                if remaining > 0 { failure = L10n.render("이전 폴더에 미리보기 파일이 남았어요") }
            } catch {
                if acquired { root.stopAccessingSecurityScopedResource() }
                throw error
            }
        }
    }
    func resetCacheLocation() async {
        await run {
            if try await cache.resetLocation() > 0 { failure = L10n.render("이전 폴더에 미리보기 파일이 남았어요") }
        }
    }
}
