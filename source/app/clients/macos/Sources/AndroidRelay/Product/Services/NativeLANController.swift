import AndroidRelayCore
import Foundation
import Network

@MainActor final class NativeLANController {
    struct Endpoint {
        let routeID: UUID
        let deviceID: String
        let session: NativeLANSession
        let address: NativeLANBridgeAddress
        var status: ProductStatus
        var statusEvidence: ProductReadEvidence? = nil
    }
    typealias Factory = @MainActor (NativeLANBridgeAddress) async throws -> any LocalBridgeTransport
    private let registry: RelaySessionRegistry
    private let discovery: any NativeLANServiceDiscovering
    private let factory: Factory
    private let control: (any MacControlRequestHandling)?
    private var generation = UUID()
    private var deviceID: String?
    private var configuredPairing: RelayPairingCredentials?
    private var enabled = false
    private var retirement: Task<Void, Never>?
    private var browser: NWBrowser?
    private var networkAvailable = true
    private var networkChanges = RelayNetworkChangeGate()
    private(set) var hasUnreachableCandidate = false
    private var discoveryWaiter: CheckedContinuation<Void, Never>?
    private var pathObservation: UUID?
    private var observedKind: PathManager.Kind?
    private var observedPaths: PathManager?
    private var task: Task<Void, Never>?
    private var discoveryWakePending = false
    private var bootstrapAfterDiscovery = false
    private var statusPollNeedsRetry = false
    private var statusPoll: (route: UUID, task: Task<Data, Error>)?
    private var usbClosureWatch: (id: UUID, cancel: @Sendable () -> Void)?
    private let discoverySleep: @Sendable (Duration) async throws -> Void
    private let now: @MainActor () -> TimeInterval
    private var discoveryDelay: Task<Void, Never>?
    private var discoveryAttempt: Task<Void, Never>?
    private var lastLANPort: UInt16?
    private var reportedEndpoints: [NativeLANDiscoveredService] = []
    private var reportedStrings: [String]?
    private var reportedVersion: Int64?
    private var candidate: NativeLANSession? { didSet { candidateStatus = nil } }
    private var candidateStatus: (ProductStatus, ProductReadEvidence)?
    private var candidates = NativeLANCandidateSchedule()
    private var heldEndpoint: (session: NativeLANSession, address: NativeLANBridgeAddress)?
    var heldResumeAllowed: Bool? {
        guard let heldEndpoint, heldEndpoint.session.context.phoneHold else { return nil }
        return heldEndpoint.session.context.channel.negotiatedCapabilities.contains("remoteResumeV1")
    }
    func liftPhoneHold() async throws {
        guard enabled, let device = deviceID, heldResumeAllowed == true, let held = heldEndpoint else {
            throw ProductError.notConnected
        }
        let token = generation
        let transport: any LocalBridgeTransport
        do { transport = try await factory(held.address) } catch {
            if !Task.isCancelled { clearHeld(held.session.physicalOwner) }
            throw error
        }
        guard token == generation, device == deviceID, !Task.isCancelled else {
            await transport.close()
            throw ProductError.changedDevice
        }
        try await LocalBridgePool(registry: registry).liftPhoneHold(transport: transport, deviceID: device)
        discoveryChanged()
    }
    private(set) var endpoint: Endpoint?
    var onChange: ((Endpoint?) -> Void)?
    var onCall: ((ProductCallState, Date) -> Void)?
    var onAuthenticatedPeerClose: (@MainActor (LocalSessionCloseNotice) async -> Void)?
    init(
        registry: RelaySessionRegistry = .shared,
        discovery: any NativeLANServiceDiscovering = SystemNativeLANServiceDiscovery(),
        factory: @escaping Factory = {
            var limits = NativeLANBridgeTransport.Limits()
            limits.connectSeconds = 1
            limits.handshakeSeconds = 2
            return try await SystemNativeLANTransport.make(address: $0, limits: limits)
        },
        control: (any MacControlRequestHandling)? = nil,
        now: @escaping @MainActor () -> TimeInterval = V2MonotonicClock.now,
        discoverySleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.registry = registry
        self.discovery = discovery
        self.factory = factory
        self.control = control
        self.now = now
        self.discoverySleep = discoverySleep
    }
    private func authenticatedPeerClosed(_ notice: LocalSessionCloseNotice, route: UUID, generation token: UUID) async {
        guard enabled, token == generation,
            let endpoint, endpoint.routeID == route, endpoint.deviceID == deviceID,
            endpoint.session.context === notice.context,
            endpoint.session.physicalOwner == notice.owner, notice.isCurrent()
        else { return }
        await onAuthenticatedPeerClose?(notice)
    }
    func configure(deviceID: String?, enabled: Bool) {
        let pairing = deviceID.flatMap { registry.pairingCredentials(deviceID: $0) }
        let pairingChanged =
            pairing?.pairingID != configuredPairing?.pairingID
            || pairing?.device.configuration != configuredPairing?.device.configuration
        configuredPairing = pairing
        if pairingChanged {
            candidates.reset()
            verifiedUSBRouteLost()
        }
        guard self.deviceID != deviceID || self.enabled != enabled else { return }
        if self.deviceID != deviceID {
            lastLANPort = nil
            reportedEndpoints = []
            reportedStrings = nil
            reportedVersion = nil
        }
        stop()
        hasUnreachableCandidate = false
        self.deviceID = deviceID
        self.enabled = enabled
        guard enabled, deviceID != nil else { return }
        let token = generation
        if let deviceID {
            let paths = registry.pathManager(deviceID: deviceID)
            observedPaths = paths
            observedKind = paths.current?.kind
            pathObservation = paths.observe { [weak self] carrier in
                Task { @MainActor in
                    guard let self, self.observedPaths === paths, self.observedKind != carrier?.kind else { return }
                    self.observedKind = carrier?.kind
                    self.verifiedUSBRouteLost()
                }
            }
        }
        if discovery is SystemNativeLANServiceDiscovery {
            let browser = NWBrowser(
                for: .bonjour(type: RelayIdentity.current.discoveryType, domain: "local."), using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] _, _ in
                Task { @MainActor in self?.discoveryChanged() }
            }
            self.browser = browser
            browser.start(queue: DispatchQueue(label: "local.androidrelay.lan-discovery-events"))
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == token else { return }
                self.discoveryWakePending = false
                await self.step(generation: token)
                guard self.generation == token, !Task.isCancelled else { return }
                if self.discoveryWakePending {
                    self.discoveryWakePending = false
                    continue
                }
                let delay: TimeInterval?
                if self.statusPollNeedsRetry {
                    delay = 1
                } else if self.endpoint == nil, self.hasUnreachableCandidate,
                    let retry = self.candidates.nextRecoveryDelay(now: self.now())
                {
                    delay = retry
                } else {
                    delay =
                        self.endpoint == nil && self.heldEndpoint == nil
                        ? TransportProbeSchedule.fallbackDelay(
                            hasSignal: self.networkAvailable,
                            hasBestPath: self.observedPaths?.current?.kind == .usb) : nil
                }
                guard let delay else {
                    await withCheckedContinuation { self.discoveryWaiter = $0 }
                    continue
                }
                let interval: Duration = .seconds(delay)
                let sleep = self.discoverySleep
                let waiting = Task<Void, Never> { do { try await sleep(interval) } catch {} }
                self.discoveryDelay = waiting
                await withTaskCancellationHandler {
                    await waiting.value
                } onCancel: {
                    waiting.cancel()
                }
                if self.generation == token {
                    self.discoveryDelay = nil
                    self.discoveryWakePending = false
                }
            }
        }
    }
    func stop() {
        let running = task
        let earlier = retirement
        browser?.cancel()
        browser = nil
        if let pathObservation { observedPaths?.removeObserver(pathObservation) }
        pathObservation = nil
        observedPaths = nil
        discoveryWaiter?.resume()
        discoveryWaiter = nil
        generation = UUID()
        task?.cancel()
        task = nil
        statusPollNeedsRetry = false
        statusPoll?.task.cancel()
        statusPoll = nil
        refreshGate.discardPending()
        usbClosureWatch?.cancel()
        usbClosureWatch = nil
        discoveryDelay?.cancel()
        discoveryDelay = nil
        discoveryWakePending = false
        enabled = false
        bootstrapAfterDiscovery = false
        candidates.reset()
        discoveryAttempt?.cancel()
        let old = endpoint?.session
        let pending = candidate
        let held = heldEndpoint?.session
        endpoint = nil
        candidate = nil
        heldEndpoint = nil
        old?.retirePhysicalRoute()
        pending?.retirePhysicalRoute()
        onChange?(nil)
        retirement = Task {
            await earlier?.value
            await pending?.close()
            await old?.close()
            await held?.close()
            await running?.value
        }
    }
    func verifiedUSBRouteLost() {
        guard enabled, task != nil, !discoveryWakePending else { return }
        discoveryWakePending = true
        discoveryDelay?.cancel()
        discoveryWaiter?.resume()
        discoveryWaiter = nil
    }
    func refresh() async { await step(generation: generation) }
    func observePhoneAddresses(_ values: [String]?, deviceID: String) {
        guard self.deviceID == deviceID, let values, values != reportedStrings, values.count <= 16 else { return }
        reportedStrings = values
        observeReportedEndpoints(SystemNativeLANServiceDiscovery.reportedEndpoints(values), deviceID: deviceID)
    }
    func observePhoneVersion(_ version: Int64?, deviceID: String) {
        guard self.deviceID == deviceID, let version else { return }
        defer { reportedVersion = version }
        guard let reportedVersion, reportedVersion != version else { return }
        candidates.peerVersionChanged()
        verifiedUSBRouteLost()
    }
    func observeReportedEndpoints(_ values: [NativeLANDiscoveredService], deviceID: String) {
        guard self.deviceID == deviceID, values.count <= 64, values != reportedEndpoints else { return }
        reportedEndpoints = values
        candidates.discoveryChanged()
        verifiedUSBRouteLost()
    }
    func discoveryChanged() {
        bootstrapAfterDiscovery = true
        candidates.discoveryChanged()
        verifiedUSBRouteLost()
    }
    func networkChanged(available: Bool? = nil, route: String? = nil) {
        let available = available ?? networkAvailable
        networkAvailable = available
        if let reportedStrings {
            reportedEndpoints = SystemNativeLANServiceDiscovery.reportedEndpoints(reportedStrings)
        }
        hasUnreachableCandidate = false
        candidates.networkChanged(
            routeChanged: route.map { networkChanges.observe(available: available, route: $0) } ?? false)
        discoveryAttempt?.cancel()
        if let active = endpoint, !active.address.isOnLink { clear(active.routeID) }
        if let held = heldEndpoint, !held.address.isOnLink { clearHeld(held.session.physicalOwner) }
        verifiedUSBRouteLost()
    }
    func permissionMayHaveChanged() {
        candidates.permissionMayHaveChanged()
        verifiedUSBRouteLost()
    }
    private let refreshGate = CoalescingRefreshGate()
    private func step(generation token: UUID) async {
        guard enabled, let deviceID, token == generation else { return }
        guard refreshGate.begin(token) else { return }
        defer {
            if let next = refreshGate.finish(token), next == generation, enabled {
                Task { [weak self] in await self?.step(generation: next) }
            }
        }
        if let held = heldEndpoint {
            if held.session.context.phoneHold { return }
            clearHeld(held.session.physicalOwner)
        }
        if let current = endpoint, !current.session.context.permitsApplicationTraffic { clear(current.routeID) }
        if let current = endpoint {
            do {
                let poll = Task {
                    try await current.session.product(
                        ProductRequest(
                            action: "status",
                            parameters: MacPeerStatus.parameters(battery: nil, authenticatedV2: true), target: deviceID),
                        timeout: 5)
                }
                statusPoll = (current.routeID, poll)
                defer { if statusPoll?.route == current.routeID { statusPoll = nil } }
                let bytes = try await withTaskCancellationHandler {
                    try await poll.value
                } onCancel: {
                    poll.cancel()
                }
                let read = try JSONDecoder().decode(ProductReply.self, from: bytes).decode(
                    ObservedProductRead<ProductStatus>.self)
                let status = read.value
                guard token == generation, endpoint?.routeID == current.routeID else { return }
                guard status.deviceID == deviceID else { throw ProductError.changedDevice }
                statusPollNeedsRetry = false
                endpoint?.status = status
                endpoint?.statusEvidence = read.evidence
                onChange?(endpoint)
                return
            } catch {
                if token != generation || Task.isCancelled { return }
                guard endpoint == nil || endpoint?.routeID == current.routeID else { return }
                if case ProductError.changedDevice = error {
                    current.session.context.close()
                } else if endpoint != nil, current.session.context.ready {
                    statusPollNeedsRetry = ConnectionFailure.classify(error) == .transport
                    if statusPollNeedsRetry {
                        discoveryWaiter?.resume()
                        discoveryWaiter = nil
                    } else {
                        ProductDiagnostics.shared.recordNativeLANFailure(
                            LocalBridgeFailure(stage: .statusPoll, error: error))
                    }
                    return
                }
                if endpoint != nil {
                    ProductDiagnostics.shared.recordNativeLANFailure(
                        LocalBridgeFailure(stage: .statusPoll, error: error))
                    clear(current.routeID)
                }
            }
        }
        guard networkAvailable else { return }
        let attempt = Task { await discover(deviceID: deviceID, generation: token) }
        discoveryAttempt = attempt
        await withTaskCancellationHandler {
            await attempt.value
        } onCancel: {
            attempt.cancel()
        }
        discoveryAttempt = nil
    }
    private func discover(deviceID: String, generation token: UUID) async {
        let discovery = self.discovery
        let browsing = Task { await discovery.services() }
        var attempted = Set<String>()
        defer { browsing.cancel() }
        if !reportedEndpoints.isEmpty,
            await tryDiscovered(
                reportedEndpoints, deviceID: deviceID, generation: token, completeDiscovery: false,
                attempted: &attempted)
        {
            return
        }
        var services = reportedEndpoints + (await browsing.value)
        if let port = lastLANPort, let gateway = SystemNativeLANServiceDiscovery.gateway(port: port) {
            services.append(gateway)
        }
        guard token == generation, !Task.isCancelled else { return }
        _ = await tryDiscovered(
            services, deviceID: deviceID, generation: token, completeDiscovery: true, attempted: &attempted)
    }
    private func tryDiscovered(
        _ services: [NativeLANDiscoveredService], deviceID: String, generation token: UUID,
        completeDiscovery: Bool, attempted: inout Set<String>
    ) async -> Bool {
        guard token == generation, !Task.isCancelled else { return true }
        let phoneKeys = Set(services.filter { $0.instance != "gateway" }.map(\.key))
        let gatewayKeys = Set(services.filter { $0.instance == "gateway" }.map(\.key)).subtracting(phoneKeys)
        let selected = candidates.select(
            services.map(\.key), now: now(), limit: services.count,
            completeDiscovery: completeDiscovery, deferred: gatewayKeys)
        for key in selected {
            guard attempted.insert(key).inserted else { continue }
            guard let hint = services.first(where: { $0.key == key }) else { continue }
            var session: NativeLANSession?
            var pendingTransport: (any LocalBridgeTransport)?
            do {
                let transport = try await factory(hint.address)
                pendingTransport = transport
                guard token == generation, !Task.isCancelled else {
                    await transport.close()
                    return true
                }
                let route = UUID()
                let next = try NativeLANSession(
                    registry: registry, deviceID: deviceID, owner: route, transport: transport, macControl: control,
                    freshBootstrap: registry.isPhoneHeld(deviceID: deviceID)
                        || (bootstrapAfterDiscovery && registry.pathManager(deviceID: deviceID).current == nil),
                    onStatus: { [weak self] status, evidence in
                        await self?.statusChanged(status, evidence: evidence, route: route, generation: token)
                    },
                    onCall: { [weak self] observation in await self?.call(observation, generation: token) },
                    onDiagnostic: { [weak self] value in await self?.diagnostic(value, route: route, generation: token)
                    },
                    failureObserver: { ProductDiagnostics.shared.recordNativeLANFailure($0) },
                    physicalCloseObserver: { [weak self] in await self?.physicalClosed(route, generation: token) },
                    peerCloseObserver: { [weak self] notice in
                        await self?.authenticatedPeerClosed(notice, route: route, generation: token)
                    })
                session = next
                candidate = next
                pendingTransport = nil
                try await next.start()
                guard token == generation, !Task.isCancelled else {
                    await next.close()
                    return true
                }
                if next.context.phoneHold {
                    candidate = nil
                    bootstrapAfterDiscovery = false
                    hasUnreachableCandidate = false
                    candidates.succeeded(hint.key)
                    heldEndpoint = (next, hint.address)
                    lastLANPort = hint.address.port
                    onChange?(nil)
                    return true
                }
                let status: ProductStatus
                let evidence: ProductReadEvidence?
                let statusDeadline = now() + 15
                while true {
                    guard now() < statusDeadline else { throw ProductError.notConnected }
                    do {
                        let data = try await next.product(
                            ProductRequest(
                                action: "status",
                                parameters: MacPeerStatus.parameters(battery: nil, authenticatedV2: true),
                                target: deviceID), timeout: min(5, statusDeadline - now()))
                        let read = try JSONDecoder().decode(ProductReply.self, from: data).decode(
                            ObservedProductRead<ProductStatus>.self)
                        guard read.value.deviceID == deviceID else { throw ConnectionEngineError.authentication }
                        if let pushed = candidateStatus, let polled = read.evidence,
                            pushed.1.observation.sourceEpoch == polled.observation.sourceEpoch,
                            Int64(pushed.1.observation.sequence)! > Int64(polled.observation.sequence)!
                        {
                            (status, evidence) = pushed
                        } else {
                            (status, evidence) = (read.value, read.evidence)
                        }
                        break
                    } catch {
                        if case ConnectionEngineError.staleObservation = error, let pushed = candidateStatus {
                            (status, evidence) = pushed
                            break
                        }
                        guard token == generation, !Task.isCancelled, next.context.ready,
                            next.context.hasPhysicalRoute(route), ConnectionFailure.classify(error) == .transport,
                            now() < statusDeadline
                        else { throw error }
                        try await Task.sleep(for: .seconds(min(0.5, statusDeadline - now())))
                    }
                }
                guard token == generation, !Task.isCancelled else {
                    await next.close()
                    return true
                }
                guard status.connected, next.context.hasPhysicalRoute(route) else { throw ProductError.notConnected }
                candidate = nil
                bootstrapAfterDiscovery = false
                hasUnreachableCandidate = false
                candidates.succeeded(hint.key)
                lastLANPort = hint.address.port
                endpoint = Endpoint(
                    routeID: route, deviceID: deviceID, session: next, address: hint.address, status: status,
                    statusEvidence: evidence)
                next.context.onClose { [weak self] in
                    Task { @MainActor in
                        guard let self, self.generation == token else { return }
                        self.physicalClosed(route, generation: token)
                    }
                }
                onChange?(endpoint)
                if status.callsReady, status.policy["calls"] == true {
                    Task { [weak self] in
                        await self?.readInitialCall(session: next, route: route, generation: token, device: deviceID)
                    }
                }
                return true
            } catch {
                let failure = ConnectionFailure.classify(error)
                var refused = false
                if case NativeLANBridgeError.closed = error, session?.context.ready == false { refused = true }
                if failure.isPermanent, let session, session.context.owner == session.physicalOwner {
                    session.context.close()
                }
                await session?.close()
                await pendingTransport?.close()
                candidate = nil
                guard token == generation, !Task.isCancelled else { return true }
                candidates.failed(hint.key, now: now(), failure: failure, refused: refused)
                hasUnreachableCandidate = true
                onChange?(nil)
            }
        }
        return false
    }
    private func readInitialCall(session: NativeLANSession, route: UUID, generation token: UUID, device: String) async {
        guard token == generation, endpoint?.routeID == route else { return }
        do {
            let data = try await session.product(ProductRequest(action: "callState", target: device), timeout: 5)
            let read = try JSONDecoder().decode(ProductReply.self, from: data).decode(
                ObservedProductRead<ProductCallState>.self)
            guard !Task.isCancelled, token == generation, endpoint?.routeID == route,
                endpoint?.deviceID == device, let evidence = read.evidence,
                evidence.decision == .applyFresh, evidence.observation.domain == .calls,
                evidence.observation.delivery == .live, SnapshotFreshness(evidence: evidence).isFresh()
            else { return }
            onCall?(read.value, Date(timeIntervalSince1970: Double(evidence.observation.observedAtMs) / 1_000))
        } catch {}
    }
    private func diagnostic(_ value: V2Diagnostic, route: UUID, generation token: UUID) {
        guard token == generation else { return }
        let source = endpoint?.routeID == route ? endpoint?.session : candidate
        guard let source, source.physicalOwner == route, source.context.permitsApplicationTraffic,
            registry.isCurrent(source.context)
        else { return }
        ProductDiagnostics.shared.record(value)
    }
    private func clear(_ exact: UUID) {
        guard endpoint?.routeID == exact else { return }
        statusPollNeedsRetry = false
        if statusPoll?.route == exact { statusPoll?.task.cancel() }
        let old = endpoint?.session
        endpoint = nil
        old?.retirePhysicalRoute()
        onChange?(nil)
        verifiedUSBRouteLost()
        let earlier = retirement
        retirement = Task {
            await earlier?.value
            await old?.close()
        }
    }
    private func clearHeld(_ route: UUID) {
        guard let held = heldEndpoint, held.session.physicalOwner == route else { return }
        heldEndpoint = nil
        onChange?(nil)
        verifiedUSBRouteLost()
        let earlier = retirement
        retirement = Task {
            await earlier?.value
            await held.session.close()
        }
    }
    private func physicalClosed(_ route: UUID, generation token: UUID) {
        guard token == generation else { return }
        clearHeld(route)
        clear(route)
    }
    private func statusChanged(
        _ status: ProductStatus, evidence: ProductReadEvidence, route: UUID, generation token: UUID
    ) {
        guard token == generation, status.deviceID == deviceID else { return }
        if candidate?.physicalOwner == route {
            candidateStatus = (status, evidence)
            return
        }
        guard endpoint?.routeID == route else { return }
        endpoint?.status = status
        endpoint?.statusEvidence = evidence
        onChange?(endpoint)
    }
    private func call(_ observation: LocalCallObservation, generation token: UUID) {
        guard token == generation, observation.deviceID == deviceID,
            let state = try? observation.accept()
        else { return }
        onCall?(state, observation.observedAt)
    }
}
