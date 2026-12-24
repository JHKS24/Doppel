import AndroidRelayCore
import Combine
import Foundation

@MainActor protocol CallMonitoringEventSource: AnyObject {
    var callMonitoringEvents: AnyPublisher<Void, Never> { get }
    var announcesCalls: Bool { get }
}

extension ProductService: CallMonitoringEventSource {
    var announcesCalls: Bool {
        status?.callsAnnounced == true && session?.channel.negotiatedCapabilities.contains("sequencedSnapshots") == true
    }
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
    static let announcedIdleInterval: Duration = .seconds(15)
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
            status?.connected == true, status?.policy["calls"] == true, status?.callCapabilities?.observe != false
        else { return false }
        let reduced = RelayPowerPolicy(
            isInteractive: status?.isInteractive,
            isMetered: status?.isMetered, isCharging: status?.isCharging
        ).reducedActivity
        let supportsLightCallState = (status?.appVersionCode ?? 0) >= 66
        return supportsLightCallState || !reduced
    }
    static func interval(announced: Bool, state: ProductCallState.State) -> Duration {
        announced && state == .idle ? CallTiming.announcedIdleInterval : CallTiming.observationInterval
    }
}

@MainActor final class CallStatePoller {
    private(set) var interval: Duration?
    private var changes: AsyncStream<Duration?>.Continuation?
    private(set) var isRunning = false
    private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func setInterval(_ value: Duration?) {
        guard interval != value else { return }
        interval = value
        changes?.yield(value)
    }

    func run(poll: @escaping @MainActor () async -> Void) async {
        guard !isRunning, !Task.isCancelled else { return }
        isRunning = true
        let (events, continuation) = AsyncStream<Duration?>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changes = continuation
        continuation.yield(interval)
        var worker: Task<Void, Never>?
        defer {
            worker?.cancel()
            continuation.finish()
            changes = nil
            isRunning = false
        }
        for await interval in events {
            worker?.cancel()
            worker = nil
            guard let interval, !Task.isCancelled else { continue }
            worker = Task { [sleep] in
                while !Task.isCancelled {
                    await poll()
                    do { try await sleep(interval) } catch { return }
                }
            }
        }
    }
}
