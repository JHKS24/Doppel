import AndroidRelayCore
import Combine
import Foundation

@MainActor final class DeviceCleanupInitialization: ObservableObject {
    enum State: Equatable { case idle, initializing, ready, failed }
    @Published private(set) var state: State = .idle
    @Published private(set) var missingOwners = DeviceRemovalCoordinator.requiredOwners
    private var attempt: Task<[DeviceRemovalCoordinator.Record], Error>?

    func configure(
        _ coordinator: DeviceRemovalCoordinator,
        register: @escaping @MainActor (Set<V2CleanupOwner>) async throws -> Void
    ) async throws -> [DeviceRemovalCoordinator.Record] {
        if let attempt { return try await attempt.value }
        if state == .ready { return try await coordinator.snapshot() }
        state = .initializing
        let task = Task {
            _ = try await coordinator.snapshot()
            try await register(coordinator.missingOwners)
            let missing = await coordinator.missingOwners
            guard missing.isEmpty else { throw V2Error.invalid }
            return try await coordinator.snapshot()
        }
        attempt = task
        defer { attempt = nil }
        do {
            let records = try await task.value
            missingOwners = await coordinator.missingOwners
            state = .ready
            return records
        } catch {
            missingOwners = await coordinator.missingOwners
            state = .failed
            throw error
        }
    }
}
