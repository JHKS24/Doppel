import AndroidRelayCore
import Foundation

@MainActor final class SetupReadiness: ObservableObject {
    enum Failure: Equatable { case timedOut, changedDevice, cancelled }
    enum State: Equatable { case idle, registered, connecting, ready, waiting(Failure) }
    @Published private(set) var state = State.idle
    @Published private(set) var permissions: ProductStatus?
    private var generation = UUID()
    func reset() {
        generation = UUID()
        state = .idle
        permissions = nil
    }
    func wait(
        device: String, currentDevice: @escaping @MainActor @Sendable () -> String?,
        read: @escaping @MainActor @Sendable () async throws -> ProductStatus,
        attempts: Int = 15, interval: Duration = .seconds(1), timeout: Duration = .seconds(45)
    ) async -> Bool {
        let token = UUID()
        generation = token
        let deadline = ContinuousClock.now + timeout
        state = .registered
        permissions = nil
        state = .connecting
        for _ in 0..<attempts {
            guard token == generation else { return false }
            guard !Task.isCancelled else {
                state = .waiting(.cancelled)
                return false
            }
            guard currentDevice() == device else {
                state = .waiting(.changedDevice)
                return false
            }
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { break }
            if let status = try? await withOperationDeadline(timeout: remaining, operation: { try await read() }) {
                guard token == generation else { return false }
                guard !Task.isCancelled else {
                    state = .waiting(.cancelled)
                    return false
                }
                guard currentDevice() == device else {
                    state = .waiting(.changedDevice)
                    return false
                }
                if status.deviceID == device, status.connected {
                    permissions = status
                    state = .ready
                    return true
                }
            }
            do {
                try await Task.sleep(for: min(interval, max(.zero, ContinuousClock.now.duration(to: deadline))))
            } catch {
                if token == generation { state = .waiting(.cancelled) }
                return false
            }
        }
        guard token == generation else { return false }
        state = .waiting(.timedOut)
        return false
    }
}
