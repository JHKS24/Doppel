import Foundation
import RelayRTC

protocol RelayPeerTransport: AnyObject, Sendable {
    var writable: RelayCapacitySignal { get }
    var split: Bool { get }
    var expiring: Bool { get }
    func start() -> Int32
    func description(_ sdp: String, type: String, association: Int32) -> Int32
    func candidate(_ candidate: String, mid: String, association: Int32) -> Int32
    func send(_ bytes: Data, lane: Int32) -> Int32
    func bufferedAmount(lane: Int32) -> Int32
    func statistics() -> ar_rtc_statistics?
    func trafficTotals() -> ApplicationTrafficTotals?
    func laneMetricsFields(lane: Int32, prefix: String) -> [String: String]
    func sctpProcessMetricsFields() -> [String: String]
    func connectivityFields() -> [String: String]?
    func videoConnectivityFields() -> [String: String]
    func close()
}

extension RelayNativePeer: RelayPeerTransport {}

typealias RelayPeerFactory = @Sendable (String, RelayInboundQueue, Bool, Bool) throws -> any RelayPeerTransport

public final class RelayPeerRestartBootstrap: Error, @unchecked Sendable {
    public static let lifetime: TimeInterval = 5
    public enum Reason: Int64, Sendable {
        case establishedPeerRestart = 1, candidateSuperseded = 2, nativeLANPeerRestart = 3
    }
    public let reason: Reason
    private static let maximumPreviousNonces = 8
    private let lock = NSLock()
    private var hello: Data?
    private let capturedAt: TimeInterval
    private let configuration: RelayConnectionConfiguration
    private let pairingID: String
    private let previousSessionIDs: Set<Data>
    private let previousNonces: Set<String>
    private let now: @Sendable () -> TimeInterval

    fileprivate init(
        hello: Data, configuration: RelayConnectionConfiguration, context: RelaySessionContext,
        previousNonces: Set<String>, now: @escaping @Sendable () -> TimeInterval
    ) throws {
        self.reason = context.physicalPriority == .nativeLAN ? .nativeLANPeerRestart : .establishedPeerRestart
        self.hello = hello
        self.configuration = configuration
        self.pairingID = context.credentials.pairingID
        guard let sessionID = context.channel.authenticatedSessionID else { throw V2Error.invalid }
        self.previousSessionIDs = [try V2Bytes.unhex(sessionID)]
        self.previousNonces = previousNonces
        self.now = now
        self.capturedAt = now()
    }
    fileprivate init(
        superseded: RelayPeerCandidateSuperseded, configuration: RelayConnectionConfiguration,
        context: RelaySessionContext, routeOwner: UUID, previousSessionIDs: Set<Data>, previousNonces: Set<String>,
        now: @escaping @Sendable () -> TimeInterval
    ) throws {
        guard context.owner == routeOwner, context.bootstrapRoute == .relay,
            previousNonces.count < Self.maximumPreviousNonces,
            previousSessionIDs.count < Self.maximumPreviousNonces
        else { throw V2Error.invalid }
        self.reason = .candidateSuperseded
        self.hello = superseded.hello
        self.configuration = configuration
        self.pairingID = context.credentials.pairingID
        self.previousSessionIDs = previousSessionIDs.union([superseded.previousSessionID])
        self.previousNonces = previousNonces.union([superseded.previousNonce])
        self.now = now
        self.capturedAt = now()
    }
    public var isFresh: Bool {
        lock.withLock { hello != nil && (0..<Self.lifetime).contains(now() - capturedAt) }
    }
    public func belongs(to configuration: RelayConnectionConfiguration, pairingID: String) -> Bool {
        self.configuration == configuration && self.pairingID == pairingID
    }
    fileprivate func take(
        configuration: RelayConnectionConfiguration, context: RelaySessionContext,
        routeOwner: UUID
    ) throws -> (Data, Set<Data>, Set<String>) {
        try lock.withLock {
            guard let frame = hello else { throw V2Error.replay }
            hello = nil
            guard (0..<Self.lifetime).contains(now() - capturedAt) else { throw V2Error.expired }
            guard self.configuration == configuration, pairingID == context.credentials.pairingID,
                context.owner == routeOwner, context.bootstrapRoute == .relay,
                context.channel.state == .unclassified
            else { throw V2Error.invalid }
            return (frame, previousSessionIDs, previousNonces)
        }
    }
}

public final class RelayRetiredBootstrapHello: @unchecked Sendable {
    static let maximumPhoneHellos = 2
    private let lock = NSLock()
    private var available = true
    private let evidence: RelayRetiredBootstrapEvidence
    private let configuration: RelayConnectionConfiguration
    private let pairingID: String
    fileprivate init(
        macHello: V2Hello, phoneHellos: [V2Hello], capturedAt: TimeInterval,
        configuration: RelayConnectionConfiguration, pairingID: String
    ) {
        evidence = RelayRetiredBootstrapEvidence(
            macHello: macHello,
            phoneHellos: Array(phoneHellos.prefix(Self.maximumPhoneHellos)), capturedAt: capturedAt)
        self.configuration = configuration
        self.pairingID = pairingID
    }
    fileprivate func take(
        configuration: RelayConnectionConfiguration, context: RelaySessionContext,
        routeOwner: UUID
    ) -> RelayRetiredBootstrapEvidence? {
        lock.withLock {
            guard available else { return nil }
            available = false
            guard self.configuration == configuration, pairingID == context.credentials.pairingID,
                evidence.macHello.pairingID == pairingID, context.owner == routeOwner,
                context.bootstrapRoute == .relay, context.channel.state == .unclassified
            else { return nil }
            return evidence
        }
    }
}

struct RelayRetiredBootstrapEvidence: Sendable {
    let macHello: V2Hello
    let phoneHellos: [V2Hello]
    let capturedAt: TimeInterval
    func isFresh(_ now: TimeInterval) -> Bool { (0..<RelayPeerRestartBootstrap.lifetime).contains(now - capturedAt) }
    func knownSessionIDs(psk: Data) -> Set<Data> {
        Set(phoneHellos.compactMap { try? V2KeySchedule.derive(psk: psk, mac: macHello, phone: $0).sessionID })
    }
    func provesRetiredFinished(_ finished: V2Finished, observed: [V2Hello], pairingID: String, psk: Data) -> Bool {
        guard finished.role == .phone, macHello.role == .mac, macHello.pairingID == pairingID,
            let proof = try? V2Bytes.unhex(finished.proof)
        else { return false }
        for phone in phoneHellos + observed where phone.role == .phone && phone.pairingID == pairingID {
            guard let keys = try? V2KeySchedule.derive(psk: psk, mac: macHello, phone: phone),
                V2Bytes.hex(keys.sessionID) == finished.sessionID
            else { continue }
            return V2KeySchedule.verify(proof, role: .phone, keys: keys)
        }
        return false
    }
}

struct RelayControlSocketWriteError: Error {}

public enum RelayWebSocketError: LocalizedError, Sendable {
    case notConnected
    case plaintextRejected
    case frameTooLarge
    case invalidEnvelope
    case replayedEnvelope
    case peerUnavailable
    case screenTransportUnavailable

    public var errorDescription: String? {
        switch self {
        case .notConnected: L10n.render("모바일 데이터 릴레이가 연결되지 않았어요.")
        case .plaintextRejected: L10n.render("평문 릴레이 프레임을 거부했어요.")
        case .frameTooLarge: L10n.render("릴레이 프레임이 허용 크기를 넘었어요.")
        case .invalidEnvelope: L10n.render("릴레이 메시지 형식이 올바르지 않아요.")
        case .replayedEnvelope: L10n.render("중복되거나 만료된 릴레이 메시지를 거부했어요.")
        case .peerUnavailable: L10n.render("UDP 직결이 끊겨 안정적인 중계 경로로 복구해요.")
        case .screenTransportUnavailable: L10n.render("Google 화면 제어 경로가 끊겼어요.")
        }
    }

    public var diagnosticName: String {
        switch self {
        case .notConnected: "relay.notConnected"
        case .plaintextRejected: "relay.plaintextRejected"
        case .frameTooLarge: "relay.frameTooLarge"
        case .invalidEnvelope: "relay.invalidEnvelope"
        case .replayedEnvelope: "relay.replayedEnvelope"
        case .peerUnavailable: "relay.peerUnavailable"
        case .screenTransportUnavailable: "relay.screenTransportUnavailable"
        }
    }
}

public struct RelayProductSendProgress: Sendable {
    public enum Phase: String, Sendable {
        case leaseWaiting, leaseWriteStarted, leaseWriteCompleted, leaseGranted, writeStarted, writeCompleted
    }
    public enum Path: String, Sendable { case webSocket, native, googleControl, usb, localNetwork }
    public let phase: Phase
    public let path: Path?
    init(_ phase: Phase, path: Path? = nil) {
        self.phase = phase
        self.path = path
    }
}

public actor RelayWebSocketClient {
    public nonisolated let clientSessionID = UUID().uuidString.lowercased()
    private static let maximumFrameBytes = 8 * 1_024 * 1_024

    private let configuration: RelayConnectionConfiguration
    public nonisolated let secureContext: RelaySessionContext
    public nonisolated let controlRouteID = UUID().uuidString.lowercased()
    public nonisolated let controlRouteLifetime = MacControlRouteLifetime()
    private let routeOwner: UUID
    private let nativeCarrierID = UUID()
    private var relayCarrierConnected = false
    private var nativeCarrierConnected = false
    private let routeID = UUID().uuidString.lowercased()
    private nonisolated let reverseRelayLifetime = ReverseScreenPhysicalLifetime()
    private nonisolated let reverseNativeLifetime = ReverseScreenPhysicalLifetime()
    private var relayRouteID: String { routeID + "/relay" }
    private var nativeRouteID: String { routeID + "/native" }
    public nonisolated let endpoint: RelayMacEndpoint
    private var relayControl = RelayControlSession()
    private var relayKeepalive: Task<Void, Never>?
    private var bootstrapTimer: Task<Void, Never>?
    private var bootstrapTimerGeneration: UUID?
    var bootstrapMaintenanceActive: Bool { bootstrapTimer != nil }
    private var waitingBootstrapGate: RelayWaitingBootstrapGate?
    private var waitingHelloStarted: (@Sendable () -> Void)?
    private var lastInitialHelloSentAt: TimeInterval?
    private var peerConfirmationDeadline: TimeInterval?
    public func relayPeerPresent() -> Bool? {
        endpoint.relayVersion == 2 && relayControl.ready ? relayControl.peerPresent : nil
    }
    private var phoneActivity: (@Sendable (TimeInterval?, TimeInterval?) -> Void)?
    public func observePhoneActivity(_ callback: @escaping @Sendable (TimeInterval?, TimeInterval?) -> Void) {
        phoneActivity = callback
    }
    public func negotiatedHeartbeat() -> TimeInterval? {
        endpoint.relayVersion == 2 && relayControl.ready ? Double(relayControl.heartbeatSeconds) : nil
    }
    private var session: (any RelayWebSocketTransport)?
    private var task: (any RelayWebSocketTransport)?
    private let transportFactory: @Sendable (RelayMacEndpoint, RelayInboundQueue) throws -> any RelayWebSocketTransport
    private var socketInbox = RelayInboundQueue()
    private var socketReader: Task<Void, Never>?
    private var controlSocket: (any RelayWebSocketTransport)?
    private var controlReader: Task<Void, Never>?
    private var controlMaintenance: Task<Void, Never>?
    private var controlBarrierWrite: Task<Void, Never>?
    private var controlPresence = RelayControlSession()
    private var controlAttempted = false
    private var controlRetry: Task<Void, Never>?
    private var controlRetryDelay: TimeInterval = 0.5
    private var controlSwitching = false
    private var controlActive = false
    private var controlProbe = ""
    private var controlBarrier = ""
    private var controlStarted: TimeInterval = 0
    private var controlLastReceived: TimeInterval = 0
    private var controlInterval: TimeInterval = 5
    private var controlIntervalStarted: TimeInterval = 0
    private var controlUsedAt: TimeInterval = -.infinity
    private let screenSharing: @Sendable () -> Bool
    private let controlWriter = RelayPriorityWriter()
    private let controlChanges = RelayCapacitySignal()
    private static let splitControlKinds: Set<V2RecordKind> = [
        .screenControl, .screenSignal, .macControlRequest, .macControlReply,
    ]
    private static let controlSocketKinds: Set<V2RecordKind> = splitControlKinds.union([
        .ping, .pong, .rekey, .close, .error,
    ])
    private var signallingRecovery: Task<Void, Never>?
    private var signallingRecoveryDelay: TimeInterval = 0.5
    private var directSelectedAt: TimeInterval?
    private var nativeAuthenticatedAt: TimeInterval?
    private var nativeAuthenticatedRecords: UInt64 = 0
    private var signallingAuthenticatedAt: TimeInterval?
    private var networkProbe: (id: UUID, task: Task<Void, Never>)?
    private var networkProbePending = false
    private let networkProbeCompletion: (@Sendable () async -> Void)?
    private var directProbe: Task<Bool, Never>?
    private var directProbeSequence: Int64 = .max
    private var directProbePongReceived = false
    private var establishmentDelivered = false
    private var holdWatchSent = false
    private var authenticatedReceiveProgress = false
    private var receiveResponseWrites = 0
    private var receiveResponseWritePending: Bool { receiveResponseWrites > 0 }
    private var setupStartedAt: TimeInterval?
    private var firstC2FrameAt: TimeInterval?
    private var setupObserver: (@Sendable (String, [String: String]) -> Void)?
    public func observeConnectionSetup(_ observer: @escaping @Sendable (String, [String: String]) -> Void) {
        setupObserver = observer
    }
    private func setupEvent(
        _ event: String, at: TimeInterval = V2MonotonicClock.now(),
        fields: [String: String] = [:]
    ) {
        guard let setupStartedAt else { return }
        setupObserver?(event, fields.merging(["elapsedMs": "\((at - setupStartedAt) * 1_000)"]) { _, fresh in fresh })
    }
    private func socketReady(at: TimeInterval) async {
        peerChanges.signal(1)
        guard task != nil else { return }
        connectCarriers()
        if peerAuthorized { await enablePeerTransport() }
        setupEvent("relay.socketReady", at: at, fields: ["evidence": "networkFrameworkReady"])
        if initiatesRelayBootstrap, endpoint.relayVersion == 1, bootstrapTimer != nil,
            secureContext.channel.state == .unclassified
        {
            do { _ = try await bootstrapTick() } catch { retire(nil) }
        }
    }
    public func hasAuthenticatedReceiveProgress() -> Bool { authenticatedReceiveProgress }
    private var replayWindow = RelayReplayWindow()
    private let inbox = RelayInboundQueue()
    private let socketWriter = RelayPriorityWriter()
    private let nativeWriter = RelayPriorityWriter()
    private let nativeLaneTurns = Dictionary(
        uniqueKeysWithValues: RelayTrafficLane.allCases.map { ($0, RelaySendTurns()) })
    private let lanes = RelayLaneWorkers()
    private let messages = RelayDeliveryQueue<RelayReceivedMessage>()
    private var messageReader: Task<Void, Never>?
    private let peerChanges = RelayCapacitySignal()
    private var nativeTraffic: ApplicationTrafficSource?
    private var peer: (any RelayPeerTransport)?
    private let peerFactory: RelayPeerFactory
    private var peerSession = ""
    private var deferredPeerSession: String?
    private var peerNetworkBlocked = false
    private var peerAttempted = false
    private var peerAuthorized = false
    private var peerDemanded = false
    private let closeHandlerID = UUID()
    private let screenPeerPreparation = RelayPeerPreparation()
    private var peerOpened = 0
    private var peerReadyPublication = RelayPeerReadyPublication()
    private var remotePeerReady = false
    private var peerExpiry = RelayPeerExpiryGate()
    private var peerAllocation = "notAttempted"
    private var peerStartResult: Int32?
    private var localDescriptionsGenerated = 0, localDescriptionsSent = 0
    private var localCandidatesGenerated = 0, localCandidatesSent = 0
    private var remoteDescriptionsReceived = 0, remoteCandidatesReceived = 0
    private var lastNativeState: UInt64?
    private var localCandidateKinds = RelayPeerCandidateCounts(), remoteCandidateKinds = RelayPeerCandidateCounts()
    private var retiredPeerConnectivity: [String: String] = [:]
    private var peerUsed = false
    private var peerTimer: Task<Void, Never>?
    private var candidates: [(String, String, Int32)] = []
    private var remoteDescription = false
    private var remoteDescriptionAssociations: Set<Int32> = []
    private enum FrameOrigin: Sendable, Equatable {
        case webSocket
        case controlSocket
        case native
        case googleControl(String)
    }
    private var googleControl: RelayGoogleControlTransport?
    private var peerFailureDiagnostic: RelayTransportFailureDiagnostic?
    private var receiveFailureCode: Int64?
    private var restartBootstrap: RelayPeerRestartBootstrap?
    private var nativeRestartHintAt: TimeInterval?
    private var nativeRestartHintNonces: Set<String> = []
    private var previousSessionIDs: Set<Data> = []
    private var previousHelloNonces: Set<String> = []
    private var writtenRelayHello: V2Hello?
    private var bootstrapPhoneHellos: [V2Hello] = []
    private var retiredHelloForSuccessor: RelayRetiredBootstrapHello?
    private var retiredBootstrap: RelayRetiredBootstrapEvidence?
    private var retiredBootstrapSessionIDs: Set<Data> = []
    private var retiredFinishedDiscards = 0
    private var receiveFailureFields: [String: String] = [:]
    private let restartClock: @Sendable () -> TimeInterval
    private let initiatesRelayBootstrap: Bool
    public func lastReceiveFailureCode() -> Int64? { receiveFailureCode }
    public func retiredBootstrapHello() -> RelayRetiredBootstrapHello? { retiredHelloForSuccessor }
    public func receiveDiagnostics() -> [String: String] {
        receiveFailureFields.merging([
            "retiredEvidence": retiredBootstrap == nil ? "false" : "true",
            "retiredFinishedDiscarded": "\(retiredFinishedDiscards)", "controlSocketActive": String(controlActive),
            "controlSocketSwitching": String(controlSwitching),
        ]) { current, _ in current }
    }
    public enum CloseCause: Int64, Sendable { case proactiveHelloDeadline = 1, localDisconnect = 2 }
    private var closeCause: CloseCause?
    public func lastCloseCause() -> CloseCause? { closeCause }
    private var transportCloseReason: RelayWebSocketCloseReason?
    private var transportCloseDiagnostic: RelayWebSocketCloseDiagnostic?
    public func lastTransportCloseReason() -> RelayWebSocketCloseReason? {
        transportCloseReason ?? task?.closeReason
    }
    public func lastTransportCloseDiagnostics() -> [String: String] {
        (transportCloseDiagnostic ?? task?.closeDiagnostic)?.fields ?? [:]
    }
    public static let peerTransportFormat = RelayPeerHandshakeGate.peerTransportFormat
    public static let peerHandshakeFormat = RelayPeerHandshakeGate.format
    private var peerReady: Bool {
        peer != nil && deferredPeerSession != peerSession && peerOpened == 15 && remotePeerReady
            && peerReadyPublication.permits(peerSession) && peerExpiry.permitsReady(peerSession)
    }
    public func networkEnvironmentChanged() async {
        networkProbePending = true
        if let networkProbe {
            await networkProbe.task.value
            return
        }
        let id = UUID()
        let work = Task<Void, Never> { [weak self] in await self?.drainNetworkProbes(id: id) }
        networkProbe = (id, work)
        await work.value
        if let networkProbeCompletion { await networkProbeCompletion() }
    }
    private func drainNetworkProbes(id: UUID) async {
        defer { if networkProbe?.id == id { networkProbe = nil } }
        while !Task.isCancelled, networkProbePending {
            networkProbePending = false
            await probeNetworkEnvironment()
        }
    }
    private func probeNetworkEnvironment() async {
        let checkedAt = V2MonotonicClock.now()
        let socket = task
        let probesRelayOnly =
            socket?.isReady == true && endpoint.relayVersion == 2 && relayControl.ready && !relayControl.peerPresent
        let checkedSocketWasReady =
            probesRelayOnly
            || secureContext.ready && relayCarrierConnected && secureContext.hasPhysicalRoute(routeOwner)
        let checkedPeerSession = peerSession
        let checkedPeerWasReady = peerReady
        if probesRelayOnly, let socket {
            do {
                if let keepalive = try relayControl.probe() {
                    try await sendSocket(keepalive, text: true, over: socket)
                }
            } catch {
                signallingFailed(socket, error: error)
                return
            }
        }
        secureContext.paths.probeNow()
        let deadline = checkedAt + PathManager.Kind.relayWSS.heartbeatInterval * 3
        repeat {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard task === socket else { return }
            let peerAnswered =
                !checkedPeerWasReady || peerSession != checkedPeerSession
                || (nativeAuthenticatedAt ?? -.infinity) >= checkedAt
            let socketReceived = probesRelayOnly ? relayControl.lastReceivedAt : signallingAuthenticatedAt
            let socketAnswered = !checkedSocketWasReady || (socketReceived ?? -.infinity) >= checkedAt
            if peerAnswered && socketAnswered { break }
        } while V2MonotonicClock.now() < deadline
        guard task === socket else { return }
        if checkedPeerWasReady, peerSession == checkedPeerSession, peer != nil,
            (nativeAuthenticatedAt ?? -.infinity) < checkedAt
        {
            try? await retirePeer(immediateRetry: true)
        }
        let socketReceived = probesRelayOnly ? relayControl.lastReceivedAt : signallingAuthenticatedAt
        if checkedSocketWasReady, let socket, (socketReceived ?? -.infinity) < checkedAt {
            socket.close()
            signallingFailed(socket, error: RelayWebSocketError.notConnected)
        }
    }

    public func isDirectTransportReady() -> Bool { ownsDirectGateway() }
    func hasPeerResources() -> Bool { peer != nil }
    public func holdsPeerTransport() -> Bool { peer != nil || peerDemanded }
    public func releaseIdlePeerTransport() async {
        guard peer != nil else {
            peerDemanded = false
            return
        }
        guard task?.isReady == true, relayCarrierConnected, secureContext.hasPhysicalRoute(routeOwner),
            endpoint.relayVersion == 1 || relayControl.peerPresent, !secureContext.hasPendingProductRequests
        else { return }
        var payload = [
            "format": Self.peerTransportFormat, "session": peerSession,
            "type": "disabled", "first": "", "second": "",
        ]
        if peer?.expiring == true { payload["videoExpiryMs"] = "100" }
        if peer?.split == true { payload["association"] = "control" }
        peerDemanded = false
        try? await retirePeer()
        _ = try? await send(kind: .peerSignal, payload: payload)
    }
    public func ownsDirectGateway() -> Bool {
        peerReady && secureContext.paths.available.contains { $0.id == nativeCarrierID }
    }
    public func lastDirectAuthenticatedAt() -> TimeInterval? { nativeAuthenticatedAt ?? directSelectedAt }

    public func probeDirectRoute(timeout: Duration = .seconds(3)) async -> Bool {
        if let directProbe { return await directProbe.value }
        guard ownsDirectGateway(), secureContext.permitsApplicationTraffic,
            let statistics = peer?.statistics(), statistics.udp != 0
        else { return false }
        let probe = Task { await self.performDirectProbe(timeout: timeout) }
        directProbe = probe
        let result = await probe.value
        directProbe = nil
        return result
    }
    private func performDirectProbe(timeout: Duration) async -> Bool {
        let before = nativeAuthenticatedRecords
        let epoch = peerSession
        directProbeSequence -= 1
        directProbePongReceived = false
        defer { directProbePongReceived = false }
        do {
            let ping = try V2JSON.encode(V2Ping(sequence: String(directProbeSequence)))
            let channel = secureContext.channel
            try await sendPeer(lane: 0, priority: .inputControl, makeFrame: { try channel.seal(ping, kind: .ping) })
            let deadline = ContinuousClock.now + timeout
            while !Task.isCancelled, peerReady, peerSession == epoch, secureContext.permitsApplicationTraffic {
                let revision = peerChanges.revision(0)
                if nativeAuthenticatedRecords != before { return true }
                if directProbePongReceived, task?.isReady == true { return true }
                if ContinuousClock.now >= deadline { return false }
                let remaining = ContinuousClock.now.duration(to: deadline).components
                try await peerChanges.wait(
                    lane: 0, after: revision,
                    timeout: Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
            }
        } catch {}
        return false
    }

    public func retireDeferredPeer() async throws {
        guard let exactPeer = peer, deferredPeerSession != peerSession else { return }
        let epoch = peerSession
        deferredPeerSession = epoch
        peerAuthorized = false
        var signalFailure: Error?
        do { try await signal("disabled") } catch { signalFailure = error }
        guard peerSession == epoch, peer === exactPeer else { return }
        try await retirePeer()
        if let signalFailure { throw signalFailure }
    }

    public func authorizePeerTransport() { peerAuthorized = true }
    public enum PeerEligibility: String, Sendable {
        case ready, eligible, unauthorized, cooldown, retiring, attempted, disconnected
    }
    public func peerEligibility() async -> PeerEligibility {
        if peerReady { return .ready }
        guard task != nil else { return .disconnected }
        guard peerExpiry.permitsReady(peerSession) else { return .attempted }
        guard peerAuthorized else { return .unauthorized }
        guard !peerNetworkBlocked else { return .attempted }
        guard await RelayPeerCooldown.shared.permits(configuration.channelID) else { return .cooldown }
        if peerAttempted, peer == nil { return .attempted }
        return .eligible
    }
    @discardableResult public func preparePeerTransport(timeout: TimeInterval = 3) async throws -> PeerEligibility {
        try Task.checkCancellation()
        if peer == nil {
            peerAttempted = false
            peerExpiry.reset()
        }
        let eligibility = await peerEligibility()
        guard eligibility == .eligible else { return eligibility }
        let connection = task
        peerDemanded = true
        let deadline = ProcessInfo.processInfo.systemUptime + RelayPeerPreparation.boundedSeconds(timeout)
        if peerAuthorized { await enablePeerTransport() }
        while !peerReady && ProcessInfo.processInfo.systemUptime < deadline {
            let revision = peerChanges.revision(0)
            try Task.checkCancellation()
            guard task != nil, task === connection else { throw RelayWebSocketError.notConnected }
            if peerReady { break }
            let current = await peerEligibility()
            guard current == .eligible else { return current }
            guard peer != nil else { return .attempted }
            do {
                try await peerChanges.wait(
                    lane: 0, after: revision,
                    timeout: max(0.01, deadline - ProcessInfo.processInfo.systemUptime))
            } catch CommandRunnerError.timeout { break }
        }
        try Task.checkCancellation()
        guard task != nil, task === connection else { throw RelayWebSocketError.notConnected }
        return peerReady ? .ready : .attempted
    }

    @discardableResult public func prepareScreenPeerTransport(timeout: TimeInterval = 10) async throws
        -> PeerEligibility
    {
        try Task.checkCancellation()
        if ownsDirectGateway() { return .ready }
        guard peerAuthorized, task != nil else { return await peerEligibility() }
        return try await screenPeerPreparation.run { [weak self] in
            guard let self else { throw RelayWebSocketError.notConnected }
            return try await self.prepareScreenPeerTransportOnce(timeout: timeout)
        }
    }

    private func prepareScreenPeerTransportOnce(timeout: TimeInterval) async throws -> PeerEligibility {
        try Task.checkCancellation()
        if ownsDirectGateway() { return .ready }
        guard peerAuthorized, let connection = task else { return await peerEligibility() }
        try Task.checkCancellation()
        guard task === connection else { throw RelayWebSocketError.notConnected }
        guard await RelayPeerCooldown.shared.permits(configuration.channelID) else { return .cooldown }
        try Task.checkCancellation()
        guard task === connection else { throw RelayWebSocketError.notConnected }
        if peer == nil { peerNetworkBlocked = false }
        let deadline = ProcessInfo.processInfo.systemUptime + RelayPeerPreparation.boundedSeconds(timeout)
        var result = try await preparePeerTransport(timeout: timeout)
        if result == .ready {
            connectCarriers()
            let epoch = peerSession
            while !ownsDirectGateway(), peerReady, peerSession == epoch, task === connection {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else {
                    result = .attempted
                    break
                }
                let revision = peerChanges.revision(0)
                do { try await peerChanges.wait(lane: 0, after: revision, timeout: remaining) } catch CommandRunnerError
                    .timeout
                {
                    result = .attempted
                    break
                }
                try Task.checkCancellation()
            }
            if !ownsDirectGateway() { result = .attempted }
        }
        if result != .ready {
            try? await signal("disabled")
            try await retirePeer()
        }
        return result
    }

    public func gatewayConnection() throws -> GatewayConnection {
        try secureContext.gatewayConnection()
    }
    private func connectCarriers() {
        guard secureContext.ready else { return }
        if secureContext.phoneHold {
            if !holdWatchSent, let socket = task {
                holdWatchSent = true
                Task { [weak self, secureContext] in
                    guard let self else { return }
                    do {
                        try await sendSocket(lane: .inputControl, over: socket) {
                            try secureContext.channel.seal(
                                Data(#"{"type":"observePhoneHold"}"#.utf8), kind: .peerSignal)
                        }
                    } catch { messages.finish(error) }
                }
            }
            return
        }
        let relayAvailable = endpoint.relayVersion == 1 || relayControl.ready && relayControl.peerPresent
        if relayCarrierConnected && !relayAvailable {
            relayCarrierConnected = false
            secureContext.physicalRouteClosed(routeOwner)
        }
        if !relayCarrierConnected, task?.isReady == true, task?.isClosed == false, relayAvailable {
            relayCarrierConnected = true
            connectCarrier(routeOwner, kind: .relayWSS, direct: false)
        }
        if !nativeCarrierConnected, peerReady {
            nativeCarrierConnected = true
            connectCarrier(nativeCarrierID, kind: .relayDirect, direct: true)
        }
        startControlSocket()
    }
    private func connectCarrier(_ id: UUID, kind: PathManager.Kind, direct: Bool) {
        let connection = task
        let epoch = peerSession
        secureContext.paths.connectValidated(
            .init(id: id, kind: kind),
            maximumPayloadBytes: direct ? PathManager.directPayloadLimit : nil,
            send: { [weak self] bytes, kind, valid in
                guard let self else { throw RelayWebSocketError.notConnected }
                try await self.sendCarrier(bytes, kind: kind, direct: direct, valid: valid)
            },
            heartbeat: { [weak self, secureContext] in
                guard let self else { throw RelayWebSocketError.notConnected }
                try await self.sendCarrier(secureContext.heartbeat(), kind: .ping, direct: direct)
            },
            lost: { [weak self] in
                Task { await self?.carrierLost(direct: direct, connection: connection, epoch: epoch) }
            })
        secureContext.paths.tick()
    }
    private func carrierLost(direct: Bool, connection: (any RelayWebSocketTransport)?, epoch: String?) async {
        guard
            direct
                ? peerSession == epoch
                : task === connection && relayCarrierConnected && !secureContext.paths.contains(routeOwner)
        else { return }
        secureContext.physicalRouteClosed(direct ? nativeCarrierID : routeOwner)
        if direct {
            nativeCarrierConnected = false
            try? await retirePeer()
        } else {
            relayCarrierConnected = false
            if let task {
                task.close()
                signallingFailed(task, error: RelayWebSocketError.notConnected)
            }
        }
    }
    private func sendCarrier(
        _ bytes: Data, kind: V2RecordKind, direct: Bool,
        valid: @escaping @Sendable () -> Bool = { true }
    ) async throws {
        if kind == .ping { phoneActivity?(secureContext.lastAuthenticatedAt, negotiatedHeartbeat()) }
        if Self.splitControlKinds.contains(kind) { controlUsedAt = restartClock() }
        let channel = secureContext.channel
        let frame: @Sendable () throws -> Data = { [secureContext] in
            guard valid() else { throw CancellationError() }
            let sealed = try channel.seal(bytes, kind: kind)
            secureContext.countSent(bytes, kind: kind)
            return sealed
        }
        if direct {
            guard peerReady else { throw RelayWebSocketError.peerUnavailable }
            try await sendPeer(
                lane: kind == .bulk ? 1 : (kind == .screenData ? reliableVideoLane : 0),
                priority: kind == .transferControl ? .inputControl : RelayTrafficLane(kind), makeFrame: frame)
        } else {
            guard let task, task.isReady, !task.isClosed,
                endpoint.relayVersion == 1 || relayControl.ready
            else { throw RelayWebSocketError.notConnected }
            if controlSwitching, Self.splitControlKinds.contains(kind), let socket = controlSocket {
                while controlSocket === socket && !controlActive {
                    let revision = controlChanges.revision(0)
                    try await controlChanges.waitForChange(lane: 0, after: revision)
                }
                if controlSocket === socket {
                    do {
                        if try await controlWriter.write(
                            .inputControl,
                            {
                                try await self.sendActiveControl(socket, makeFrame: frame)
                            })
                        {
                            return
                        }
                    } catch let error as CancellationError {
                        throw error
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        controlFailed(socket)
                        throw RelayControlSocketWriteError()
                    }
                }
            }
            guard self.task === task, task.isReady, !task.isClosed,
                endpoint.relayVersion == 1 || relayControl.ready
            else { throw RelayWebSocketError.notConnected }
            try await sendSocket(lane: RelayTrafficLane(kind), over: task, makeFrame: frame)
        }
    }
    private func sendActiveControl(
        _ socket: any RelayWebSocketTransport,
        makeFrame: @Sendable () throws -> Data
    ) async throws -> Bool {
        guard controlSocket === socket && controlActive else { return false }
        try await sendControlFrame(makeFrame(), over: socket)
        return true
    }
    private func sendControlFrame(_ frame: Data, text: Bool = false, over socket: any RelayWebSocketTransport)
        async throws
    {
        let end = ContinuousClock.now + .seconds(2)
        let deadline = Task {
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            if !Task.isCancelled { controlFailed(socket) }
        }
        defer { deadline.cancel() }
        try await socket.send(frame, text: text)
        if controlSocket === socket { controlPresence.sent() }
        if ContinuousClock.now >= end {
            controlFailed(socket)
            throw RelayControlSocketWriteError()
        }
    }
    private var reliableVideoLane: Int32 {
        if peer?.expiring != true { return 3 }
        return secureContext.channel.negotiatedCapabilities.contains(V2Capabilities.reliableVideoLane) ? 1 : 0
    }
    private func nativeTrafficObservation(epoch: String) -> ApplicationTrafficObservation? {
        guard epoch == peerSession, peerReady else { return nil }
        guard let totals = peer?.trafficTotals() else { return nil }
        return .init(totals: totals, observedAtUptime: ProcessInfo.processInfo.systemUptime)
    }
    func reverseScreenRoute(direct: Bool) -> ReverseScreenRoute? {
        let context = secureContext
        guard let sessionID = context.channel.authenticatedSessionID else { return nil }
        return .init(
            peerID: context.credentials.pairingID, sessionID: sessionID,
            routeID: context.owner.uuidString,
            send: { try await context.paths.send($0, kind: $1) }, live: { context.ready })
    }
    public func installGoogleControlTransport(_ transport: RelayGoogleControlTransport) -> Bool {
        guard transport.isValid, task != nil else { return false }
        if let current = googleControl, current.generation != transport.generation { return false }
        googleControl = transport
        return true
    }

    public func removeGoogleControlTransport(generation: String) {
        guard googleControl?.generation == generation else { return }
        googleControl = nil
    }

    public nonisolated func offerGoogleControlFrame(_ frame: Data, generation: String) {
        guard !frame.isEmpty, frame.count <= RelayGoogleControlContract.maximumFrameBytes,
            RelayGoogleControlContract.validGeneration(generation)
        else { return }
        inbox.offer(.googleControl(generation: generation, bytes: frame))
    }

    private func enablePeerTransport() async {
        let cooldownPermits = await RelayPeerCooldown.shared.permits(configuration.channelID)
        guard peerAuthorized, peerDemanded, !peerNetworkBlocked, cooldownPermits, !peerAttempted, task != nil else {
            return
        }
        peerAttempted = true
        peerAllocation = "attempted"
        peerStartResult = nil
        localDescriptionsGenerated = 0
        localDescriptionsSent = 0
        localCandidatesGenerated = 0
        localCandidatesSent = 0
        remoteDescriptionsReceived = 0
        remoteCandidatesReceived = 0
        lastNativeState = nil
        localCandidateKinds = .init()
        remoteCandidateKinds = .init()
        retiredPeerConnectivity = [:]
        peerFailureDiagnostic = nil
        peerOpened = 0
        nativeAuthenticatedAt = nil
        directSelectedAt = nil
        peerReadyPublication.reset()
        remotePeerReady = false
        peerUsed = false
        remoteDescription = false
        remoteDescriptionAssociations.removeAll()
        candidates.removeAll()
        peerSession = UUID().uuidString.lowercased()
        do {
            let value = try peerFactory(peerSession, inbox, false, false)
            peer = value
            let trafficEpoch = peerSession
            nativeTraffic?.retire()
            nativeTraffic = ApplicationTrafficSource(
                route: .nativePeer, basis: .sctpApplicationPayload,
                observationProvider: { [weak self] in await self?.nativeTrafficObservation(epoch: trafficEpoch) })
            peerAllocation = "allocated"
            reverseNativeLifetime.renew()
            let started = value.start()
            peerStartResult = started
            setupEvent("relay.peerStarted", fields: ["resultCode": "\(started)"])
            guard started == 0 else {
                peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .nativeStart, code: Int(started))
                reverseNativeLifetime.close()
                value.close()
                peer = nil
                nativeTraffic?.retire()
                nativeTraffic = nil
                return
            }
            let epoch = peerSession
            peerTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(RelayPeerPreparation.nativeFailureSeconds)) } catch { return }
                await self?.peerExpired(epoch)
            }
        } catch {
            peerAllocation = "failed"
            peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .nativeInitialization)
            reverseNativeLifetime.close()
            peer = nil
            nativeTraffic?.retire()
            nativeTraffic = nil
        }
    }

    public func peerSetupDiagnostics() -> [String: String] {
        var fields = [
            "peerAllocation": peerAllocation,
            "localDescriptionsGenerated": "\(localDescriptionsGenerated)",
            "localDescriptionsSent": "\(localDescriptionsSent)",
            "localCandidatesGenerated": "\(localCandidatesGenerated)", "localCandidatesSent": "\(localCandidatesSent)",
            "remoteDescriptionsReceived": "\(remoteDescriptionsReceived)",
            "remoteCandidatesReceived": "\(remoteCandidatesReceived)",
            "remoteDescriptionApplied": "\(remoteDescription)",
            "channelOpenMask": "\(peerOpened)", "remoteReady": "\(remotePeerReady)",
            "readySignalPath": nativeReadyNegotiated ? "nativeControl" : "webSocket",
        ]
        fields["timeoutClaimed"] = "\(!peerExpiry.permitsReady(peerSession))"
        if let peerStartResult { fields["peerStartCode"] = "\(peerStartResult)" }
        if let lastNativeState { fields["nativeStateCode"] = "\(lastNativeState)" }
        fields.merge(localCandidateKinds.fields(prefix: "localGeneratedCandidate_")) { _, fresh in fresh }
        fields.merge(remoteCandidateKinds.fields(prefix: "remoteReceivedCandidate_")) { _, fresh in fresh }
        if let live = peer?.connectivityFields() {
            fields.merge(live) { _, fresh in fresh }
            fields["nativeSnapshotPoint"] = "live"
        } else {
            fields.merge(retiredPeerConnectivity) { _, fresh in fresh }
        }
        return fields
    }

    private func capturePeerConnectivity(_ point: String) {
        guard let fields = peer?.connectivityFields() else { return }
        retiredPeerConnectivity = fields
        retiredPeerConnectivity["nativeSnapshotPoint"] = point
    }

    public func transportSummary() -> String {
        guard secureContext.paths.current?.kind == .relayDirect, let stats = peer?.statistics(), stats.udp != 0 else {
            return L10n.render("인터넷 중계, 종단간 암호화")
        }
        let route =
            stats.local_candidate_type == 4 || stats.remote_candidate_type == 4
            ? L10n.render("UDP 중계") : L10n.render("UDP 직결")
        let timing = stats.rtt_milliseconds >= 0 ? L10n.render(", 전송 RTT \(stats.rtt_milliseconds)ms") : ""
        return route + timing + L10n.render(", 종단간 암호화")
    }

    public func transportDiagnostics() -> [String: String] {
        connectionDiagnostics().merging(secureContext.paths.diagnostics) { _, selected in selected }
    }
    private func connectionDiagnostics() -> [String: String] {
        if !RelayNativePeer.retirementIdle {
            return [
                "route": endpoint.isLocal ? "loopback-relay" : "public-relay",
                "peerSetup": "retirement-pending", "retirementAgeSeconds": String(Int(RelayNativePeer.retirementAge)),
            ]
        }
        guard peerReady, let stats = peer?.statistics() else {
            return [
                "route": endpoint.isLocal ? "loopback-relay" : "public-relay",
                "peerSetup": peer == nil ? (peerAuthorized ? "standby" : "unavailable") : "negotiating",
                "relayProtocol": String(endpoint.relayVersion),
            ]
        }
        let relayed = stats.local_candidate_type == 4 || stats.remote_candidate_type == 4
        return [
            "route": relayed ? "webrtc-relay-udp" : "webrtc-direct-udp", "peerSetup": "ready",
            "localCandidateType": String(stats.local_candidate_type),
            "remoteCandidateType": String(stats.remote_candidate_type),
            "peerRTTMilliseconds": String(stats.rtt_milliseconds),
        ]
    }

    public func lastPeerFailureDiagnostic() -> RelayTransportFailureDiagnostic? {
        peerFailureDiagnostic
    }

    public func livenessTransportDiagnostics() -> [String: String] {
        [
            "nativeReady": "\(peerReady)",
            "nativeRetired": "\(peerAllocation == "allocated" && peer == nil)",
            "nativeFailureSource": peerFailureDiagnostic?.source.rawValue ?? "none",
            "receiveResponseWritePending": "\(receiveResponseWritePending)",
        ]
    }

    public init(
        configuration: RelayConnectionConfiguration, sessionContext: RelaySessionContext? = nil,
        endpoint: RelayMacEndpoint? = nil, routeOwner: UUID? = nil,
        restartBootstrap: RelayPeerRestartBootstrap? = nil,
        retiredBootstrap: RelayRetiredBootstrapHello? = nil,
        restartClock: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now,
        initiatesRelayBootstrap: Bool = false
    ) throws {
        try self.init(
            configuration: configuration, sessionContext: sessionContext, endpoint: endpoint,
            routeOwner: routeOwner, restartBootstrap: restartBootstrap, retiredBootstrap: retiredBootstrap,
            restartClock: restartClock,
            initiatesRelayBootstrap: initiatesRelayBootstrap,
            transportFactory: { endpoint, inbox in
                try RelayWebSocketConnection(
                    url: endpoint.url, authorizationToken: configuration.authorizationToken,
                    inbox: inbox, allowsRelayControls: endpoint.relayVersion == 2)
            })
    }

    init(
        configuration: RelayConnectionConfiguration, sessionContext: RelaySessionContext? = nil,
        endpoint: RelayMacEndpoint? = nil, routeOwner: UUID? = nil,
        restartBootstrap: RelayPeerRestartBootstrap? = nil,
        retiredBootstrap: RelayRetiredBootstrapHello? = nil,
        restartClock: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now,
        initiatesRelayBootstrap: Bool = false,
        peerFactory: RelayPeerFactory? = nil,

        networkProbeCompletion: (@Sendable () async -> Void)? = nil,
        screenSharing: @escaping @Sendable () -> Bool = { RelayResourceContext.shared.activity.mirrorOpen },
        transportFactory:
            @escaping @Sendable (RelayMacEndpoint, RelayInboundQueue) throws -> any RelayWebSocketTransport
    ) throws {
        guard !configuration.localOnly else { throw RelayConfigurationError.invalidServerURL }
        self.configuration = configuration
        self.transportFactory = transportFactory
        self.screenSharing = screenSharing
        self.networkProbeCompletion = networkProbeCompletion
        self.peerFactory =
            peerFactory ?? { session, inbox, split, expiring in
                try RelayNativePeer(session: session, inbox: inbox, split: split, expiring: expiring)
            }
        self.endpoint = try endpoint ?? RelayMacEndpoint(configuration: configuration)
        let context: RelaySessionContext
        if let sessionContext {
            context = sessionContext
        } else {
            let device = PairedDevice(deviceID: nil, name: "", configuration: configuration)
            let credentials = try RelayPairingCredentials(
                device: device, commitFloor: { _ in throw ConnectionEngineError.provisioningUnconfirmed })
            context = try RelaySessionContext(credentials: credentials, owner: UUID(), route: .relay)
        }
        self.secureContext = context
        self.routeOwner = routeOwner ?? context.owner
        self.restartBootstrap = restartBootstrap
        self.restartClock = restartClock
        self.initiatesRelayBootstrap = initiatesRelayBootstrap
        if let evidence = retiredBootstrap?.take(
            configuration: configuration, context: context, routeOwner: self.routeOwner)
        {
            self.retiredBootstrap = evidence
            retiredBootstrapSessionIDs = evidence.knownSessionIDs(psk: context.credentials.psk)
        }
        session = try transportFactory(self.endpoint, socketInbox)
        context.onClose(id: closeHandlerID) {
            [weak self, paths = context.paths, relay = self.routeOwner, direct = nativeCarrierID] in
            paths.down(relay)
            paths.down(direct)
            Task {
                await self?.retireReverseRoutes()
                await self?.disconnect()
            }
        }
    }

    public func connect() throws {
        guard task == nil else { return }
        guard let session else { throw RelayWebSocketError.notConnected }
        task = session
        startMessageReader()
        startSocketReader(session, queue: socketInbox)
        setupStartedAt = V2MonotonicClock.now()
        session.observeReady { [weak self] at in Task { await self?.socketReady(at: at) } }
        reverseRelayLifetime.renew()
        if secureContext.permitsApplicationTraffic,
            secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2")
        {
            peerAuthorized = true
        }
        connectCarriers()
        session.start()
        if initiatesRelayBootstrap, secureContext.owner == routeOwner, secureContext.bootstrapRoute == .relay,
            secureContext.credentials.minimumProtocol == 2, !secureContext.ready
        {
            if endpoint.relayVersion == 1 { startBootstrapTimer() }
        }
        if endpoint.relayVersion == 2 {
            relayKeepalive = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(5))
                        try await self?.relayTick()
                    } catch { await self?.signallingTickFailed(error) }
                }
            }
        }
    }
    private func retireReverseRoutes() {
        ReverseScreenHost.retire(route: relayRouteID)
        ReverseScreenHost.retire(route: nativeRouteID)
    }

    private func startSocketReader(_ socket: any RelayWebSocketTransport, queue: RelayInboundQueue) {
        socketReader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let event = try await queue.nextArrival()
                    guard let self else { return }
                    await self.forwardSocketEvent(event, socket: socket)
                }
            } catch { await self?.signallingFailed(socket, error: error) }
        }
    }
    private func forwardSocketEvent(_ arrival: RelayInboundQueue.Arrival, socket: any RelayWebSocketTransport) {
        guard task === socket, !Task.isCancelled else { return }
        inbox.offer(arrival.event, receivedAt: arrival.receivedAt)
    }
    private func startControlSocket() {
        guard !controlAttempted, controlRetry == nil, secureContext.ready, signallingAuthenticatedAt != nil,
            let primary = task, primary.isReady, !primary.isClosed,
            endpoint.relayVersion == 1 || relayControl.ready && relayControl.peerPresent,
            secureContext.channel.negotiatedCapabilities.contains(V2Capabilities.relayControlSocket)
        else { return }
        controlAttempted = true
        let queue = RelayInboundQueue()
        do {
            let socket = try transportFactory(RelayMacEndpoint(controlFor: endpoint), queue)
            controlSocket = socket
            controlPresence = RelayControlSession()
            controlProbe = String(Int64.random(in: 1..<Int64.max))
            controlBarrier = String(Int64.random(in: 1..<Int64.max))
            controlStarted = restartClock()
            controlLastReceived = controlStarted
            controlInterval = 5
            controlIntervalStarted = controlStarted
            controlReader = Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let event = try await queue.nextArrival()
                        try await self?.forwardControlEvent(event, socket: socket)
                    }
                } catch { await self?.controlFailed(socket) }
            }
            controlMaintenance = Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let delay = try await self?.controlTick(socket) ?? 0.5
                        try await Task.sleep(for: .seconds(delay))
                    }
                } catch { if !Task.isCancelled { await self?.controlFailed(socket) } }
            }
            socket.start()
        } catch {
            setupEvent("relay.controlUnavailable")
            scheduleControlRetry()
        }
    }
    private func forwardControlEvent(_ arrival: RelayInboundQueue.Arrival, socket: any RelayWebSocketTransport)
        async throws
    {
        guard controlSocket === socket else { return }
        switch arrival.event {
        case .relayControl(let bytes):
            guard endpoint.relayVersion == 2 else { throw V2Error.invalid }
            let result = try controlPresence.receive(bytes)
            if let response = result.response {
                try await controlWriter.write(.inputControl) {
                    try await self.sendControlFrame(response, text: true, over: socket)
                }
            }
            if controlSwitching && controlPresence.ready && !controlPresence.peerPresent {
                throw RelayWebSocketError.notConnected
            }
        case .webSocket(let bytes):
            guard endpoint.relayVersion == 1 || controlPresence.ready else { throw V2Error.handshakeRequired }
            inbox.offer(.controlSocket(generation: controlProbe, bytes: bytes), receivedAt: arrival.receivedAt)
        default: throw V2Error.invalid
        }
    }
    func controlTick(_ socket: any RelayWebSocketTransport) async throws -> TimeInterval {
        guard controlSocket === socket else { throw CancellationError() }
        let now = restartClock()
        let interval: TimeInterval = screenSharing() || now - controlUsedAt < 15 ? 5 : 15
        if interval != controlInterval {
            controlInterval = interval
            controlIntervalStarted = now
        }
        guard
            controlActive
                ? now - controlLastReceived < 45
                    && now - max(controlLastReceived, controlIntervalStarted) < 3 * interval
                : now - controlStarted < 10
        else {
            throw RelayWebSocketError.notConnected
        }
        if socket.isReady, endpoint.relayVersion == 1 || controlPresence.ready && controlPresence.peerPresent {
            if !controlSwitching || controlActive {
                let ping = try V2JSON.encode(V2Ping(sequence: controlProbe))
                let channel = secureContext.channel
                try await controlWriter.write(.inputControl) {
                    try await self.sendControlFrame(channel.seal(ping, kind: .ping), over: socket)
                }
            }
            if endpoint.relayVersion == 2, let frame = try controlPresence.tick() {
                try await controlWriter.write(.inputControl) {
                    try await self.sendControlFrame(frame, text: true, over: socket)
                }
            }
        }
        return controlActive ? interval : 0.5
    }
    private func controlPong(_ sequence: String, origin: FrameOrigin) {
        guard let socket = controlSocket, let primary = task else { return }
        if origin == .controlSocket, sequence == controlProbe, !controlSwitching {
            controlSwitching = true
            let channel = secureContext.channel
            let barrier = controlBarrier
            controlBarrierWrite = Task { [weak self] in
                do {
                    try await self?.sendSocket(lane: .inputControl, over: primary) {
                        try channel.seal(V2JSON.encode(V2Ping(sequence: barrier)), kind: .ping)
                    }
                } catch { await self?.controlFailed(socket) }
            }
        } else if origin == .webSocket, sequence == controlBarrier, controlSwitching {
            controlActive = true
            controlRetryDelay = 0.5
            controlChanges.signal(0)
            setupEvent("relay.controlActive")
        }
    }
    private func retireControlSocket() {
        controlRetry?.cancel()
        controlRetry = nil
        let socket = controlSocket
        controlSocket = nil
        controlSwitching = false
        controlActive = false
        controlReader?.cancel()
        controlReader = nil
        controlMaintenance?.cancel()
        controlMaintenance = nil
        controlBarrierWrite?.cancel()
        controlBarrierWrite = nil
        controlChanges.signal(0)
        socket?.close()
    }
    private func controlFailed(_ socket: any RelayWebSocketTransport) {
        guard controlSocket === socket else { return }
        setupEvent("relay.controlUnavailable")
        retireControlSocket()
        scheduleControlRetry()
    }
    private func scheduleControlRetry() {
        controlAttempted = false
        guard controlRetry == nil, let primary = task, !primary.isClosed else { return }
        let delay = controlRetryDelay
        controlRetryDelay = min(30, delay * 2)
        controlRetry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.retryControlSocket(primary)
        }
    }
    private func retryControlSocket(_ primary: any RelayWebSocketTransport) {
        controlRetry = nil
        guard task === primary else { return }
        startControlSocket()
    }
    private func signallingTickFailed(_ error: Error) {
        guard let task else { return }
        task.close()
        signallingFailed(task, error: error)
    }
    private func signallingFailed(_ socket: any RelayWebSocketTransport, error: Error) {
        peerChanges.signal(1)
        guard task === socket, !Task.isCancelled else { return }
        retireControlSocket()
        transportCloseReason = socket.closeReason
        transportCloseDiagnostic = socket.closeDiagnostic
        relayCarrierConnected = false
        secureContext.physicalRouteClosed(routeOwner)
        guard peerReady, secureContext.permitsApplicationTraffic else {
            inbox.finish((error as? RelayWebSocketError) ?? .notConnected)
            return
        }
        guard signallingRecovery == nil else { return }
        signallingRecovery = Task { [weak self] in await self?.recoverSignalling() }
    }
    private func recoverSignalling() async {
        defer { signallingRecovery = nil }
        while !Task.isCancelled, secureContext.ready {
            do {
                try await Task.sleep(for: .seconds(signallingRecoveryDelay))
                signallingRecoveryDelay = min(5, signallingRecoveryDelay * 2)
                let queue = RelayInboundQueue()
                let socket = try transportFactory(endpoint, queue)
                controlAttempted = false
                controlRetryDelay = 0.5
                signallingAuthenticatedAt = nil
                socketReader?.cancel()
                socketInbox = queue
                session = socket
                task = socket
                relayControl = RelayControlSession()
                startSocketReader(socket, queue: queue)
                socket.observeReady { [weak self] at in Task { await self?.socketReady(at: at) } }
                socket.start()
                return
            } catch is CancellationError { return } catch { continue }
        }
    }

    public func configureWaitingBootstrap(
        gate: RelayWaitingBootstrapGate,
        started: @escaping @Sendable () -> Void
    ) {
        waitingBootstrapGate = gate
        waitingHelloStarted = started
    }

    private func startBootstrapTimer() {
        guard bootstrapTimer == nil else { return }
        let generation = UUID()
        bootstrapTimerGeneration = generation
        bootstrapTimer = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard try await self?.bootstrapTick() == true else {
                        await self?.finishBootstrapTimer(generation)
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                } catch {
                    if !Task.isCancelled {
                        await self?.retire(error as? V2Error == .handshakeTimeout ? .proactiveHelloDeadline : nil)
                    }
                    await self?.finishBootstrapTimer(generation)
                    return
                }
            }
            await self?.finishBootstrapTimer(generation)
        }
    }
    private func finishBootstrapTimer(_ generation: UUID) {
        guard bootstrapTimerGeneration == generation else { return }
        bootstrapTimer = nil
        bootstrapTimerGeneration = nil
        if endpoint.relayVersion == 2, let task, !task.isClosed,
            relayControl.ready, relayControl.peerPresent, initiatesRelayBootstrap,
            secureContext.owner == routeOwner, secureContext.bootstrapRoute == .relay,
            secureContext.credentials.minimumProtocol == 2, secureContext.channel.state == .unclassified
        {
            startBootstrapTimer()
        }
    }

    private func startWaitingBootstrapIfPermitted() {
        guard endpoint.relayVersion == 1, let task, task.isReady,
            secureContext.owner == routeOwner, secureContext.bootstrapRoute == .relay,
            secureContext.credentials.minimumProtocol == 2, secureContext.channel.state == .unclassified,
            waitingBootstrapGate?.admit(now: restartClock()) == true
        else { return }
        startBootstrapTimer()
    }

    public func bulkConnection(transferID: String) throws -> BulkTransferConnection? {
        guard secureContext.ready, secureContext.channel.negotiatedCapabilities.contains("bulkV2") else { return nil }
        return try secureContext.bulkConnection(transferID)
    }

    public func send<Payload: Codable & Sendable>(
        kind: RelayMessageKind,
        payload: Payload,
        replyTo: String? = nil,
        id: String = UUID().uuidString.lowercased(),
        progress: (@Sendable (RelayProductSendProgress) -> Void)? = nil
    ) async throws -> String {
        guard let task else { throw RelayWebSocketError.notConnected }
        guard peerReady || endpoint.relayVersion == 1 || relayControl.ready else { throw V2Error.handshakeRequired }
        let envelope = try RelayEnvelope(id: id, replyTo: replyTo, kind: kind, payload: payload)
        guard secureContext.ready else { throw V2Error.handshakeRequired }
        let channel = secureContext.channel
        if kind == .productRequest {
            let request = try envelope.decodedPayload(as: RelayProductRequestPayload.self).request
            let context = secureContext
            let lease = context.compatibilityLeaseID
            let value = try CallWireRequest.make(
                request, requestID: id, leaseID: lease,
                capabilities: Set(context.channel.negotiatedCapabilities))
            let bytes = try V2JSON.encode(value)
            try await context.paths.send(
                bytes, kind: .productRequest, maintenance: value.isMaintenance,
                progress: { carrier, completed in
                    let path: RelayProductSendProgress.Path
                    switch carrier.kind {
                    case .usb: path = .usb
                    case .lan, .wirelessADB: path = .localNetwork
                    case .relayDirect: path = .native
                    case .relayWSS: path = .webSocket
                    }
                    progress?(.init(completed ? .writeCompleted : .writeStarted, path: path))
                })
            return id
        } else if kind == .macControlReply {
            try await secureContext.paths.send(JSONEncoder().encode(envelope), kind: .macControlReply)
            return id
        }
        guard kind == .peerSignal else { throw V2Error.capabilityRequired }
        let plaintext = try JSONEncoder().encode(envelope)
        guard plaintext.count + 56 <= Self.maximumFrameBytes else { throw RelayWebSocketError.frameTooLarge }
        while self.task === task, !task.isClosed,
            !task.isReady || endpoint.relayVersion == 2 && !relayControl.ready
        {
            let revision = peerChanges.revision(1)
            try await peerChanges.waitForChange(lane: 1, after: revision)
        }
        guard self.task === task, task.isReady, !task.isClosed else { throw RelayWebSocketError.notConnected }
        try await sendSocket(lane: .inputControl, over: task) {
            try channel.seal(plaintext, kind: .peerSignal)
        }
        return envelope.id
    }

    public func receive() async throws -> RelayEnvelope {
        while true {
            let message = try await receiveMessage()
            if let envelope = message.envelope { return envelope }
            if message.record != nil { throw V2Error.capabilityRequired }
        }
    }

    public func receiveMessage() async throws -> RelayReceivedMessage {
        guard task != nil || messageReader != nil || messages.isFinished else { throw RelayWebSocketError.notConnected }
        return try await messages.next()
    }
    private func startMessageReader() {
        if messageReader == nil, task != nil {
            messageReader = Task { [weak self] in
                guard let self else { return }
                do {
                    while !Task.isCancelled {
                        let message = try await self.readMessage()
                        self.messages.offer(
                            message, lane: message.record.map { RelayTrafficLane($0.kind) } ?? .inputControl)
                    }
                } catch { self.messages.finish(error) }
            }
        }
    }

    private func readMessage() async throws -> RelayReceivedMessage {
        while task != nil {
            let frame: Data
            let origin: FrameOrigin
            let receivedAt: TimeInterval
            var sourceControlSocket: (any RelayWebSocketTransport)?
            var nativeAssociation: Int32 = 0
            var nativeLane: Int32 = -1
            if let bootstrap = restartBootstrap, endpoint.relayVersion == 1 || relayControl.ready {
                restartBootstrap = nil
                let seed = try bootstrap.take(
                    configuration: configuration, context: secureContext, routeOwner: routeOwner)
                frame = seed.0
                previousSessionIDs = seed.1
                previousHelloNonces = seed.2
                origin = .webSocket
                receivedAt = V2MonotonicClock.now()
            } else {
                let arrival = try await inbox.nextArrival()
                receivedAt = arrival.receivedAt
                switch arrival.event {
                case .relayControl(let data):
                    let result = try relayControl.receive(data)
                    if relayControl.ready { signallingRecoveryDelay = 0.5 }
                    connectCarriers()
                    peerChanges.signal(1)
                    if let response = result.response, let socket = task {
                        try await sendSocket(response, text: true, over: socket)
                    }
                    if relayControl.ready, relayControl.peerPresent, initiatesRelayBootstrap,
                        secureContext.owner == routeOwner, secureContext.bootstrapRoute == .relay,
                        secureContext.credentials.minimumProtocol == 2, secureContext.channel.state == .unclassified
                    {
                        startBootstrapTimer()
                    }
                    if result.presenceChanged { return RelayReceivedMessage(peerPresent: relayControl.peerPresent) }
                    continue
                case .webSocket(let data):
                    guard endpoint.relayVersion == 1 || relayControl.ready else { throw V2Error.handshakeRequired }
                    if firstC2FrameAt == nil {
                        firstC2FrameAt = V2MonotonicClock.now()
                        setupEvent("relay.c2FirstFrame")
                    }
                    frame = data
                    origin = .webSocket
                case .native(let event):
                    guard event.session == peerSession, peer != nil, peerExpiry.permitsReady(event.session) else {
                        continue
                    }
                    if event.kind != 5 {
                        try await lanes.enqueue(.inputControl) { [weak self] in
                            guard let self else { return }
                            do { try await self.handleNative(event) } catch {
                                await self.peerOperationFailed(error, epoch: event.session)
                            }
                        }
                        continue
                    }
                    frame = event.bytes
                    origin = .native
                    nativeAssociation = event.association
                    nativeLane = event.lane
                case .googleControl(let generation, let data):
                    guard googleControl?.generation == generation else { continue }
                    frame = data
                    origin = .googleControl(generation)
                case .controlSocket(let generation, let data):
                    guard let socket = controlSocket, generation == controlProbe else { continue }
                    frame = data
                    origin = .controlSocket
                    sourceControlSocket = socket
                }
            }
            let ownProactiveBootstrap =
                endpoint.relayVersion == 1
                && secureContext.owner == routeOwner && secureContext.bootstrapRoute == .relay
                && secureContext.channel.initiatedRelayBootstrap
            var failureStage: Int64 = 1
            var handshakeFailure: RelayHandshakeFailureDiagnostic?
            let recordKind: Int64 =
                frame.starts(with: [65, 82, 86, 50]) && frame.count >= 8
                ? Int64(frame[frame.startIndex + 7]) : 0
            do {
                guard frame.count <= Self.maximumFrameBytes else { throw RelayWebSocketError.frameTooLarge }
                if origin == .webSocket,
                    RelayLegacyBootstrap.discardsOrphanedRecord(
                        frame,
                        relayVersion: endpoint.relayVersion, state: secureContext.channel.state)
                {
                    startWaitingBootstrapIfPermitted()
                    continue
                }
                if origin == .webSocket, secureContext.channel.discardsPreviousRecord(frame) { continue }
                if origin == .webSocket, let deadline = peerConfirmationDeadline,
                    restartClock() < deadline, secureContext.ready, frame.count >= 56,
                    frame.starts(with: [65, 82, 86, 50, 2]),
                    secureContext.channel.authenticatedSessionID != V2Bytes.hex(Data(frame.dropFirst(8).prefix(16)))
                {
                    continue
                }
                if origin != .webSocket, !secureContext.ready, secureContext.channel.state != .legacyLimited {
                    throw V2Error.handshakeRequired
                }
                let wasReady = secureContext.ready
                let ownsRelay = secureContext.owner == routeOwner && secureContext.bootstrapRoute == .relay
                var pendingPhoneHello: V2Hello?
                if origin == .webSocket, (ownsRelay || wasReady), frame.starts(with: [65, 82, 72, 50]) {
                    if wasReady { failureStage = 2 }
                    if !wasReady, !previousSessionIDs.isEmpty,
                        let finished = try? V2JSON.decode(V2Finished.self, from: V2HandshakeFrame.payload(frame)),
                        finished.role == .phone,
                        let id = try? V2Bytes.unhex(finished.sessionID), previousSessionIDs.contains(id)
                    {
                        continue
                    }
                    if !wasReady, let retired = activeRetiredBootstrap(),
                        let finished = try? V2JSON.decode(V2Finished.self, from: V2HandshakeFrame.payload(frame)),
                        retired.provesRetiredFinished(
                            finished, observed: bootstrapPhoneHellos,
                            pairingID: secureContext.credentials.pairingID, psk: secureContext.credentials.psk)
                    {
                        retiredFinishedDiscards += 1
                        continue
                    }
                    if let hello = try? V2JSON.decode(V2Hello.self, from: V2HandshakeFrame.payload(frame)),
                        hello.role == .phone, hello.pairingID == secureContext.credentials.pairingID
                    {
                        if previousHelloNonces.contains(hello.nonce)
                            || secureContext.channel.authenticatedPeerHello?.nonce == hello.nonce
                        {
                            continue
                        }
                        if !wasReady { pendingPhoneHello = hello }
                        if wasReady {
                            guard hello.versions.min <= 2, hello.versions.max >= 2,
                                hello.capabilities.contains(V2Capabilities.secure)
                            else { throw V2Error.invalid }
                            var previous = previousHelloNonces
                            if let nonce = secureContext.channel.authenticatedPeerHello?.nonce {
                                previous.insert(nonce)
                            }
                            if secureContext.owner == routeOwner, secureContext.bootstrapRoute == .relay {
                                peerDemanded = false
                                try? await retirePeer()
                            }
                            secureContext.paths.requireHandshake(on: .relayWSS)
                            guard secureContext.paths.takeRequiredHandshake(on: .relayWSS) else {
                                throw V2Error.handshakeRequired
                            }
                            throw try RelayPeerRestartBootstrap(
                                hello: frame, configuration: configuration,
                                context: secureContext, previousNonces: previous, now: restartClock)
                        }
                    }
                }
                if !wasReady, frame.count >= 56, frame.starts(with: [65, 82, 86, 50, 2]) {
                    let id = Data(frame.dropFirst(8).prefix(16))
                    if previousSessionIDs.contains(id) { continue }
                    if origin == .webSocket, retiredBootstrapSessionIDs.contains(id), activeRetiredBootstrap() != nil {
                        continue
                    }
                }
                let received = try secureContext.channel.receive(frame, failureDiagnostic: &handshakeFailure)
                if received.discarded { continue }
                if let record = received.record { secureContext.countReceived(record) }
                if origin == .controlSocket {
                    guard let record = received.record, Self.controlSocketKinds.contains(record.kind) else {
                        throw V2Error.invalid
                    }
                    controlLastReceived = restartClock()
                }
                if let record = received.record, Self.splitControlKinds.contains(record.kind) {
                    controlUsedAt = restartClock()
                }
                if received.record?.kind == .close {
                    messages.offer(RelayReceivedMessage(record: received.record), lane: .inputControl)
                    secureContext.close()
                    retire(.localDisconnect)
                    return RelayReceivedMessage(record: received.record)
                }
                if let hello = pendingPhoneHello,
                    bootstrapPhoneHellos.count < RelayRetiredBootstrapHello.maximumPhoneHellos,
                    !bootstrapPhoneHellos.contains(where: { $0.nonce == hello.nonce })
                {
                    bootstrapPhoneHellos.append(hello)
                }
                if nativeAssociation == 2 {
                    guard let record = received.record, record.kind == .screenData else { throw V2Error.invalid }
                    if peer?.expiring == true {
                        let media = try GatewayMedia.decode(record.plaintext)
                        guard media.lane == 0, !media.end else { throw V2Error.invalid }
                        try IndependentH264.validateFragment(media.bytes, resourceID: media.resourceID)
                    }
                }
                if received.record != nil || received.legacyEnvelope != nil || received.tunnelRecord != nil {
                    authenticatedReceiveProgress = true
                    if origin == .native {
                        nativeAuthenticatedAt = V2MonotonicClock.now()
                        nativeAuthenticatedRecords &+= 1
                    } else if origin == .webSocket {
                        signallingAuthenticatedAt = V2MonotonicClock.now()
                        signallingRecoveryDelay = 0.5
                        peerChanges.signal(1)
                    }
                }
                failureStage = 3
                if !received.outbound.isEmpty {
                    if origin == .controlSocket, let socket = controlSocket {
                        Task { [weak self, controlWriter] in
                            guard let self else { return }
                            do {
                                for frame in received.outbound {
                                    try await controlWriter.write(.inputControl) {
                                        try await self.sendControlFrame(frame, over: socket)
                                    }
                                }
                            } catch { await self.controlFailed(socket) }
                        }
                    } else {
                        let epoch = peerSession
                        let socket = task
                        receiveResponseWrites += 1
                        do {
                            try await lanes.enqueue(.inputControl) { [weak self] in
                                await self?.flushResponses(
                                    received.outbound, origin: origin, epoch: epoch, socket: socket)
                            }
                        } catch {
                            receiveResponseWrites -= 1
                            throw error
                        }
                    }
                } else if receiveResponseWrites == 0 {
                    try secureContext.didFlushBootstrap()
                    connectCarriers()
                }
                if received.record != nil || received.legacyEnvelope != nil || received.tunnelRecord != nil {
                    peerConfirmationDeadline = nil
                    connectCarriers()
                    if origin != .controlSocket {
                        secureContext.receivedTraffic(route: origin == .native ? nativeCarrierID : routeOwner)
                        if origin == .native { peerChanges.signal(0) }
                    }
                }
                if !wasReady, secureContext.ready {
                    secureContext.receivedTraffic(route: origin == .native ? nativeCarrierID : routeOwner)
                    setupEvent(
                        "relay.c2Authenticated",
                        fields: firstC2FrameAt.map {
                            ["firstFrameToC2Ms": "\((V2MonotonicClock.now() - $0) * 1_000)"]
                        } ?? [:])
                    previousSessionIDs.removeAll()
                    clearBootstrapEvidence()
                    bootstrapTimer?.cancel()
                    bootstrapTimer = nil
                    establishmentDelivered = true
                    if secureContext.permitsApplicationTraffic,
                        secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2")
                    {
                        peerAuthorized = true
                        Task { await self.enablePeerTransport() }
                    }
                    return RelayReceivedMessage(established: true)
                }
                let attachedEstablishment = !establishmentDelivered && secureContext.ready && received.record != nil
                if attachedEstablishment { establishmentDelivered = true }
                if let pong = received.record?.message as? V2Pong {
                    controlPong(pong.sequence, origin: origin)
                    if directProbe != nil, pong.sequence == String(directProbeSequence),
                        origin == .webSocket, task?.isReady == true
                    {
                        directProbePongReceived = true
                        peerChanges.signal(0)
                    }
                    secureContext.acceptPong(pong)
                    if attachedEstablishment { return RelayReceivedMessage(established: true) }
                    continue
                }
                if let record = received.record {
                    if record.kind == .ready || record.kind == .readyAck { continue }
                    if secureContext.phoneHold {
                        if record.kind == .peerSignal { return RelayReceivedMessage(record: record) }
                        continue
                    }
                    if record.kind == .snapshot || record.kind == .event {
                        return RelayReceivedMessage(
                            receivedAt: receivedAt, record: record, established: attachedEstablishment)
                    }
                    let association = nativeAssociation
                    let lane = nativeLane
                    let peerEpoch = peerSession
                    if record.kind == .screenData {
                        try await handleRecord(
                            record, receivedAt: receivedAt, origin: origin, nativeAssociation: association,
                            nativeLane: lane, established: attachedEstablishment)
                        continue
                    }
                    try await secureContext.lanes.enqueue(RelayTrafficLane(record.kind), bytes: record.plaintext.count)
                    { [weak self] in
                        guard let self else { return }
                        do {
                            try await self.handleRecord(
                                record, receivedAt: receivedAt, origin: origin, nativeAssociation: association,
                                nativeLane: lane, established: attachedEstablishment)
                        } catch {
                            if record.kind == .peerSignal {
                                await self.peerOperationFailed(error, epoch: peerEpoch)
                            } else {
                                self.messages.finish(error)
                            }
                        }
                    }
                    continue
                }
                let decoded: RelayEnvelope?
                failureStage = 6
                if let tunnel = received.tunnelRecord {
                    decoded = try RelayTunnelWire.envelope(for: tunnel)
                } else {
                    decoded = received.legacyEnvelope
                }
                guard let envelope = decoded else { continue }
                if origin == .native { peerUsed = true }
                if origin != .webSocket && envelope.kind == .helloAcknowledged {
                    throw RelayWebSocketError.invalidEnvelope
                }
                if envelope.kind == .peerSignal {
                    guard origin == .webSocket else { throw RelayWebSocketError.invalidEnvelope }
                    let peerEpoch = peerSession
                    try await lanes.enqueue(.inputControl) { [weak self] in
                        guard let self else { return }
                        do { try await self.handleSignal(envelope) } catch {
                            await self.peerOperationFailed(error, epoch: peerEpoch)
                        }
                    }
                    continue
                }
                if case .googleControl = origin { throw RelayWebSocketError.invalidEnvelope }
                return RelayReceivedMessage(receivedAt: receivedAt, envelope: envelope)
            } catch let error as CancellationError {
                throw error
            } catch {
                if secureContext.ready, error as? V2Error == .replay { continue }
                recordReceiveFailure(
                    error, frame: frame, stage: failureStage, recordKind: recordKind,
                    handshakeFailure: handshakeFailure)
                if ownProactiveBootstrap, error as? V2Error == .handshakeTimeout {
                    retire(.proactiveHelloDeadline)
                    throw RelayWebSocketError.notConnected
                }
                if let superseded = error as? RelayPeerCandidateSuperseded {
                    guard origin == .webSocket, secureContext.owner == routeOwner,
                        secureContext.bootstrapRoute == .relay
                    else { throw V2Error.invalid }
                    throw try RelayPeerRestartBootstrap(
                        superseded: superseded, configuration: configuration,
                        context: secureContext, routeOwner: routeOwner, previousSessionIDs: previousSessionIDs,
                        previousNonces: previousHelloNonces, now: restartClock)
                }
                if error as? V2Error == .invalid {
                    receiveFailureCode = 9_200_000 + failureStage * 1_000 + recordKind
                }
                if let socket = sourceControlSocket, failureStage <= 2, error as? V2Error != .authentication,
                    error as? V2Error != .downgradeRefused
                {
                    controlFailed(socket)
                    continue
                }
                if case .googleControl(let generation) = origin,
                    let transport = googleControl, transport.generation == generation
                {
                    try await lanes.enqueue(.screenAudio) { await transport.fail() }
                    continue
                }
                throw error
            }
        }
        throw RelayWebSocketError.notConnected
    }
    private func flushResponses(
        _ frames: [Data], origin: FrameOrigin, epoch: String,
        socket: (any RelayWebSocketTransport)?
    ) async {
        var counted = true
        defer { if counted { receiveResponseWrites -= 1 } }
        do {
            for frame in frames {
                if origin == .native {
                    guard peerSession == epoch else { return }
                    try await sendPeer(frame, lane: 0)
                } else {
                    guard let socket, task === socket else { return }
                    try await sendSocket(frame, over: socket)
                }
            }
            receiveResponseWrites -= 1
            counted = false
            if receiveResponseWrites == 0 {
                try secureContext.didFlushBootstrap()
                connectCarriers()
                if secureContext.ready, !establishmentDelivered {
                    secureContext.receivedTraffic(route: origin == .native ? nativeCarrierID : routeOwner)
                    setupEvent(
                        "relay.c2Authenticated",
                        fields: firstC2FrameAt.map {
                            ["firstFrameToC2Ms": "\((V2MonotonicClock.now() - $0) * 1_000)"]
                        } ?? [:])
                    establishmentDelivered = true
                    clearBootstrapEvidence()
                    bootstrapTimer?.cancel()
                    bootstrapTimer = nil
                    if secureContext.permitsApplicationTraffic,
                        secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2")
                    {
                        peerAuthorized = true
                        Task { await self.enablePeerTransport() }
                    }
                    messages.offer(RelayReceivedMessage(established: true), lane: .inputControl)
                }
            }
        } catch {
            if origin == .native, secureContext.ready {
                await peerOperationFailed(error, epoch: epoch)
            } else if origin == .webSocket, secureContext.ready, let socket, task === socket {
                socket.close()
                signallingFailed(socket, error: error)
            } else {
                messages.finish(error)
            }
        }
    }
    private func peerOperationFailed(_ error: Error, epoch: String) async {
        guard epoch == peerSession else { return }
        if error as? V2Error == .authentication || error as? V2Error == .downgradeRefused {
            messages.finish(error)
        } else {
            try? await retirePeer()
        }
    }
    private func handleRecord(
        _ record: V2OpenedRecord, receivedAt: TimeInterval, origin: FrameOrigin,
        nativeAssociation: Int32, nativeLane: Int32, established: Bool
    ) async throws {
        var delivered = false
        defer {
            if established && !delivered {
                messages.offer(RelayReceivedMessage(established: true), lane: .inputControl)
            }
        }
        do {
            if let failure = record.message as? V2Failure,
                secureContext.receiveFailure(failure, receivedAt: receivedAt)
            {
                return
            }
            if let reply = record.message as? V2ProductReply,
                secureContext.receiveReply(reply, receivedAt: receivedAt)
            {
                return
            }
            if try secureContext.bulk.receive(record, route: origin == .native ? nativeRouteID : relayRouteID) {
                return
            }
            if record.kind == .screenControl || record.kind == .screenData,
                let reverse = reverseScreenRoute(direct: origin == .native),
                try await ReverseScreenHost.receive(
                    record, peerID: reverse.peerID, sessionID: reverse.sessionID,
                    route: reverse.routeID, capabilities: Set(secureContext.channel.negotiatedCapabilities),
                    live: reverse.live, send: reverse.send)
            {
                return
            }
            if try secureContext.gateway.receive(record, route: origin == .native ? nativeRouteID : relayRouteID) {
                secureContext.receivedMediaTraffic(record, route: origin == .native ? nativeCarrierID : routeOwner)
                return
            }
            if record.kind == .screenSignal {
                guard origin == .webSocket || origin == .controlSocket || origin == .native else {
                    throw V2Error.invalid
                }
                let envelope = try RealtimeScreenSignal.envelope(record.plaintext, sender: .phone)
                let signal = try envelope.decodedPayload(as: GoogleScreenMediaSignal.self)
                guard let id = signal.resourceID else { throw V2Error.invalid }
                guard
                    try secureContext.gateway.acceptsRealtimeSignal(
                        resourceID: id,
                        route: origin == .native ? nativeRouteID : relayRouteID)
                else { return }
                delivered = true
                messages.offer(RelayReceivedMessage(envelope: envelope, established: established), lane: .inputControl)
                return
            }
        } catch { return }
        if record.kind == .peerSignal {
            let envelope = try JSONDecoder().decode(RelayEnvelope.self, from: record.plaintext)
            if origin != .webSocket {
                let signal = try envelope.decodedPayload(as: [String: String].self)
                guard origin == .native, envelope.kind == .peerSignal,
                    RelayNativeReadySignal.permits(
                        type: signal["type"], lane: nativeLane,
                        association: nativeAssociation, negotiated: nativeReadyNegotiated)
                else { throw V2Error.invalid }
            }
            try await handleSignal(envelope)
            return
        }
        if record.kind == .ping {
            return
        }
        delivered = true
        messages.offer(
            RelayReceivedMessage(receivedAt: receivedAt, record: record, established: established),
            lane: RelayTrafficLane(record.kind))
    }
    private func recordReceiveFailure(
        _ error: Error, frame: Data, stage: Int64, recordKind: Int64,
        handshakeFailure: RelayHandshakeFailureDiagnostic?
    ) {
        let handshake = frame.starts(with: [65, 82, 72, 50])
        var subtype = "none"
        if handshake {
            let payload = try? V2HandshakeFrame.payload(frame)
            subtype =
                payload.flatMap { try? V2JSON.decode(V2Hello.self, from: $0) } != nil
                ? "hello"
                : payload.flatMap { try? V2JSON.decode(V2Finished.self, from: $0) } != nil ? "finished" : "other"
        }
        receiveFailureFields = [
            "receiveFailureStage": "\(stage)", "receiveRecordKind": "\(recordKind)",
            "receiveHandshake": subtype, "receiveFailureClass": ConnectionFailure.classify(error).rawValue,
            "receiveRestartSeed": "\(error is RelayPeerCandidateSuperseded || error is RelayPeerRestartBootstrap)",
        ]
        if let handshakeFailure { receiveFailureFields.merge(handshakeFailure.fields) { _, value in value } }
    }
    private func activeRetiredBootstrap() -> RelayRetiredBootstrapEvidence? {
        guard let retired = retiredBootstrap else { return nil }
        if retired.isFresh(restartClock()) { return retired }
        retiredBootstrap = nil
        retiredBootstrapSessionIDs.removeAll()
        return nil
    }
    private func clearBootstrapEvidence() {
        writtenRelayHello = nil
        bootstrapPhoneHellos.removeAll()
        retiredBootstrap = nil
        retiredBootstrapSessionIDs.removeAll()
    }

    private func sendSocket(_ frame: Data, text: Bool = false, over socket: any RelayWebSocketTransport) async throws {
        try await sendSocket(lane: .frame(frame), text: text, over: socket, makeFrame: { frame })
    }
    private func sendSocket(
        lane: RelayTrafficLane, text: Bool = false, over socket: any RelayWebSocketTransport,
        makeFrame: @escaping @Sendable () throws -> Data
    ) async throws {
        try await socketWriter.write(lane) {
            try await socket.send(makeFrame(), text: text)
        }
        if task === socket { relayControl.sent() }
    }
    private func sendPeer(_ frame: Data, lane: Int32, live: @escaping @Sendable () -> Bool = { true }) async throws {
        try await sendPeer(lane: lane, priority: .frame(frame), live: live, makeFrame: { frame })
    }
    private func sendPeer(
        lane: Int32, priority: RelayTrafficLane,
        live: @escaping @Sendable () -> Bool = { true },
        makeFrame: @escaping @Sendable () throws -> Data
    ) async throws {
        let epoch = peerSession
        guard let exactPeer = peer else { throw RelayWebSocketError.peerUnavailable }
        try Task.checkCancellation()
        let turns = nativeLaneTurns[priority]!
        try await turns.acquire(0)
        do {
            var lastResult: Int32 = -1
            var frameBytes = 0
            while peer === exactPeer, epoch == peerSession {
                guard live() else { throw GatewayError.closed }
                try Task.checkCancellation()
                let revision = exactPeer.writable.revision(lane)
                let attempt = try await nativeWriter.write(priority) {
                    try await self.writePeer(
                        makeFrame: makeFrame, peer: exactPeer, epoch: epoch, lane: lane, live: live)
                }
                let result = attempt.0
                frameBytes = attempt.1
                lastResult = result
                if result == 0 {
                    peerUsed = true
                    await turns.release(0)
                    return
                }
                guard result == -3 else { break }
                do {
                    try await exactPeer.writable.waitForChange(lane: lane, after: revision)
                } catch is CancellationError { throw CancellationError() } catch { break }
            }
            guard live(), peer === exactPeer, epoch == peerSession else { throw GatewayError.closed }
            let buffered = exactPeer.bufferedAmount(lane: lane)
            peerFailureDiagnostic = RelayTransportFailureDiagnostic(
                source: .nativeSend, code: Int(lastResult), lane: Int(lane),
                frameBytes: frameBytes, bufferedBytes: Int(buffered))
            if secureContext.ready, secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2") {
                try? await signal("disabled")
                guard live(), peer === exactPeer, epoch == peerSession else { throw GatewayError.closed }
                try await retirePeer()
            } else {
                await RelayPeerCooldown.shared.failed(configuration.channelID)
                inbox.finish(.peerUnavailable)
            }
            throw RelayWebSocketError.peerUnavailable
        } catch {
            await turns.release(0)
            throw error
        }
    }

    private var nativeReadyNegotiated: Bool {
        secureContext.channel.negotiatedCapabilities.contains(RelayNativeReadySignal.capability)
    }
    private func writePeer(
        makeFrame: @Sendable () throws -> Data, peer exactPeer: any RelayPeerTransport, epoch: String, lane: Int32,
        live: @Sendable () -> Bool
    ) throws -> (Int32, Int) {
        guard live(), peer === exactPeer, peerSession == epoch else { throw GatewayError.closed }
        let frame = try makeFrame()
        return (exactPeer.send(frame, lane: lane), frame.count)
    }
    private func signal(_ type: String, first: String = "", second: String = "", association: Int32? = nil) async throws
    {
        var payload = [
            "format": Self.peerTransportFormat,
            "session": peerSession, "type": type, "first": first, "second": second,
        ]
        if peer?.expiring == true { payload["videoExpiryMs"] = "100" }
        if peer?.split == true {
            payload["association"] = (association ?? 1) == 2 ? "video" : "control"
        }
        if type == "ready", nativeReadyNegotiated {
            let envelope = try RelayEnvelope(kind: .peerSignal, payload: payload)
            let plaintext = try JSONEncoder().encode(envelope)
            let channel = secureContext.channel
            try await sendPeer(
                lane: 0, priority: .inputControl,
                makeFrame: {
                    try channel.seal(plaintext, kind: .peerSignal)
                })
        } else {
            _ = try await send(kind: .peerSignal, payload: payload)
        }
    }

    private func handleNative(_ event: RelayNativeEvent) async throws {
        guard event.session == peerSession, peer != nil else { return }
        defer { peerChanges.signal(0) }
        let epoch = peerSession
        switch event.kind {
        case 1:
            localDescriptionsGenerated = min(1_000_000, localDescriptionsGenerated + 1)
            try await signal("description", first: event.first, second: event.second, association: event.association)
            if peerSession == epoch {
                localDescriptionsSent = min(1_000_000, localDescriptionsSent + 1)
                setupEvent("relay.peerDescriptionSent", fields: ["association": "\(event.association)"])
            }
        case 2:
            localCandidatesGenerated = min(1_000_000, localCandidatesGenerated + 1)
            localCandidateKinds.record(event.first)
            if peerReady, task?.isReady != true || endpoint.relayVersion == 2 && !relayControl.ready { return }
            do {
                try await signal("candidate", first: event.first, second: event.second, association: event.association)
            } catch  where peerReady && epoch == peerSession {
                setupEvent("relay.peerCandidateSendFailed")
                return
            }
            if peerSession == epoch {
                localCandidatesSent = min(1_000_000, localCandidatesSent + 1)
                if localCandidatesSent == 1 { setupEvent("relay.peerFirstCandidateSent") }
            }
        case 4:
            guard (0...3).contains(event.lane) else { return }
            let previous = peerOpened
            peerOpened |= 1 << Int(event.lane)
            if previous != peerOpened {
                setupEvent(
                    "relay.peerChannelOpened", fields: ["lane": "\(event.lane)", "channelOpenMask": "\(peerOpened)"])
            }
            if peerOpened == 15 && previous != 15 {
                let exactPeer = peer
                try await signal("ready")
                guard peerSession == epoch, let exactPeer, peer === exactPeer else { return }
                peerReadyPublication.sent(epoch: epoch, currentEpoch: peerSession)
            }
            if peerReady {
                peerTimer?.cancel()
                connectCarriers()
            }
        case 3:
            lastNativeState = event.value
            setupEvent("relay.peerState", fields: ["stateCode": "\(event.value)"])
            if event.value >= 3 {
                peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .nativeState, code: Int(event.value))
                try await retirePeer()
            }
        case 6:
            setupEvent("relay.peerChannelClosed", fields: ["lane": "\(event.lane)"])
            peerFailureDiagnostic = RelayTransportFailureDiagnostic(
                source: .nativeChannelClosed, code: Int(event.kind), lane: Int(event.lane))
            try await retirePeer()
        case 7:
            setupEvent("relay.peerChannelError", fields: ["lane": "\(event.lane)"])
            peerFailureDiagnostic = RelayTransportFailureDiagnostic(
                source: .nativeChannelError, code: Int(event.kind), lane: Int(event.lane))
            try await retirePeer()
        default: break
        }
    }

    private func handleSignal(_ envelope: RelayEnvelope) async throws {
        defer { peerChanges.signal(0) }
        let value = try envelope.decodedPayload(as: [String: String].self)
        guard value["format"] == Self.peerTransportFormat, value["session"] == peerSession else { return }
        if value["type"] == "disabled", value["first"] == "network_change" {
            guard value["association"] == nil, value["videoExpiryMs"] == nil else { throw V2Error.invalid }
            peerNetworkBlocked = false
            try await retirePeer(immediateRetry: true)
            return
        }
        guard let peer else { return }
        let association = try IndependentTransportAssociation.parse(
            value["association"], split: peer.split,
            selected: secureContext.channel.negotiatedCapabilities.contains(IndependentTransportAssociation.capability))
        guard (value["videoExpiryMs"] == "100") == peer.expiring,
            value["videoExpiryMs"] == nil || value["videoExpiryMs"] == "100"
        else { throw V2Error.invalid }
        switch value["type"] {
        case "description":
            remoteDescriptionsReceived = min(1_000_000, remoteDescriptionsReceived + 1)
            guard value["second"] == "answer", let first = value["first"], first.utf8.count <= 65_536,
                peer.description(first, type: "answer", association: association) == 0
            else {
                peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .descriptionRejected)
                try await retirePeer()
                return
            }
            remoteDescriptionAssociations.insert(association)
            setupEvent("relay.peerDescriptionApplied", fields: ["association": "\(association)"])
            remoteDescription = !peer.split || remoteDescriptionAssociations == [1, 2]
            for (candidate, mid, candidateAssociation) in candidates where candidateAssociation == association {
                guard peer.candidate(candidate, mid: mid, association: candidateAssociation) == 0 else {
                    peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .candidateRejected)
                    try await retirePeer()
                    return
                }
            }
            candidates.removeAll { $0.2 == association }
        case "candidate":
            remoteCandidatesReceived = min(1_000_000, remoteCandidatesReceived + 1)
            guard let first = value["first"], let second = value["second"],
                first.utf8.count <= 4_096, second.utf8.count <= 64
            else { throw RelayWebSocketError.invalidEnvelope }
            remoteCandidateKinds.record(first)
            if remoteCandidatesReceived == 1 { setupEvent("relay.peerFirstCandidateReceived") }
            if remoteDescriptionAssociations.contains(association) {
                if peer.candidate(first, mid: second, association: association) != 0 {
                    peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .candidateRejected)
                    try await retirePeer()
                }
            } else if candidates.count < 64 {
                candidates.append((first, second, association))
            } else {
                throw RelayWebSocketError.invalidEnvelope
            }
        case "ready":
            guard association != 2 else { throw V2Error.invalid }
            if !remotePeerReady {
                setupEvent(
                    "relay.peerRemoteReady", fields: ["path": nativeReadyNegotiated ? "nativeControl" : "webSocket"])
            }
            remotePeerReady = true
            if peerReady {
                peerTimer?.cancel()
                connectCarriers()
            }
        case "disabled":
            guard association != 2 else { throw V2Error.invalid }
            setupEvent("relay.peerRemoteDisabled")
            if value["first"] == "network_unvalidated" { peerNetworkBlocked = true }
            let preflight = value["first"] == "preflight_unavailable" && !peerUsed && peerOpened == 0
            peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .remoteDisabled)
            try await retirePeer(allowPreflightRetry: preflight, immediateRetry: value["first"] == "network_change")
        default: throw RelayWebSocketError.invalidEnvelope
        }
    }

    private func retirePeer(allowPreflightRetry: Bool = false, immediateRetry: Bool = false) async throws {
        defer { peerChanges.signal(0) }
        nativeCarrierConnected = false
        nativeAuthenticatedAt = nil
        directSelectedAt = nil
        secureContext.physicalRouteClosed(nativeCarrierID)
        reverseNativeLifetime.close()
        let used = peerUsed
        if retiredPeerConnectivity.isEmpty { capturePeerConnectivity("retirement") }
        peerReadyPublication.reset()
        peer?.close()
        peer = nil
        nativeTraffic?.retire()
        nativeTraffic = nil
        peerTimer?.cancel()
        candidates.removeAll()
        peerAttempted = false
        if immediateRetry, peerDemanded, !peerNetworkBlocked, task?.isClosed == false {
            Task { [weak self] in await self?.enablePeerTransport() }
        }
        if secureContext.ready, secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2") {

            peerUsed = false
            return
        }
        if used {
            await RelayPeerCooldown.shared.failed(configuration.channelID)
            throw RelayWebSocketError.peerUnavailable
        }
    }

    private func peerExpired(_ epoch: String) async {
        guard epoch == peerSession, peer != nil, peerExpiry.claimTimeout(epoch, alreadyReady: peerReady) else { return }
        capturePeerConnectivity("timeoutClaim")
        peerFailureDiagnostic = RelayTransportFailureDiagnostic(source: .setupTimeout)
        try? await signal("disabled")
        guard epoch == peerSession, peer != nil else { return }
        do { try await retirePeer() } catch { inbox.finish(.peerUnavailable) }
    }

    deinit {
        secureContext.removeCloseHandler(closeHandlerID)
        controlReader?.cancel()
        controlMaintenance?.cancel()
        controlBarrierWrite?.cancel()
        controlSocket?.close()
        socketReader?.cancel()
        signallingRecovery?.cancel()
        directProbe?.cancel()
        peerTimer?.cancel()
        relayKeepalive?.cancel()
        bootstrapTimer?.cancel()
        session?.close()
    }
    public nonisolated static var sessionCounts: (created: Int, invalidated: Int, active: Int) {
        RelayWebSocketConnection.counts
    }
    func resourceReferences() -> RelayWebSocketResourceReferences {
        RelayWebSocketResourceReferences(session as? RelayWebSocketConnection)
    }
    private func relayTick() async throws {
        guard signallingRecovery == nil else { return }
        if let frame = try relayControl.tick(), let socket = task {
            try await sendSocket(frame, text: true, over: socket)
        }
    }
    private func bootstrapTick() async throws -> Bool {
        guard let task else { return false }
        guard !task.isClosed else { throw RelayWebSocketError.notConnected }
        let channel = secureContext.channel
        switch channel.state {
        case .established, .legacyLimited, .draining, .closed: return false
        case .unclassified:
            if endpoint.relayVersion == 2, !relayControl.ready || !relayControl.peerPresent { return false }
            guard restartBootstrap == nil, task.isReady,
                endpoint.relayVersion == 1 || (relayControl.ready && relayControl.peerPresent)
            else { return true }
            let frames = try channel.start(initiatingRelay: true)
            lastInitialHelloSentAt = restartClock()
            peerConfirmationDeadline = restartClock() + 10
            for frame in frames { try await sendSocket(frame, over: task) }
            writtenRelayHello = frames.first.flatMap {
                try? V2JSON.decode(V2Hello.self, from: V2HandshakeFrame.payload($0))
            }
            waitingHelloStarted?()
        case .handshaking:
            let frame = try channel.retryInitialHello()
            if let frame, restartClock() - (lastInitialHelloSentAt ?? -.infinity) >= 1 {
                lastInitialHelloSentAt = restartClock()
                try await sendSocket(frame, over: task)
            }
        }
        return true
    }
    public func disconnect() { retire(.localDisconnect) }
    private func retire(_ cause: CloseCause?) {
        secureContext.removeCloseHandler(closeHandlerID)
        retireControlSocket()
        relayCarrierConnected = false
        nativeCarrierConnected = false
        socketReader?.cancel()
        socketReader = nil
        signallingRecovery?.cancel()
        signallingRecovery = nil
        directProbe?.cancel()
        directProbe = nil
        networkProbe?.task.cancel()
        networkProbe = nil
        networkProbePending = false
        controlRouteLifetime.close()
        reverseRelayLifetime.close()
        reverseNativeLifetime.close()
        screenPeerPreparation.cancel()
        if closeCause == nil, let task, !task.isClosed { closeCause = cause }
        transportCloseReason = transportCloseReason ?? task?.closeReason
        transportCloseDiagnostic = transportCloseDiagnostic ?? task?.closeDiagnostic
        if cause == .proactiveHelloDeadline, closeCause == .proactiveHelloDeadline,
            retiredHelloForSuccessor == nil, !secureContext.ready, let written = writtenRelayHello
        {
            retiredHelloForSuccessor = RelayRetiredBootstrapHello(
                macHello: written, phoneHellos: bootstrapPhoneHellos,
                capturedAt: restartClock(), configuration: configuration, pairingID: secureContext.credentials.pairingID
            )
        }
        clearBootstrapEvidence()
        restartBootstrap = nil
        previousSessionIDs.removeAll()
        previousHelloNonces.removeAll()
        bootstrapTimer?.cancel()
        bootstrapTimer = nil
        bootstrapTimerGeneration = nil
        lastInitialHelloSentAt = nil
        peerConfirmationDeadline = nil
        relayKeepalive?.cancel()
        relayKeepalive = nil
        secureContext.physicalRouteClosed(routeOwner)
        secureContext.physicalRouteClosed(nativeCarrierID)
        if secureContext.owner == routeOwner, secureContext.bootstrapRoute == .relay, !secureContext.ready {
            secureContext.close()
        }
        peerTimer?.cancel()
        peer?.close()
        peer = nil
        nativeTraffic?.retire()
        nativeTraffic = nil
        googleControl = nil
        inbox.finish(.notConnected)
        messageReader?.cancel()
        messageReader = nil
        lanes.close()
        messages.finish(RelayWebSocketError.notConnected)
        peerChanges.close()
        task?.close()
        task = nil
        session?.close()
        session = nil
    }
}

struct RelayPeerReadyPublication {
    private var publishedEpoch: String?
    mutating func reset() { publishedEpoch = nil }
    mutating func sent(epoch: String, currentEpoch: String) {
        guard epoch == currentEpoch else { return }
        publishedEpoch = epoch
    }
    func permits(_ epoch: String) -> Bool { publishedEpoch == epoch }
}
