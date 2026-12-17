import Foundation

public enum RelayPhysicalRoutePriority: Int, Sendable {
    case internet = 1, wirelessADB = 2, nativeLAN = 3, approvedLocal = 4
}
public enum NativeLANPromotion {
    public static let capability = "nativeLANPromotionV1"
    public static let capabilityAction = "nativeLANPromote"
}

public actor NativeLANSession {
    public nonisolated let context: RelaySessionContext
    public nonisolated let physicalOwner: UUID
    private let registry: RelaySessionRegistry
    private let transport: any LocalBridgeTransport
    private let bytes: LocalBridgeSession
    private var closed = false
    private let onSnapshot: @Sendable (V2Snapshot, ProductReadEvidence) async -> Void
    private let onCall: @Sendable (LocalCallObservation) async -> Void
    private let onDiagnostic: @Sendable (V2Diagnostic) async -> Void
    public init(
        registry: RelaySessionRegistry, deviceID: String, owner: UUID = UUID(), transport: any LocalBridgeTransport,
        macControl: (any MacControlRequestHandling)? = nil, freshBootstrap: Bool = false,
        onSnapshot: @escaping @Sendable (V2Snapshot, ProductReadEvidence) async -> Void = { _, _ in },
        onCall: @escaping @Sendable (LocalCallObservation) async -> Void = { _ in },
        onDiagnostic: @escaping @Sendable (V2Diagnostic) async -> Void = { _ in },
        failureObserver: (@Sendable (LocalBridgeFailure) -> Void)? = nil,
        physicalCloseObserver: (@Sendable () async -> Void)? = nil,
        peerCloseObserver: (@Sendable (LocalSessionCloseNotice) async -> Void)? = nil
    ) throws {
        self.onSnapshot = onSnapshot
        self.onCall = onCall
        self.onDiagnostic = onDiagnostic
        self.registry = registry
        self.transport = transport
        let acquired = try registry.nativeLANSession(deviceID: deviceID, owner: owner, freshBootstrap: freshBootstrap)
        context = acquired
        physicalOwner = owner
        bytes = LocalBridgeSession(
            context: acquired, owner: owner, transport: transport, serial: nil, controlHandler: { macControl },
            permitsControl: { registry.isCurrent(acquired) }, onCall: { _ in }, peerCloseObserver: peerCloseObserver,
            currentAuthority: { registry.isCurrentAuthority(acquired) }, failureObserver: failureObserver,
            physicalCloseObserver: physicalCloseObserver,
            phoneResumed: { [weak acquired] in
                guard let acquired else { return }
                registry.phoneResumed(deviceID: deviceID, from: acquired)
            })
    }
    public func lastPhysicalAuthenticatedAt() async -> TimeInterval? { await bytes.lastPhysicalAuthenticatedAt }
    public func start() async throws {
        do {
            await bytes.setNativeReceiver { [weak self] record, receivedAt in
                try await self?.receive(record, receivedAt: receivedAt)
            }
            try await bytes.start()
            try Task.checkCancellation()
            guard !closed else { throw ProductError.notConnected }
            if let native = transport as? NativeLANBridgeTransport {
                try await native.finishCandidateHandshakeDeadline()
            }
        } catch {
            await close()
            throw error
        }
    }
    public func product(_ request: ProductRequest, timeout: TimeInterval = 30) async throws -> Data {
        guard !closed, context.permitsApplicationTraffic else { throw ProductError.notConnected }
        return try await bytes.request(request, timeout: timeout)
    }
    public func gatewayConnection() async throws -> GatewayConnection {
        guard !closed else { throw GatewayError.closed }
        return try await bytes.gatewayConnection()
    }
    public func permissionRequestTransport() async throws -> PermissionRequestTransport {
        guard !closed, registry.isCurrent(context) else { throw ProductError.notConnected }
        let registry = self.registry
        let context = self.context
        return try await bytes.permissionRequestTransport(valid: { registry.isCurrent(context) })
    }
    public func bulkConnection(transferID: String) async throws -> BulkTransferConnection? {
        guard !closed else { throw BulkTransferError.paused }
        return try await bytes.bulkConnection(transferID)
    }
    private func receive(_ record: V2OpenedRecord, receivedAt: TimeInterval) async throws {
        guard !closed, context.permitsApplicationTraffic else { return }
        if let diagnostic = record.message as? V2Diagnostic {
            guard registry.isCurrent(context), context.channel.negotiatedCapabilities.contains("typedDiagnostics")
            else { return }
            await onDiagnostic(diagnostic)
        } else if let event = record.message as? V2Event, event.observation.domain == .calls {
            let context = context
            let registry = registry
            let owner = physicalOwner
            await onCall(
                LocalCallObservation(
                    serial: "", context: context,
                    physicalIsCurrent: { context.hasPhysicalRoute(owner) },
                    currentAuthority: { registry.isCurrentAuthority(context) }, event: event, receivedAt: receivedAt))
        } else if let snapshot = record.message as? V2Snapshot {
            let decision = try context.consider(snapshot.observation, receivedAt: receivedAt, callState: false)
            guard decision == .applyFresh || decision == .applyStale else { return }
            let evidence = try ProductReadEvidence(
                observation: snapshot.observation, decision: decision, receivedAt: receivedAt)
            await onSnapshot(snapshot, evidence)
        }
    }

    public nonisolated func retirePhysicalRoute() {
        let route = physicalOwner
        context.physicalRouteClosed(route)
    }
    public func close() async {
        closed = true
        await bytes.stop()
    }
}
