import Foundation

public enum PhoneHoldError: Error, Sendable { case held }

public enum ConnectionEngineError: LocalizedError, Sendable, Equatable {
    case phoneUpdateRequired, insecureProvisioning, provisioningUnconfirmed, waiting, authentication, retryExhausted,
        staleObservation
    public var errorDescription: String? {
        switch self {
        case .phoneUpdateRequired: L10n.render("보안 로컬 연결을 사용하려면 폰 앱을 업데이트해 주세요.")
        case .insecureProvisioning: L10n.render("보안 키를 전달하려면 USB나 TLS 무선 디버깅 연결이 필요해요.")
        case .provisioningUnconfirmed: L10n.render("폰의 키 저장을 확인하지 못했어요. 대기 중인 페어링을 다시 시도해 주세요.")
        case .waiting: L10n.render("폰 응답을 기다리고 있어요.")
        case .authentication: L10n.render("폰 인증에 실패했어요. 페어링을 확인해 주세요.")
        case .retryExhausted: L10n.render("직접 연결을 세 번 시도했지만 연결되지 않았어요. 인터넷 중계를 선택해 주세요.")
        case .staleObservation: L10n.render("최신 폰 상태를 확인하지 못했어요. 다시 확인해 주세요.")
        }
    }
}

public final class RelayObservationAuthority: @unchecked Sendable {
    private let lock = NSLock()
    private var gate = V2ObservationGate()
    private var callStateGate = V2ObservationGate()
    public init() {}
    func bind(_ epoch: String) throws {
        try lock.withLock {
            try gate.bindAuthenticatedEpoch(epoch)
            try callStateGate.bindAuthenticatedEpoch(epoch)
        }
    }
    func consider(_ value: V2Observation, queuedMilliseconds: Int64, callState: Bool) throws -> V2ObservationDecision {
        try lock.withLock {
            if callState, value.domain == .calls {
                return try callStateGate.consider(value, elapsedSinceReceiptMs: queuedMilliseconds)
            }
            return try gate.consider(value, elapsedSinceReceiptMs: queuedMilliseconds)
        }
    }
}

public struct RelayPairingCredentials: Sendable {
    public let device: PairedDevice
    public let pairingID: String
    public let psk: Data
    public let commitFloor: @Sendable (Int) throws -> Void
    private let floor: RelayProtocolFloor
    public var minimumProtocol: Int { floor.value }
    func preserveFloor(_ minimum: Int) { floor.raise(minimum) }
    public init(device: PairedDevice, commitFloor: @escaping @Sendable (Int) throws -> Void) throws {
        var key = device.configuration.encryptionKey.replacingOccurrences(of: "-", with: "+").replacingOccurrences(
            of: "_", with: "/")
        key += String(repeating: "=", count: (4 - key.count % 4) % 4)
        guard let psk = Data(base64Encoded: key), psk.count == 32 else {
            throw RelayConfigurationError.invalidEncryptionKey
        }
        self.device = device
        self.psk = psk
        self.pairingID =
            try device.pairingID ?? V2PairingIdentity.fromLegacy(psk: psk, channelID: device.configuration.channelID)
        let floor = RelayProtocolFloor(device.minimumPeerProtocol ?? 1)
        self.floor = floor
        self.commitFloor = { minimum in
            try commitFloor(minimum)
            floor.raise(minimum)
        }
    }
}

private final class RelayProtocolFloor: @unchecked Sendable {
    private let lock = NSLock()
    private var minimum: Int
    init(_ minimum: Int) { self.minimum = minimum }
    var value: Int { lock.withLock { minimum } }
    func raise(_ value: Int) { lock.withLock { minimum = max(minimum, value) } }
}

public final class RelaySessionContext: @unchecked Sendable {
    public let bulk = BulkTransferRouter()
    public let gateway = GatewayRouter()
    let lanes = RelayLaneWorkers()
    public let channel: RelaySecureChannel
    public let owner: UUID
    public let bootstrapRoute: V2Transport
    public let credentials: RelayPairingCredentials
    private let lock = NSLock()
    private var bootstrapFlushed = false
    private var observations: RelayObservationAuthority
    private var sequence: Int64 = 0
    private var clipboardClockOffset: Int64?
    public var phoneClockOffset: Int64? { lock.withLock { clipboardClockOffset } }
    private var receivedAt: TimeInterval?
    private var confirmed = false
    private var mediaSequences: [String: UInt64] = [:]
    public let paths: PathManager
    public let physicalPriority: RelayPhysicalRoutePriority
    public var phoneHold: Bool { ready && channel.negotiatedCapabilities.contains("phoneHoldV1") }
    public var permitsApplicationTraffic: Bool { ready && !phoneHold }
    public func permitsProductAction(_ action: String) -> Bool { ready && (!phoneHold || action == "resumeSharing") }
    private var verifiedRoutes: Set<UUID> = []
    private var noCarrierTask: Task<Void, Never>?
    public func physicalRouteClosed(_ route: UUID) {
        paths.down(route)
        lock.withLock {
            verifiedRoutes.remove(route)
            if verifiedRoutes.isEmpty, noCarrierTask == nil, !retired {
                let end = ContinuousClock.now.advanced(by: .seconds(20))
                noCarrierTask = Task { [weak self] in
                    do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
                    self?.close(ifNoCarriers: true)
                }
            }
        }
    }
    private let authenticated: @Sendable (RelaySessionContext) -> Void
    public var lastAuthenticatedAt: TimeInterval? { lock.withLock { receivedAt } }
    public func receivedTraffic(route: UUID? = nil) {
        lock.withLock {
            guard !retired else { return }
            receivedAt = V2MonotonicClock.now()
            confirmed = true
            if channel.state == .established, paths.contains(route ?? owner) {
                verifiedRoutes.insert(route ?? owner)
                noCarrierTask?.cancel()
                noCarrierTask = nil
            }
        }
        paths.received(on: route ?? owner)
    }
    func receivedMediaTraffic(_ record: V2OpenedRecord, route: UUID) {
        guard record.kind == .screenData, let media = try? GatewayMedia.decode(record.plaintext),
            media.lane == 0, !media.end,
            gateway.ownsLiveResource(media.resourceID, route: route.uuidString)
        else { return }
        let existing = lock.withLock { mediaSequences[media.resourceID] == nil ? Array(mediaSequences.keys) : [] }
        let retiredIDs = existing.filter { !gateway.ownsLiveResource($0, route: route.uuidString) }
        let newer = lock.withLock {
            for id in retiredIDs { mediaSequences.removeValue(forKey: id) }
            guard !retired, mediaSequences[media.resourceID].map({ media.sequence > $0 }) ?? true else { return false }
            mediaSequences[media.resourceID] = media.sequence
            return true
        }
        if newer { paths.receivedMedia(on: route) }
    }
    private var heartbeatLease = String(repeating: "0", count: 32)
    public var compatibilityLeaseID: String { lock.withLock { heartbeatLease } }
    public func heartbeat() throws -> Data {
        let id = lock.withLock {
            sequence += 1
            return String(sequence)
        }
        return try V2JSON.encode(V2Ping(sequence: id, leaseForMs: 5_000))
    }
    public func acceptPong(_ pong: V2Pong) {
        if let id = pong.leaseID { lock.withLock { heartbeatLease = id } }
    }
    private var replies: [String: @Sendable (Result<ProductReply, Error>) -> Void] = [:]
    private var activeProductRequests = 0
    private var productRequestDrains: [UUID: @Sendable () -> Void] = [:]
    public var hasPendingProductRequests: Bool { lock.withLock { activeProductRequests > 0 } }
    public func observeProductRequestsDrained(_ observer: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let id = UUID()
        lock.withLock { productRequestDrains[id] = observer }
        return { [weak self] in _ = self?.lock.withLock { self?.productRequestDrains.removeValue(forKey: id) } }
    }
    private func finishProductRequest() {
        let observers = lock.withLock { () -> [@Sendable () -> Void] in
            activeProductRequests -= 1
            return activeProductRequests == 0 ? Array(productRequestDrains.values) : []
        }
        observers.forEach { $0() }
    }
    private var replyActions: [String: String] = [:]
    private var replyFailures: [String: RequestFailureContext] = [:]
    public func bulkConnection(_ id: String) throws -> BulkTransferConnection? {
        guard ready else { throw BulkTransferError.paused }
        guard channel.negotiatedCapabilities.contains("bulkV2") else { return nil }
        let inbox = try bulk.register(id, route: owner.uuidString)
        return BulkTransferConnection(
            transport: bootstrapRoute, inbox: inbox,
            send: { [paths] in try await paths.send($0, kind: $1) },
            close: { [bulk] in bulk.remove(id, inbox: inbox) })
    }
    public func permissionRequestTransport() throws -> PermissionRequestTransport {
        guard ready else { throw ProductError.notConnected }
        guard channel.negotiatedCapabilities.contains(PermissionRequestContract.capability) else {
            throw V2Error.capabilityRequired
        }
        let identity = PermissionRequestOwner(
            pairingID: credentials.pairingID,
            session: try MacControlV2Adapter.sessionUUID(channel.authenticatedSessionID ?? ""),
            route: owner.uuidString, deviceID: credentials.device.deviceID ?? "")
        return PermissionRequestTransport(
            owner: identity, isLive: { [weak self] in self?.ready == true },
            exchange: { [self] input in
                try await request(
                    ProductRequest(
                        action: PermissionRequestContract.action,
                        parameters: input.productParameters(targetDeviceID: identity.deviceID),
                        target: identity.deviceID), timeout: 5
                )
                .decode(PermissionRequestSnapshot.self)
            })
    }
    public func gatewayConnection() throws -> GatewayConnection {
        if phoneHold { throw PhoneHoldError.held }
        guard ready else { throw GatewayError.closed }
        return GatewayConnection(
            route: owner.uuidString, router: gateway, capabilities: Set(channel.negotiatedCapabilities),
            physicalPath: { [paths] in paths.gatewayPhysicalPath },
            observePhysicalPath: { [paths] in paths.observeGatewayPath($0) },
            logicalSessionAlive: { [weak self] in self?.ready == true },
            signalSender: { [paths] in try await paths.send($0, kind: .screenSignal) },
            send: { [paths] in try await paths.send($0, kind: .screenControl) })
    }
    public func request(_ request: ProductRequest, timeout: TimeInterval = 10) async throws -> ProductReply {
        lock.withLock { activeProductRequests += 1 }
        defer { finishProductRequest() }
        var request = request
        if request.parameters["observedAtMacMilliseconds"] != nil {
            if phoneClockOffset == nil {
                _ = try await self.request(ProductRequest(action: "status", target: request.target), timeout: timeout)
            }
            guard let offset = phoneClockOffset else { throw ConnectionEngineError.staleObservation }
            request = request.withClockOffset(offset)
        }
        guard let budget = RequestTimeBudget(timeout: min(10, timeout), now: V2MonotonicClock.now()) else {
            throw CommandRunnerError.timeout
        }
        request = ProductRequest(
            action: request.action, parameters: request.parameters, target: request.target,
            transportRequestID: request.transportRequestID ?? UUID().uuidString.lowercased())
        var delay = 0.5
        while true {
            let attemptRemaining = budget.remaining(at: V2MonotonicClock.now())
            guard attemptRemaining > 0 else { throw CommandRunnerError.timeout }
            do {
                let reply = try await requestOnce(request, timeout: attemptRemaining)
                if reply.ok || !["expired", "busy", "unavailable"].contains(reply.error ?? "") { return reply }
                RequestFailureContext.current?.mark(reply.refusalReason)
            } catch ProductError.notConnected {
                if !ready { throw ProductError.notConnected }
            }
            let remaining = budget.remaining(at: V2MonotonicClock.now())
            guard remaining > 0 else { throw CommandRunnerError.timeout }
            try await Task.sleep(for: .seconds(min(delay, remaining)))
            delay = min(5, delay * 2)
        }
    }
    private func requestOnce(_ request: ProductRequest, timeout: TimeInterval) async throws -> ProductReply {
        guard timeout > 0 else { throw CommandRunnerError.timeout }
        if phoneHold && request.action != "resumeSharing" { throw PhoneHoldError.held }
        guard ready else { throw ProductError.notConnected }
        guard request.target.isEmpty || request.target == credentials.device.deviceID else {
            throw ProductError.changedDevice
        }
        let id = request.transportRequestID ?? UUID().uuidString.lowercased()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let admitted = lock.withLock {
                    guard !retired, !Task.isCancelled else { return false }
                    let timer = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(min(10, timeout))) } catch { return }
                        self?.finishRequest(id, result: .failure(CommandRunnerError.timeout))
                    }
                    replies[id] = {
                        timer.cancel()
                        continuation.resume(with: $0)
                    }
                    replyActions[id] = request.action
                    replyFailures[id] = RequestFailureContext.current
                    return true
                }
                guard admitted else {
                    continuation.resume(throwing: Task.isCancelled ? CancellationError() : ProductError.notConnected)
                    return
                }
                Task {
                    do {
                        guard lock.withLock({ replies[id] != nil && !retired }) else { return }
                        let body = try CallWireRequest.make(
                            request, requestID: id, leaseID: compatibilityLeaseID,
                            capabilities: Set(channel.negotiatedCapabilities))
                        try await paths.send(
                            V2JSON.encode(body), kind: .productRequest,
                            while: { [weak self] in
                                self?.requestIsPending(id) == true
                            })
                    } catch { finishRequest(id, result: .failure(error)) }
                }
                if Task.isCancelled { finishRequest(id, result: .failure(CancellationError())) }
            }
        } onCancel: {
            self.finishRequest(id, result: .failure(CancellationError()))
        }
    }
    private func requestIsPending(_ id: String) -> Bool {
        lock.withLock { replies[id] != nil && !retired }
    }
    private func finishRequest(_ id: String, result: Result<ProductReply, Error>) {
        let completion = lock.withLock {
            replyActions[id] = nil
            replyFailures[id] = nil
            return replies.removeValue(forKey: id)
        }
        completion?(result)
    }
    @discardableResult public func receiveFailure(_ failure: V2Failure, receivedAt: TimeInterval) -> Bool {
        guard let id = failure.requestID,
            let reply = try? V2ProductReply(requestID: id, ok: false, code: failure.code)
        else { return false }
        return receiveReply(reply, receivedAt: receivedAt)
    }
    @discardableResult public func receiveReply(_ reply: V2ProductReply, receivedAt: TimeInterval) -> Bool {
        guard let action = lock.withLock({ replyActions[reply.requestID] }) else { return false }
        let failure = lock.withLock { replyFailures[reply.requestID] }
        do {
            finishRequest(
                reply.requestID,
                result: .success(
                    try productReply(reply, action: action, failureContext: failure, receivedAt: receivedAt)))
        } catch { finishRequest(reply.requestID, result: .failure(error)) }
        return true
    }
    private var retired = false
    private var closeHandlers: [UUID: @Sendable () -> Void] = [:]
    @discardableResult
    public func onClose(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        let runNow = lock.withLock {
            guard !retired else { return true }
            closeHandlers[id] = handler
            return false
        }
        if runNow { handler() }
        return id
    }
    public func removeCloseHandler(_ id: UUID) { _ = lock.withLock { closeHandlers.removeValue(forKey: id) } }
    public init(
        credentials: RelayPairingCredentials, owner: UUID, route: V2Transport,
        observations: RelayObservationAuthority = RelayObservationAuthority(),
        physicalPriority: RelayPhysicalRoutePriority? = nil, paths: PathManager = PathManager(),
        leaseClock: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now,
        leaseSleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        bootstrapClock: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now,
        authenticated: @escaping @Sendable (RelaySessionContext) -> Void = { _ in }
    ) throws {
        self.credentials = credentials
        self.owner = owner
        self.bootstrapRoute = route
        self.authenticated = authenticated
        self.physicalPriority = physicalPriority ?? (route == .local ? .approvedLocal : .internet)
        self.paths = paths
        self.observations = observations
        channel = try RelaySecureChannel(
            role: .mac, psk: credentials.psk,
            pairingID: credentials.pairingID, sourceEpoch: V2Bytes.hex(V2KeySchedule.freshNonce().prefix(16)),
            capabilities: [
                PhoneNumberIdentityContract.capability, V2Capabilities.relayControlSocket,
                V2Capabilities.reliableVideoLane, GoogleScreenMediaSignal.bitrateCapability,
                V2Capabilities.guardReasons, RawVideoBuffer.resumeCapability, V2Capabilities.trafficEpoch,
                "phoneHoldV1", "remoteResumeV1", "bluetoothAudioV2", "bulkV2", "callFieldsV2",
                "catalogFolderFailuresV1", "clipboardResultsV2", "contactsRevisionV2", "helperGatewayV2",
                "helperSyncV1", "helperSyncV1Minor1", "helperSyncV1Minor2", "helperSyncV1Minor3", "remoteGuardV1",
                "screenAdaptationV1", "screenResolutionV1", "updateCleanupV1", "messageFieldsV2", "mmsLimitsV2",
                "notificationFieldsV2", "notificationRetentionV1", "latencyProbeV1", "pagedLists", "secureSessionV2",
                "sequencedSnapshots", "macControlV1", "macTrackpadV1", "macMediaV1", "macNotificationsV1",
                MacControlV2Adapter.doppCapability, DoppPhoneContract.capability,
                MacControlV2Adapter.featureEnableCapability, MacControlV2Adapter.quickControlsCapability,
                "phoneMediaRangesV1", "contentSyncSettingsV1", PhoneControlContract.capability,
                PhoneADBUserEnable.capability, PhoneConnectionDebugging.capability,
                PhoneWirelessAdbRestoreConsent.capability, NativeLANPromotion.capability, "physicalRouteAttachmentV1",
                "typedDiagnostics", RealtimeScreenSignal.capability, GatewayRealtimeControl.capability,
                "compositedCaptureV1", InputCoordinateTrace.capability, ScreenVideoSuspension.capability,
                ScreenVideoSuspension.ownerCapability, IndependentH264.capability, ReverseScreenHost.capability,
                ReverseScreenHost.inputCapability, ReverseScreenHost.textCapability, V2Capabilities.relayRebootstrap,
                V2Capabilities.retainedSelfUpdate, RelayNativeReadySignal.capability,
                PermissionRequestContract.capability, V2Capabilities.macPermissionState,
            ].sorted(),
            minimumPeerProtocol: credentials.minimumProtocol, route: route,
            persistMinimumPeerProtocol: credentials.commitFloor, monotonicNow: bootstrapClock,
            requiresV2ApplicationTraffic: true)
    }
    public var ready: Bool { lock.withLock { bootstrapFlushed } && channel.state == .established }
    public var canAttachRoute: Bool { permitsApplicationTraffic && lock.withLock { confirmed } }
    public var hasPhysicalRoutes: Bool { lock.withLock { !retired && !verifiedRoutes.isEmpty } }
    public func hasPhysicalRoute(_ route: UUID) -> Bool { lock.withLock { !retired && verifiedRoutes.contains(route) } }
    public func didFlushBootstrap() throws {
        guard lock.withLock({ !retired && !bootstrapFlushed }) else { return }
        if let hello = channel.authenticatedPeerHello {
            try observations.bind(hello.sourceEpoch)
            let becameReady = lock.withLock {
                let first = !bootstrapFlushed
                bootstrapFlushed = true
                return first
            }
            if becameReady {
                _ = lock.withLock { verifiedRoutes.insert(owner) }
                authenticated(self)
            }
        }
    }
    public func consider(
        _ observation: V2Observation, receivedAt: TimeInterval = V2MonotonicClock.now(), callState: Bool = true
    ) throws -> V2ObservationDecision {
        let age = max(0, min(604_800_000, (V2MonotonicClock.now() - receivedAt) * 1_000))
        let decision = try lock.withLock { observations }.consider(
            observation, queuedMilliseconds: Int64(age), callState: callState)
        if decision == .applyFresh, observation.domain == .device, observation.delivery == .live {
            let (sent, overflow) = observation.observedAtMs.addingReportingOverflow(observation.ageAtSendMs)
            let received = Int64(Date().timeIntervalSince1970 * 1_000) - Int64(age)
            let (offset, invalid) = sent.subtractingReportingOverflow(received)
            if !overflow && !invalid { lock.withLock { clipboardClockOffset = offset } }
        }
        return decision
    }
    private func requireReadObservation(
        _ observation: V2Observation, receivedAt: TimeInterval,
        allowAgedLive: Bool = false, callState: Bool = false, failureContext: RequestFailureContext?
    ) throws -> V2ObservationDecision {
        let decision = try consider(observation, receivedAt: receivedAt, callState: callState)
        switch decision {
        case .applyFresh: return decision
        case .applyStale:
            if allowAgedLive, observation.delivery == .live { return decision }
            failureContext?.mark(observation.delivery == .live ? .observationAge : .observationCache)
        case .ignoreSequence: failureContext?.mark(.observationSequence)
        case .ignoreEpoch: failureContext?.mark(.observationEpoch)
        }
        throw ConnectionEngineError.staleObservation
    }
    private func observedReply(
        _ reply: V2ProductReply, observation: V2Observation,
        decision: V2ObservationDecision?, receivedAt: TimeInterval
    ) throws -> ProductReply {
        var adapted = try RelayProductAdapter.reply(reply)
        adapted.readEvidence = try ProductReadEvidence(
            observation: observation, decision: decision, receivedAt: receivedAt)
        return adapted
    }
    public func productReply(
        _ reply: V2ProductReply, action: String? = nil, failureContext: RequestFailureContext? = nil,
        receivedAt: TimeInterval = V2MonotonicClock.now()
    ) throws -> ProductReply {
        let value = try adaptProductReply(reply, action: action, failureContext: failureContext, receivedAt: receivedAt)
        guard let action, let data = value.data, value.ok else { return value }
        return ProductReply(
            refusalReason: value.refusalReason, ok: value.ok, error: value.error,
            data: try ClipboardClockCalibration.productPayload(data, action: action, offset: phoneClockOffset),
            readEvidence: value.readEvidence)
    }
    private func adaptProductReply(
        _ reply: V2ProductReply, action: String?, failureContext: RequestFailureContext?,
        receivedAt: TimeInterval
    ) throws -> ProductReply {
        if let code = reply.code,
            [V2ErrorCode.folder_permission_lost, .folder_missing, .folder_provider_error].contains(code)
        {
            guard action == "recent", channel.negotiatedCapabilities.contains("catalogFolderFailuresV1") else {
                throw V2Error.capabilityRequired
            }
        }
        guard reply.ok, let result = reply.result else { return try RelayProductAdapter.reply(reply) }
        if action == "clipboardSet", channel.negotiatedCapabilities.contains("clipboardResultsV2") {
            let receipt = try V2JSON.decode(V2ClipboardResult.self, from: JSONEncoder().encode(result))
            guard receipt.requestID == reply.requestID else { throw V2Error.invalid }
            guard receipt.reason == nil || receipt.outcome == .rejected else { throw V2Error.invalid }
            var body: [String: V2JSONValue] = [
                "text": .string(""), "revision": .integer(Int64(receipt.revision)!),
                "state": .string(receipt.outcome.rawValue), "outcome": .string(receipt.outcome.rawValue),
                "requestID": .string(receipt.requestID),
            ]
            if let reason = receipt.reason { body["rejectionReason"] = .string(reason.rawValue) }
            return ProductReply(ok: true, error: nil, data: try JSONEncoder().encode(body))
        }
        if action == "clipboardSet" {
            var body = result
            body.removeValue(forKey: "outcome")
            body.removeValue(forKey: "requestID")
            body.removeValue(forKey: "rejectionReason")
            return ProductReply(ok: true, error: nil, data: try JSONEncoder().encode(body))
        }
        if action == "clipboardImageFinish" {
            var body = result
            body.removeValue(forKey: "clipboardOutcome")
            if channel.negotiatedCapabilities.contains("clipboardResultsV2"), result["state"] == .string("complete") {
                body["clipboardOutcome"] = .string("applied")
            }
            return ProductReply(ok: true, error: nil, data: try JSONEncoder().encode(body))
        }
        if result["type"] == .string("page") {
            if action == "recent" {
                guard channel.negotiatedCapabilities.contains("pagedLists") else { throw V2Error.capabilityRequired }
                let page = try V2JSON.decode(V2Page.self, from: JSONEncoder().encode(result))
                guard page.requestID == reply.requestID, [.photos, .files].contains(page.observation.domain),
                    page.observation.sourceEpoch == channel.authenticatedPeerHello?.sourceEpoch
                else { throw V2Error.invalid }
                if page.complete {
                    let age = Double(page.observation.ageAtSendMs) + max(0, V2MonotonicClock.now() - receivedAt) * 1_000
                    _ = try requireReadObservation(
                        page.observation, receivedAt: receivedAt,
                        allowAgedLive: age <= 120_000, failureContext: failureContext)
                }
                return try RelayProductAdapter.reply(reply)
            }
            if ["threads", "messages", "search"].contains(action ?? "") {
                guard channel.negotiatedCapabilities.contains("pagedLists"),
                    channel.negotiatedCapabilities.contains("messageFieldsV2")
                else { throw V2Error.capabilityRequired }
                let page = try V2JSON.decode(V2Page.self, from: JSONEncoder().encode(result))
                guard page.requestID == reply.requestID, page.observation.domain == .messages,
                    page.observation.sourceEpoch == channel.authenticatedPeerHello?.sourceEpoch
                else { throw V2Error.invalid }
                let decision: V2ObservationDecision? =
                    page.complete
                    ? try requireReadObservation(
                        page.observation, receivedAt: receivedAt,
                        allowAgedLive: true, failureContext: failureContext) : nil
                return try observedReply(
                    reply, observation: page.observation, decision: decision, receivedAt: receivedAt)
            }
            guard action == "notifications", channel.negotiatedCapabilities.contains("pagedLists"),
                channel.negotiatedCapabilities.contains("notificationFieldsV2")
            else { throw V2Error.invalid }
            let page = try V2JSON.decode(V2Page.self, from: JSONEncoder().encode(result))
            guard page.requestID == reply.requestID, page.observation.domain == .notifications,
                page.observation.sourceEpoch == channel.authenticatedPeerHello?.sourceEpoch
            else { throw V2Error.invalid }
            var validation = NotificationPageAssembly()
            _ = try validation.append(page)
            let decision: V2ObservationDecision? =
                page.complete
                ? try requireReadObservation(
                    page.observation, receivedAt: receivedAt,
                    allowAgedLive: true, failureContext: failureContext) : nil
            return try observedReply(reply, observation: page.observation, decision: decision, receivedAt: receivedAt)
        }
        if result["type"] == .string("snapshot") {
            let snapshot = try V2JSON.decode(V2Snapshot.self, from: JSONEncoder().encode(result))
            let domains: [String: V2Domain] = [
                "status": .device, "watch": .device, "callState": .calls,
                "calls": .calls, "messages": .messages, "threads": .messages, "notifications": .notifications,
                "contacts": .contacts, "messageContacts": .contacts, "search": .messages,
            ]
            if let action, let expected = domains[action], snapshot.observation.domain != expected {
                throw V2Error.invalid
            }
            try CallWireObservation.validate(snapshot.payload, observation: snapshot.observation)
            let decision = try requireReadObservation(
                snapshot.observation, receivedAt: receivedAt,
                allowAgedLive: ["threads", "messages", "search", "notifications", "calls"].contains(action ?? ""),
                callState: action == "callState", failureContext: failureContext)
            if action == "notifications" {
                let value = try JSONDecoder().decode(
                    AndroidNotificationSnapshotResponse.self, from: JSONEncoder().encode(snapshot.payload))
                return ProductReply(
                    ok: true, error: nil, data: try JSONEncoder().encode(value.ordered(snapshot.observation)),
                    readEvidence: try ProductReadEvidence(
                        observation: snapshot.observation, decision: decision, receivedAt: receivedAt))
            }
            return ProductReply(
                ok: true, error: nil, data: try JSONEncoder().encode(snapshot.payload),
                readEvidence: try ProductReadEvidence(
                    observation: snapshot.observation, decision: decision, receivedAt: receivedAt))
        }
        if result["type"] == .string("callActionResult") {
            let receipt = try V2JSON.decode(V2CallActionResult.self, from: JSONEncoder().encode(result))
            guard channel.negotiatedCapabilities.contains("callFieldsV2"),
                action.flatMap({ CallWireRequest.actions[$0] }) != nil,
                receipt.requestID == reply.requestID
            else { throw V2Error.invalid }
        }
        if channel.negotiatedCapabilities.contains("sequencedSnapshots"), let action,
            ["status", "watch", "calls", "callState", "messages", "threads", "notifications", "contacts"].contains(
                action)
        {
            throw V2Error.invalid
        }
        return try RelayProductAdapter.reply(reply)
    }
    public func close() { close(ifNoCarriers: false) }
    private func close(ifNoCarriers: Bool) {
        let handlers = lock.withLock { () -> [@Sendable () -> Void]? in
            guard !retired, !ifNoCarriers || verifiedRoutes.isEmpty else { return nil }
            noCarrierTask?.cancel()
            noCarrierTask = nil
            retired = true
            bootstrapFlushed = false
            confirmed = false
            verifiedRoutes.removeAll()
            let old = Array(closeHandlers.values)
            closeHandlers.removeAll()
            return old
        }
        guard let handlers else { return }
        let pending = lock.withLock {
            let old = Array(replies.values)
            replies.removeAll()
            replyActions.removeAll()
            replyFailures.removeAll()
            return old
        }
        ReverseScreenHost.retire(route: owner.uuidString)
        lanes.close()
        bulk.close()
        gateway.close()
        channel.close()
        pending.forEach { $0(.failure(ProductError.notConnected)) }
        handlers.forEach { $0() }
    }
}

public final class RelaySessionRegistry: @unchecked Sendable {
    public static let shared = RelaySessionRegistry()
    private let lock = NSRecursiveLock()
    private var credentials: [String: RelayPairingCredentials] = [:]
    private var sessions: [String: RelaySessionContext] = [:]
    private var candidates: [String: [UUID: RelaySessionContext]] = [:]
    private var managers: [String: PathManager] = [:]
    private var ordering: [String: RelayObservationAuthority] = [:]
    private var held: [String: UUID] = [:]
    private var off: [String: UUID] = [:]
    private var offTimers: [String: DispatchSourceTimer] = [:]
    private var holdObservers: [UUID: @Sendable (String, Bool) -> Void] = [:]
    public func isPhoneHeld(deviceID: String) -> Bool {
        lock.withLock { credentials.values.contains { $0.device.deviceID == deviceID && held[$0.device.id] != nil } }
    }
    public func isPhoneOff(deviceID: String) -> Bool {
        lock.withLock { credentials.values.contains { $0.device.deviceID == deviceID && off[$0.device.id] != nil } }
    }
    public func authenticatedPhoneResumeAllowed(deviceID: String) -> Bool? {
        lock.withLock {
            guard let context = sessions.values.first(where: { $0.credentials.device.deviceID == deviceID }),
                context.phoneHold, held[context.credentials.device.id] == context.owner
            else { return nil }
            return context.channel.negotiatedCapabilities.contains("remoteResumeV1")
        }
    }
    public func phoneTurnedOff(pairingID: String, until: Date?) {
        let token = UUID()
        let result = lock.withLock {
            () -> (String, Bool, [@Sendable (String, Bool) -> Void], DispatchSourceTimer?, [RelaySessionContext])? in
            guard let value = credentials.values.first(where: { $0.pairingID == pairingID }),
                let device = value.device.deviceID
            else { return nil }
            let changed = held[value.device.id] == nil
            held[value.device.id] = token
            off[value.device.id] = token
            let pending = Array(candidates.removeValue(forKey: value.device.id)?.values ?? [:].values)
            offTimers.removeValue(forKey: value.device.id)?.cancel()
            let timer: DispatchSourceTimer?
            if let until {
                let next = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                next.schedule(wallDeadline: .now() + max(0, until.timeIntervalSinceNow))
                next.setEventHandler { [weak self] in self?.phoneOffEnded(token) }
                offTimers[value.device.id] = next
                timer = next
            } else {
                timer = nil
            }
            return (device, changed, Array(holdObservers.values), timer, pending)
        }
        guard let (device, changed, observers, timer, pending) = result else { return }
        pending.forEach { $0.close() }
        if changed { observers.forEach { $0(device, true) } }
        timer?.resume()
    }
    private func phoneOffEnded(_ token: UUID) {
        let result = lock.withLock { () -> (String, [@Sendable (String, Bool) -> Void])? in
            guard let id = off.first(where: { $0.value == token })?.key else { return nil }
            off[id] = nil
            offTimers.removeValue(forKey: id)?.cancel()
            guard held[id] == token, let device = credentials[id]?.device.deviceID else { return nil }
            held[id] = nil
            return (device, Array(holdObservers.values))
        }
        guard let (device, observers) = result else { return }
        observers.forEach { $0(device, false) }
    }
    public func observePhoneHold(_ observer: @escaping @Sendable (String, Bool) -> Void) -> @Sendable () -> Void {
        let id = UUID()
        lock.withLock { holdObservers[id] = observer }
        return { [weak self] in _ = self?.lock.withLock { self?.holdObservers.removeValue(forKey: id) } }
    }
    public func phoneResumed(deviceID: String, from context: RelaySessionContext? = nil) {
        let result = lock.withLock { () -> (RelaySessionContext?, [@Sendable (String, Bool) -> Void])? in
            guard let id = credentials.values.first(where: { $0.device.deviceID == deviceID })?.device.id,
                let owner = held[id]
            else { return nil }
            if let context, (sessions[id] !== context || context.owner != owner || !context.phoneHold) { return nil }
            held[id] = nil
            off[id] = nil
            offTimers.removeValue(forKey: id)?.cancel()
            let current = sessions[id]?.phoneHold == true ? sessions.removeValue(forKey: id) : nil
            return (current, Array(holdObservers.values))
        }
        guard let result else { return }
        result.0?.close()
        result.1.forEach { $0(deviceID, false) }
    }
    private let bootstrapClock: @Sendable () -> TimeInterval
    public init(bootstrapClock: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now) {
        self.bootstrapClock = bootstrapClock
    }
    deinit { offTimers.values.forEach { $0.cancel() } }
    public func pathManager(deviceID: String) -> PathManager {
        lock.withLock {
            if let value = managers[deviceID] { return value }
            let value = PathManager(now: bootstrapClock)
            managers[deviceID] = value
            return value
        }
    }
    public func install(_ values: [RelayPairingCredentials]) {
        let old = lock.withLock { () -> [RelaySessionContext] in
            let next = Dictionary(
                uniqueKeysWithValues: values.filter { $0.device.cleanupPending != true }.map { ($0.device.id, $0) })
            var retired: [RelaySessionContext] = []
            for id in Set(sessions.keys).union(candidates.keys).union(held.keys).union(ordering.keys).union(
                offTimers.keys)
            {
                if next[id]?.pairingID != credentials[id]?.pairingID
                    || next[id]?.device.configuration != credentials[id]?.device.configuration
                    || next[id]?.device.deviceID != credentials[id]?.device.deviceID || next[id] == nil
                {
                    held[id] = nil
                    off[id] = nil
                    ordering[id] = nil
                    offTimers.removeValue(forKey: id)?.cancel()
                    if let current = sessions.removeValue(forKey: id) { retired.append(current) }
                    retired += candidates.removeValue(forKey: id).map { Array($0.values) } ?? []
                }
            }
            for (id, value) in next { value.preserveFloor(credentials[id]?.minimumProtocol ?? 1) }
            credentials = next
            return retired
        }
        old.forEach { $0.close() }
    }
    public func retire(deviceID: String) {
        let old = lock.withLock { () -> [RelaySessionContext] in
            guard let id = credentials.values.first(where: { $0.device.deviceID == deviceID })?.device.id else {
                return []
            }
            return (sessions.removeValue(forKey: id).map { [$0] } ?? [])
                + (candidates.removeValue(forKey: id).map { Array($0.values) } ?? [])
        }
        old.forEach { $0.close() }
    }
    public func session(
        configuration: RelayConnectionConfiguration, owner: UUID, route: V2Transport, freshBootstrap: Bool = false
    ) throws -> RelaySessionContext {
        try lock.withLock {
            guard let value = credentials.values.first(where: { $0.device.configuration == configuration }) else {
                throw ConnectionEngineError.phoneUpdateRequired
            }
            return try acquire(value, owner: owner, route: route, fresh: freshBootstrap)
        }
    }
    public func localSession(serial: String, target: String = "", owner: UUID, freshBootstrap: Bool = false) throws
        -> RelaySessionContext
    {
        try lock.withLock {
            guard
                let value = credentials.values.first(where: {
                    $0.device.adbSerials.contains(serial) || (!target.isEmpty && $0.device.deviceID == target)
                })
            else { throw ConnectionEngineError.phoneUpdateRequired }
            return try acquire(
                value, owner: owner, route: .local, fresh: freshBootstrap,
                priority: serial.contains(":") || serial.hasSuffix("._adb-tls-connect._tcp")
                    ? .wirelessADB : .approvedLocal)
        }
    }
    public func pairingCredentials(deviceID: String) -> RelayPairingCredentials? {
        lock.withLock { credentials.values.first { $0.device.deviceID == deviceID } }
    }
    func localCredentials(serial: String, target: String) -> RelayPairingCredentials? {
        lock.withLock {
            credentials.values.first {
                $0.device.adbSerials.contains(serial) || (!target.isEmpty && $0.device.deviceID == target)
            }
        }
    }
    public func hasPairing(deviceID: String) -> Bool {
        lock.withLock { credentials.values.contains { $0.device.deviceID == deviceID } }
    }
    public func deviceID(pairingID: String) -> String? {
        lock.withLock { credentials.values.first { $0.pairingID == pairingID }?.device.deviceID }
    }
    func phoneResumeContext(deviceID: String) throws -> RelaySessionContext {
        try lock.withLock {
            guard let value = credentials.values.first(where: { $0.device.deviceID == deviceID }) else {
                throw ConnectionEngineError.authentication
            }
            return try RelaySessionContext(credentials: value, owner: UUID(), route: .local)
        }
    }
    public func nativeLANSession(deviceID: String, owner: UUID, freshBootstrap: Bool = false) throws
        -> RelaySessionContext
    {
        try lock.withLock {
            guard let value = credentials.values.first(where: { $0.device.deviceID == deviceID }) else {
                throw ConnectionEngineError.phoneUpdateRequired
            }
            return try acquire(value, owner: owner, route: .local, fresh: freshBootstrap, priority: .nativeLAN)
        }
    }
    private func acquire(
        _ value: RelayPairingCredentials, owner: UUID, route: V2Transport, fresh: Bool = false,
        priority: RelayPhysicalRoutePriority? = nil
    ) throws -> RelaySessionContext {
        let id = value.device.id
        if held[id] != nil && !fresh { throw PhoneHoldError.held }
        let kind: PathManager.Kind =
            switch priority {
            case .approvedLocal: .usb
            case .wirelessADB: .wirelessADB
            case .nativeLAN: .lan
            default: route == .local ? .usb : .relayWSS
            }
        if let current = sessions[id], current.ready, !fresh,
            !current.paths.takeRequiredHandshake(on: kind)
        {
            return current
        }
        if let candidate = candidates[id]?[owner] { return candidate }
        let observations = ordering[id] ?? RelayObservationAuthority()
        ordering[id] = observations
        let next = try RelaySessionContext(
            credentials: value, owner: owner, route: route,
            observations: observations, physicalPriority: priority,
            paths: pathManager(deviceID: value.device.deviceID ?? id), bootstrapClock: bootstrapClock,
            authenticated: { [weak self] in self?.authenticated($0) })
        next.onClose { [weak self, weak next] in
            guard let self, let next else { return }
            self.lock.withLock {
                if self.sessions[id] === next { self.sessions[id] = nil }
                self.candidates[id]?[owner] = nil
            }
        }
        candidates[id, default: [:]][owner] = next
        return next
    }
    private func authenticated(_ next: RelaySessionContext) {
        var holdChanged = false
        let old = lock.withLock { () -> RelaySessionContext? in
            let id = next.credentials.device.id
            guard credentials[id]?.pairingID == next.credentials.pairingID,
                candidates[id]?[next.owner] === next || sessions[id] === next
            else { return next }
            let old = sessions[id]
            sessions[id] = next
            candidates[id]?[next.owner] = nil
            holdChanged = (held[id] != nil) != next.phoneHold
            held[id] = next.phoneHold ? next.owner : nil
            if off.removeValue(forKey: id) != nil { holdChanged = true }
            offTimers.removeValue(forKey: id)?.cancel()
            return old === next ? nil : old
        }
        old?.close()
        if holdChanged, let device = next.credentials.device.deviceID,
            lock.withLock({ sessions[next.credentials.device.id] === next })
        {
            let observers = lock.withLock { Array(holdObservers.values) }
            observers.forEach { $0(device, next.phoneHold) }
        }
    }
    public func currentSession(deviceID: String) -> RelaySessionContext? {
        lock.withLock {
            sessions.values.first { $0.credentials.device.deviceID == deviceID && $0.permitsApplicationTraffic }
        }
    }
    public func isCurrent(_ context: RelaySessionContext) -> Bool {
        lock.withLock { sessions[context.credentials.device.id] === context && context.ready }
    }
    public func isCurrentAuthority(_ context: RelaySessionContext) -> Bool {
        lock.withLock { sessions[context.credentials.device.id] === context }
    }
    public func observeApprovedLocalClosure(deviceID: String, closed: @escaping @MainActor @Sendable () -> Void) -> (
        @Sendable () -> Void
    )? {
        let paths = pathManager(deviceID: deviceID)
        let id = paths.observe { carrier in if carrier?.kind != .usb { Task { @MainActor in closed() } } }
        return { paths.removeObserver(id) }
    }
}

public struct RelayReceivedMessage: Sendable {
    public var receivedAt = V2MonotonicClock.now()
    public var envelope: RelayEnvelope?
    public var record: V2OpenedRecord?
    public var established = false
    public var peerPresent: Bool?
    public var nativeLANRestartHint: RelayPeerRestartBootstrap?
}
