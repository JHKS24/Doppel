import Combine
import Foundation

@MainActor final class ADBRouteReadinessWaiter {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var observation: AnyCancellable?
    private var expiry: Task<Void, Never>?
    private var result: Bool?

    static func wait(_ states: AnyPublisher<Bool, Never>, timeout: Duration = .seconds(2)) async -> Bool {
        guard !Task.isCancelled else { return false }
        let waiter = ADBRouteReadinessWaiter()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter.start(states, timeout: timeout, continuation: $0) }
        } onCancel: {
            Task { @MainActor in waiter.finish(false) }
        }
    }
    private func start(
        _ states: AnyPublisher<Bool, Never>, timeout: Duration,
        continuation: CheckedContinuation<Bool, Never>
    ) {
        if let result {
            continuation.resume(returning: result)
            return
        }
        self.continuation = continuation
        observation = states.sink { [weak self] ready in if ready { self?.finish(true) } }
        guard result == nil else {
            observation = nil
            return
        }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finish(false)
        }
    }
    private func finish(_ value: Bool) {
        guard result == nil else { return }
        result = value
        observation = nil
        expiry?.cancel()
        expiry = nil
        let pending = continuation
        continuation = nil
        pending?.resume(returning: value)
    }
}
