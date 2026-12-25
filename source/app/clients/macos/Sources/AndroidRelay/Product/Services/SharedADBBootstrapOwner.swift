import AndroidRelayCore
import Foundation

protocol SharedADBBootstrapBridge: AnyObject, Sendable {
    var id: String { get }
    var isAlive: Bool { get async }
    var terminalError: RelayADBTunnelError? { get async }
    func start() async throws -> NetworkEndpoint
    func handle(_ envelope: RelayEnvelope) async
    func stop(reason: String, notifyPeer: Bool) async
}
extension RelayADBTunnel: SharedADBBootstrapBridge {}

@MainActor final class SharedADBBootstrapOwner {
    enum Kind { case screen, audio, helper, update }
    struct Bridge: Sendable {
        fileprivate let lifecycle: any SharedADBBootstrapBridge
        fileprivate let screenBridge: RelayADBTunnel?
        init(_ tunnel: RelayADBTunnel) {
            lifecycle = tunnel
            screenBridge = tunnel
        }
        init(testLifecycle: any SharedADBBootstrapBridge) {
            lifecycle = testLifecycle
            screenBridge = nil
        }
    }
    struct Lease: Sendable {
        fileprivate let resource: Bridge
        fileprivate let endpointLease: TemporaryADBEndpointLease
        var endpoint: NetworkEndpoint { endpointLease.endpoint }
        var id: String { resource.lifecycle.id }
        var screenBridge: RelayADBTunnel? { resource.screenBridge }
        var isAlive: Bool { get async { await resource.lifecycle.isAlive } }
    }
    struct Retirement: Sendable { fileprivate let id: UUID }

    private let acquire: @MainActor (NetworkEndpoint) -> TemporaryADBEndpointLease
    private let revoke: @MainActor (TemporaryADBEndpointLease) -> Void
    private let connect: @MainActor (TemporaryADBEndpointLease) async throws -> Void
    private let disconnect: @MainActor (TemporaryADBEndpointLease) async -> Void
    private let now: @MainActor () -> Date
    private var leases: [String: Lease] = [:]
    private var retirements: [UUID: [Lease]] = [:]
    private var bootstraps: [Kind: Task<Lease, Error>] = [:]
    private var attempts: [Kind: UUID] = [:]
    private var currentIDs: [Kind: String] = [:]
    private var readyIDs = Set<String>()
    private var scopes: [Kind: MobileConnectionScope] = [:]
    var stopped: (@MainActor (String) async -> Void)?
    var isEmpty: Bool { leases.isEmpty }

    init(
        acquire: @escaping @MainActor (NetworkEndpoint) -> TemporaryADBEndpointLease = {
            .init(endpoint: $0, ownerUUID: UUID(), mainGeneration: UUID())
        }, revoke: @escaping @MainActor (TemporaryADBEndpointLease) -> Void = { _ in },
        connect: @escaping @MainActor (TemporaryADBEndpointLease) async throws -> Void,
        disconnect: @escaping @MainActor (TemporaryADBEndpointLease) async -> Void,
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.acquire = acquire
        self.revoke = revoke
        self.connect = connect
        self.disconnect = disconnect
        self.now = now
    }

    private var failures: [Kind: (scope: MobileConnectionScope, attempt: UUID, count: Int, retryAt: Date)] = [:]

    func owns(_ id: String) -> Bool { currentIDs.values.contains(id) && leases[id] != nil }

    func borrow(
        kind: Kind = .screen, scope: MobileConnectionScope, isCurrent: @escaping @MainActor () -> Bool,
        preparePeer: @escaping @MainActor () async throws -> Void,
        makeBridge: @escaping @MainActor (@escaping @Sendable (String) async -> Void) -> Bridge
    ) async throws -> Lease {
        guard isCurrent() else { throw MobileDataError.notConnected }
        guard scopes.values.allSatisfy({ $0 == scope }) else { throw ProductError.changedDevice }
        if bootstraps[kind] == nil {
            if let failure = failures[kind], failure.scope == scope, now() < failure.retryAt {
                throw ProductError.notConnected
            }
            let token = UUID()
            attempts[kind] = token
            scopes[kind] = scope
            bootstraps[kind] = Task { @MainActor [weak self] in
                guard let self else { throw CancellationError() }
                await ProductDiagnostics.shared.record("screen.bootstrapRequested")
                let resource = makeBridge { [weak self] id in
                    await self?.bridgeStopped(id, kind: kind, scope: scope, attempt: token)
                }
                do {
                    try await preparePeer()
                    try Task.checkCancellation()
                    guard self.attempts[kind] == token, isCurrent() else { throw ProductError.changedDevice }
                    let endpoint = try await resource.lifecycle.start()
                    try Task.checkCancellation()
                    guard self.attempts[kind] == token, isCurrent() else { throw ProductError.changedDevice }
                    let lease = Lease(resource: resource, endpointLease: self.acquire(endpoint))
                    self.currentIDs[kind] = lease.id
                    self.leases[lease.id] = lease
                    try await self.connect(lease.endpointLease)
                    let alive = await lease.isAlive
                    try Task.checkCancellation()
                    guard alive, self.scopes[kind] == scope, self.attempts[kind] == token, self.owns(lease), isCurrent()
                    else { throw MobileDataError.notConnected }
                    self.failures[kind] = nil
                    await ProductDiagnostics.shared.record("screen.bootstrapReady")
                    try Task.checkCancellation()
                    guard self.scopes[kind] == scope, self.attempts[kind] == token, self.owns(lease), isCurrent() else {
                        throw ProductError.changedDevice
                    }
                    self.readyIDs.insert(lease.id)
                    return lease
                } catch {
                    self.recordFailure(kind: kind, scope: scope, attempt: token)
                    let peerError = await resource.lifecycle.terminalError
                    await resource.lifecycle.stop(reason: "screen closed", notifyPeer: false)
                    if self.attempts[kind] == token {
                        self.attempts[kind] = nil
                        self.bootstraps[kind] = nil
                        self.currentIDs[kind] = nil
                        self.scopes[kind] = nil
                    }
                    throw peerError ?? error
                }
            }
        }
        let token = attempts[kind]
        let lease = try await bootstraps[kind]!.value
        let alive = await lease.isAlive
        try Task.checkCancellation()
        guard alive, self.scopes[kind] == scope, attempts[kind] == token, owns(lease), isCurrent() else {
            throw ProductError.changedDevice
        }
        return lease
    }

    func retire() -> Retirement {
        let pending = bootstraps.values
        attempts = [:]
        bootstraps = [:]
        currentIDs = [:]
        readyIDs = []
        scopes = [:]
        failures = [:]
        pending.forEach { $0.cancel() }
        let retirement = Retirement(id: UUID())
        if !leases.isEmpty {
            let retired = Array(leases.values)
            retired.forEach { revoke($0.endpointLease) }
            retirements[retirement.id] = retired
        }
        leases.removeAll()
        return retirement
    }

    func release(_ retirement: Retirement, notifyPeer: Bool) async {
        guard let retired = retirements.removeValue(forKey: retirement.id) else { return }
        for lease in retired {
            await lease.resource.lifecycle.stop(reason: "screen closed", notifyPeer: notifyPeer)
            await disconnect(lease.endpointLease)
        }
    }

    func handle(_ envelope: RelayEnvelope) async {
        for lease in Array(leases.values) { await lease.resource.lifecycle.handle(envelope) }
    }

    private func bridgeStopped(_ id: String, kind: Kind, scope: MobileConnectionScope, attempt: UUID) async {
        guard self.scopes[kind] == scope, self.attempts[kind] == attempt else { return }
        if readyIDs.remove(id) == nil { recordFailure(kind: kind, scope: scope, attempt: attempt) }
        let lease = leases.removeValue(forKey: id)
        if let lease { revoke(lease.endpointLease) }
        attempts[kind] = nil
        bootstraps.removeValue(forKey: kind)?.cancel()
        currentIDs[kind] = nil
        scopes[kind] = nil
        await stopped?(id)
        if let lease { await disconnect(lease.endpointLease) }
    }

    private func recordFailure(kind: Kind, scope: MobileConnectionScope, attempt: UUID) {
        guard scopes[kind] == scope, attempts[kind] == attempt, failures[kind]?.attempt != attempt else { return }
        let previous = failures[kind]
        let count = previous?.scope == scope ? min(6, (previous?.count ?? 0) + 1) : 1
        failures[kind] = (scope, attempt, count, now().addingTimeInterval(min(30, pow(2, Double(count)))))
    }

    private func owns(_ lease: Lease) -> Bool {
        currentIDs.values.contains(lease.id) && leases[lease.id]?.resource.lifecycle === lease.resource.lifecycle
    }
}
