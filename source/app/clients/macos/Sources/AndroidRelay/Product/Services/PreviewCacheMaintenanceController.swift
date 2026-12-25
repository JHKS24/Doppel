import Combine
import Foundation

@MainActor final class PreviewCacheMaintenanceController: ObservableObject {
    @Published private(set) var failure: CleanupFailure?
    @Published private(set) var isRunning = false
    private let cache: PreviewDiskCache
    private var task: Task<Bool, Never>?
    init(cache: PreviewDiskCache = .shared) { self.cache = cache }

    @discardableResult func run() async -> Bool {
        if let task { return await task.value }
        isRunning = true
        failure = nil
        let work = Task { [cache] in
            do {
                try await cache.maintain()
                return true
            } catch {
                failure = .classify(error)
                return false
            }
        }
        task = work
        let completed = await work.value
        task = nil
        isRunning = false
        return completed
    }
}
