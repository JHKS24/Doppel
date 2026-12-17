import AndroidRelayCore
import Combine
import Foundation

@MainActor protocol CallMonitoringEventSource: AnyObject {
    var callMonitoringEvents: AnyPublisher<Void, Never> { get }
}

extension ProductService: CallMonitoringEventSource {
    var callMonitoringEvents: AnyPublisher<Void, Never> {
        Publishers.MergeMany(
            $status.map { _ in () }.eraseToAnyPublisher(),
            $activeTransport.map { _ in () }.eraseToAnyPublisher(),
            $phase.map { _ in () }.eraseToAnyPublisher(),
            preferences.$policy.map { _ in () }.eraseToAnyPublisher()
        ).eraseToAnyPublisher()
    }
}

enum CallTiming {
    static let observationInterval: Duration = .seconds(1)
    static let actionSettleInterval: Duration = .milliseconds(400)
    static let answerObservationLimit = 10
    static let outgoingIdentityLifetime: TimeInterval = 30
}

enum CallPollingPolicy {
    static func enabled(
        status: ProductStatus?, transport: ProductConnectionMode,
        connected: Bool, policy: ProductPolicy
    ) -> Bool {
        guard transport == .local, connected, policy.connectionPermitted, policy.permits(.calls),
            status?.connected == true, status?.policy["calls"] == true
        else { return false }
        let reduced = RelayPowerPolicy(
            isInteractive: status?.isInteractive,
            isMetered: status?.isMetered, isCharging: status?.isCharging
        ).reducedActivity
        let supportsLightCallState = (status?.appVersionCode ?? 0) >= 66
        return supportsLightCallState || !reduced
    }
}

@MainActor final class CallStatePoller {
    private var enabled = false
    private var changes: AsyncStream<Bool>.Continuation?
    private(set) var isRunning = false
    private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        changes?.yield(value)
    }

    func run(poll: @escaping @MainActor () async -> Void) async {
        guard !isRunning, !Task.isCancelled else { return }
        isRunning = true
        let (events, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changes = continuation
        continuation.yield(enabled)
        var worker: Task<Void, Never>?
        defer {
            worker?.cancel()
            continuation.finish()
            changes = nil
            isRunning = false
        }
        for await enabled in events {
            worker?.cancel()
            worker = nil
            guard enabled, !Task.isCancelled else { continue }
            worker = Task { [sleep] in
                while !Task.isCancelled {
                    await poll()
                    do { try await sleep(CallTiming.observationInterval) } catch { return }
                }
            }
        }
    }
}
