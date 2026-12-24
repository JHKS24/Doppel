import AndroidRelayCore
import Foundation

@MainActor final class MobileScreenSessionOwner {
    enum PathState: Equatable {
        enum Failure: String { case directUnavailable, bootstrap, disconnected }
        case idle, connecting(attempt: Int, relay: Bool), ready(relay: Bool)
        case directFailed(reason: Failure, attempts: Int, relayAvailable: Bool)
        case relayFailed(reason: Failure, attempts: Int), gatewayRejected(V2ErrorCode)
    }
    struct PathFailure: Equatable {
        let reason: PathState.Failure
        let gatewayError: GatewayError?
        let attempts: Int
        let relay: Bool
        var reportedCode: V2ErrorCode? = nil
        var rejectionCode: V2ErrorCode? { if case .rejected(let code) = gatewayError { code } else { reportedCode } }
        var relayCanHelp: Bool {
            switch gatewayError {
            case .rejected, .wrongRoute, .sequence, .unsupportedProfile: false
            default: true
            }
        }
        var isTransient: Bool {
            switch gatewayError {
            case .rejected(let code): return [.busy, .unavailable, .shell_bootstrap_required, .expired].contains(code)
            case .wrongRoute, .sequence, .unsupportedProfile: return false
            default: return true
            }
        }
    }
    struct BorrowedBootstrap {
        let bridge: RelayADBTunnel?
        let endpoint: NetworkEndpoint?
        let selectedDeviceID: String?
    }
    private(set) var session: ScreenStreamSession?
    private(set) var generation = UUID()
    private(set) var bridge: RelayADBTunnel?
    private(set) var restore: (endpoint: NetworkEndpoint, selectedDeviceID: String?)?
    private(set) var state: PathState = .idle
    private(set) var failure: PathFailure?
    private(set) var problem: String?
    private var directAttempts: [String: Int] = [:]
    private var relayAttempts: [String: Int] = [:]
    private var failures: [String: PathFailure] = [:]
    private var refusal: PathFailure?
    private var authenticatedRoute: (network: String, routeID: String)?
    private var recovery = ScreenStreamRecovery()
    private var readyNetwork: String?
    private var retryWake: Task<Void, Never>?
    var now: () -> TimeInterval
    private let sleep: @MainActor (TimeInterval) async throws -> Void
    var changed: (() -> Void)?
    init(
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.now = now
        self.sleep = sleep
    }
    var delay: TimeInterval { recovery.delay(now: now()) }
    func attempts(network: String, relay: Bool) -> Int { (relay ? relayAttempts : directAttempts)[network] ?? 0 }
    func failure(network: String) -> PathFailure? { refusal ?? failures[network] }
    func selectNetwork(_ network: String) {
        failure = refusal ?? failures[network]
        changed?()
    }
    func setProblem(_ problem: String?) {
        self.problem = problem
        changed?()
    }
    func cancelRetry() {
        retryWake?.cancel()
        retryWake = nil
    }
    func resetCounters(network: String) {
        directAttempts[network] = 0
        relayAttempts[network] = 0
    }
    @discardableResult func authenticated(network: String, routeID: String) -> Bool {
        guard authenticatedRoute?.network != network || authenticatedRoute?.routeID != routeID else { return false }
        authenticatedRoute = (network, routeID)
        guard refusal == nil, failures[network]?.isTransient != false else { return false }
        cancelRetry()
        recovery.reset()
        resetCounters(network: network)
        failures[network] = nil
        failure = nil
        problem = nil
        if session?.ownsLiveGatewayResource != true { state = .idle }
        changed?()
        return true
    }
    private var authorization: (session: String, allowed: Bool, capabilities: Set<String>)?
    @discardableResult func observeAuthorization(sessionID: String, screenAllowed: Bool, capabilities: Set<String>)
        -> Bool
    {
        let previous = authorization
        authorization = (sessionID, screenAllowed, capabilities)
        guard let previous, let refusal, let code = refusal.rejectionCode else { return false }
        let newSession = previous.session != sessionID
        let relevant: Bool
        switch code {
        case .permission: relevant = screenAllowed && (newSession || !previous.allowed)
        case .invalid: relevant = refusal.gatewayError == .sequence && newSession
        case .capability_required, .unsupported_operation, .unsupported_version, .update_phone:
            relevant = newSession || previous.capabilities != capabilities
        default: relevant = newSession
        }
        guard relevant else { return false }
        self.refusal = nil
        failures = failures.filter { $0.value != refusal }
        directAttempts = [:]
        relayAttempts = [:]
        cancelRetry()
        recovery.reset()
        failure = nil
        problem = nil
        if session?.ownsLiveGatewayResource != true { state = .idle }
        changed?()
        return true
    }
    func resetAttempts(network: String? = nil) {
        refusal = nil
        cancelRetry()
        recovery.reset()
        generation = UUID()
        if let network {
            directAttempts[network] = 0
            relayAttempts[network] = 0
            failures[network] = nil
        } else {
            directAttempts.removeAll()
            relayAttempts.removeAll()
            failures.removeAll()
        }
        failure = nil
        problem = nil
        state = .idle
        changed?()
    }
    @discardableResult func beginPrimary() -> UUID {
        generation = UUID()
        session?.stop()
        session = nil
        return generation
    }
    @discardableResult func adopt(_ session: ScreenStreamSession, generation: UUID) -> Bool {
        guard self.generation == generation else {
            session.stop()
            return false
        }
        if self.session !== session { self.session?.stop() }
        self.session = session
        return true
    }
    func discard(generation: UUID) {
        guard self.generation == generation else { return }
        session = nil
    }
    func borrow(_ bridge: RelayADBTunnel) { self.bridge = bridge }
    func remember(endpoint: NetworkEndpoint, selectedDeviceID: String?) {
        if restore == nil { restore = (endpoint, selectedDeviceID) }
    }
    @discardableResult func retire(ifGeneration: UUID? = nil) -> BorrowedBootstrap? {
        guard ifGeneration == nil || ifGeneration == generation else { return nil }
        generation = UUID()
        cancelRetry()
        session?.stop()
        session = nil
        state = .idle
        let detached = BorrowedBootstrap(
            bridge: bridge, endpoint: restore?.endpoint, selectedDeviceID: restore?.selectedDeviceID)
        bridge = nil
        restore = nil
        changed?()
        return detached
    }
    func connecting(attempt: Int, relay: Bool) {
        state = .connecting(attempt: attempt, relay: relay)
        changed?()
    }
    func ready(network: String, relay: Bool? = nil) {
        problem = nil
        recovery.ready(now: now())
        readyNetwork = network
        if let relay {
            state = .ready(relay: relay)
            failure = nil
            failures[network] = nil
        }
        changed?()
    }
    func rejected(
        network: String, reason: PathState.Failure, error: GatewayError?, attempts: Int, relay: Bool, code: V2ErrorCode
    ) {
        let failure = PathFailure(
            reason: reason, gatewayError: error, attempts: attempts, relay: relay, reportedCode: code)
        if !failure.isTransient { refusal = failure }
        self.failure = failure
        failures[network] = failure
        state = .gatewayRejected(code)
        changed?()
    }
    func failed(
        generation: UUID, network: String, relay: Bool, connected: Bool, reason: PathState.Failure,
        gatewayError: GatewayError?, retryMessage: String,
        mayWake: @escaping () -> Bool, wake: @escaping () -> Void
    ) {
        guard self.generation == generation else { return }
        if recovery.ranHealthy(now: now()), let readyNetwork {
            directAttempts[readyNetwork] = 0
            relayAttempts[readyNetwork] = 0
        }
        var attempts = relay ? relayAttempts : directAttempts
        let count = (attempts[network] ?? 0) + 1
        attempts[network] = count
        if relay { relayAttempts = attempts } else { directAttempts = attempts }
        let failure = PathFailure(reason: reason, gatewayError: gatewayError, attempts: count, relay: relay)
        self.failure = failure
        failures[network] = failure
        cancelRetry()
        recovery.failed(now: now())
        changed?()
        let delay = self.delay
        let sleep = sleep
        retryWake = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self, self.generation == generation, mayWake() else { return }
            retryWake = nil
            wake()
        }
    }
}
