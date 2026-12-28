import AndroidRelayCore
import Foundation

@MainActor final class PreviewCleanupParticipant: V2DeviceCleanupParticipant {
    nonisolated let owner = V2CleanupOwner.previews
    private let cache: PreviewDiskCache
    private let defaults: UserDefaults
    private let notifications: ProductNotificationPolicyCoordinator?
    private let resolve: (String) -> String?
    private let stop: (String) async throws -> Void
    init(
        cache: PreviewDiskCache, defaults: UserDefaults = .standard,
        notifications: ProductNotificationPolicyCoordinator? = nil,
        resolve: @escaping (String) -> String?, stop: @escaping (String) async throws -> Void
    ) {
        self.defaults = defaults
        self.cache = cache
        self.notifications = notifications
        self.resolve = resolve
        self.stop = stop
    }
    func quiesce(_ request: V2CleanupRequest) async throws {
        guard let device = resolve(request.deviceNamespace) else { throw V2Error.invalid }
        await cache.quiesce(device: device)
        try await notifications?.quiesce(device: device)
        try await stop(device)
    }
    func removeDerivedData(_ request: V2CleanupRequest) async throws -> V2CleanupReceipt {
        guard let device = resolve(request.deviceNamespace) else { throw V2Error.invalid }
        try RecentAppHistory.remove(device: device, defaults: defaults)
        NotificationViewingState.remove(device: device, defaults: defaults)
        MMSAttachmentData.remove(device: device)
        let removed = try await notifications?.removeDerivedData(device: device) ?? 0
        return try await V2CleanupReceipt(
            generation: request.generation, owner: owner, result: .complete,
            removedCount: Int64(removed) + Int64(cache.remove(device: device)))
    }
}
