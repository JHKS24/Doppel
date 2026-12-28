import AndroidRelayCore
import AppKit
import Combine
import CoreWLAN
import Foundation
import Network
import Security

extension RelayNetworkIdentity {
    static func route(for path: NWPath) -> (key: String, remembersScreen: Bool) {
        let wifi = path.usesInterfaceType(.wifi)
        let ssid = wifi ? CWWiFiClient.shared().interface()?.ssid() : nil
        return route(
            interfaces: path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map(\.name),
            gateways: path.gateways.map { String(describing: $0) },
            wifi: wifi, ssid: ssid)
    }

    static func route(interfaces: [String], gateways: [String], wifi: Bool, ssid: String?) -> (
        key: String, remembersScreen: Bool
    ) {
        let remembersScreen = !wifi || ssid?.isEmpty == false || (!interfaces.isEmpty && !gateways.isEmpty)
        return (key(interfaces: interfaces, gateways: gateways, authorizedSSID: ssid), remembersScreen)
    }
}

struct MobileConnectionScope: Equatable, Sendable {
    let generation: UUID
    let client: ObjectIdentifier
}

@MainActor
final class MobileDataController: ProductObservable, PhoneUtilityRequestTransport, GatewayScreenRouteProviding {
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    let uiPublication = ProductUIPublication()
    enum State: Equatable {
        case unconfigured
        case pairing
        case connecting
        case connected(String)
        case waiting(lastSeen: Date?)
        case reconnecting
        case failed(String)

        var label: String {
            switch self {
            case .unconfigured: L10n.render("설정 필요")
            case .pairing: L10n.render("폰에 보안 키 전달 중")
            case .connecting: L10n.render("인터넷으로 연결 중")
            case .waiting(let date):
                if let date {
                    L10n.render("폰 응답 대기 중. 마지막 응답 \(PhoneGap.moment(date))")
                } else {
                    L10n.render("폰 응답을 기다리고 있어요.")
                }
            case .connected(let name): L10n.render("연결됨, \(name)")
            case .reconnecting: L10n.render("연결이 끊겨 자동으로 다시 연결하는 중")
            case .failed(let text): text
            }
        }

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    @ProductPublished private(set) var state: State = .unconfigured {
        didSet {
            automaticReads.readinessChanged()
            if oldValue != state { automaticReadOwner?.internetStateChanged() }
        }
    }
    weak var automaticReadOwner: ProductService?
    private lazy var standaloneAutomaticReads = AutomaticReadCoordinator(
        isReady: { [weak self] in
            self?.automaticReadsAreReady == true
        },
        recover: { [weak self] in
            guard let self else { throw MobileDataError.notConnected }
            try await recoverAutomaticReadiness()
        })
    var automaticReads: AutomaticReadCoordinator { automaticReadOwner?.automaticReads ?? standaloneAutomaticReads }
    var automaticReadsAreReady: Bool {
        state.isConnected && productStatus != nil && client?.secureContext.ready == true
    }
    var authenticatedProductStatus: ProductStatus? { automaticReadsAreReady ? productStatus : nil }
    private var waitingReadProbe: (id: UUID, generation: UUID, task: Task<Void, Error>)?
    func recoverWaitingAutomaticReadiness() async throws {
        if automaticReadsAreReady { return }
        guard isWaiting, preferences.policy.connectionPermitted,
            let deviceID, !sessionRegistry.isPhoneHeld(deviceID: deviceID),
            profileID == pairings.main?.id, deviceID == pairings.main?.deviceID,
            client?.secureContext.ready == true
        else { throw MobileDataError.notConnected }
        if let probe = waitingReadProbe, probe.generation == connectionGeneration {
            try await probe.task.value
            try Task.checkCancellation()
            return
        }
        let id = UUID()
        let generation = connectionGeneration
        let task = Task { try await recoverAutomaticReadiness() }
        waitingReadProbe = (id, generation, task)
        defer { if waitingReadProbe?.id == id { waitingReadProbe = nil } }
        try await task.value
        try Task.checkCancellation()
        guard generation == connectionGeneration else { throw ProductError.changedDevice }
    }
    func ensureAutomaticReadiness() async throws {
        try Task.checkCancellation()
        guard automaticReadsAreReady else { throw MobileDataError.notConnected }
    }

    func recoverAutomaticReadiness() async throws {
        guard let client, profileID == pairings.main?.id, deviceID == pairings.main?.deviceID else {
            throw MobileDataError.notConnected
        }
        let generation = connectionGeneration
        let context = RequestFailureContext()
        do {
            let status: ProductStatus = try await RequestFailureContext.$current.withValue(context) {
                let reply = try await requestReply(
                    ProductRequest(action: "status", target: deviceID ?? ""), client: client)
                return try reply.decode(ProductStatus.self)
            }
            try Task.checkCancellation()
            guard generation == connectionGeneration, self.client === client else { throw CancellationError() }
            apply(status, source: client)
        } catch {
            if !(error is CancellationError) {
                diagnostics.recordRequestFailure(error, action: "status", automatic: true, context: context)
            }
            throw error
        }
    }
    struct RetrySchedule: Equatable {
        let at: Date
        let attempt: Int
        let reason: ConnectionFailure
    }
    @ProductPublished private(set) var waitingToRetry: RetrySchedule?
    enum PresenceEvidence: Equatable {
        case unknown, authenticated, waitingForProbe, relayPeerAbsent
    }
    private(set) var presenceEvidence: PresenceEvidence = .unknown
    private(set) var lastAuthenticatedPhoneAt: Date?
    private let relayClock: @Sendable () -> TimeInterval
    private let rebootstrapDefaults: UserDefaults
    private let makeRelayClient:
        @MainActor (RelaySessionContext, RelayMacEndpoint, UUID, RelayPeerRestartBootstrap?, Bool) throws ->
            RelayWebSocketClient
    private let configureWaitingClient:
        @MainActor (RelayWebSocketClient, RelayWaitingBootstrapGate, ProductDiagnostics) async -> Void
    private let retrySleep: @MainActor (TimeInterval) async throws -> Void
    private let relayMaintenanceSleep: @MainActor (TimeInterval) async throws -> Void
    private let sessionRegistry: RelaySessionRegistry
    @ProductPublished private(set) var helperPreparationFailure: ScreenOperationFailure?
    private let diagnostics: ProductDiagnostics
    private let prepareScreenPeer: @MainActor (RelayWebSocketClient) async throws -> Void
    private let prepareUSBScreenHelper:
        @MainActor (URL, String, String, @escaping @Sendable () async throws -> Void) async throws -> Void
    @ProductPublished private(set) var messageID: ProductConnectionMessage?
    @ProductPublished private(set) var message = L10n.render("설정 전") {
        didSet { messageID = nil }
    }
    static func failedState(_ error: Error) -> State {
        let failure =
            ConnectionFailure.classify(error) == .authentication ? ConnectionEngineError.authentication : error
        return .failed(failure.localizedDescription)
    }
    private func publishFailure(_ error: Error) {
        message = error.localizedDescription
        messageID = (error as? MobileDataError)?.messageID
    }
    @ProductPublished private(set) var isBusy = false
    @ProductPublished private(set) var isReceivingClipboard = false
    @ProductPublished private(set) var isWakingDisplay = false
    private lazy var clipboardReceive = ClipboardReceiveOperation { [weak self] in
        self?.isReceivingClipboard = $0
    }
    @ProductPublished private(set) var screenProblem: String?
    typealias ScreenPathState = MobileScreenSessionOwner.PathState
    typealias ScreenPathFailure = MobileScreenSessionOwner.PathFailure
    @ProductPublished private(set) var screenPathState: ScreenPathState = .idle
    @ProductPublished private(set) var screenPathFailure: ScreenPathFailure?
    private let screenOwner = MobileScreenSessionOwner()
    @ProductPublished private(set) var lastSavedURL: URL?
    var enrollPairing: @Sendable (RelayConnectionConfiguration) async throws -> Void = { _ in
        throw RelayAdmissionError.setupRequired
    }
    var revokePairing: @Sendable (RelayConnectionConfiguration, Int64) async throws -> Void = { _, _ in
        throw RelayAdmissionError.setupRequired
    }
    var refreshRelayEnrollment: (@MainActor () async -> Void)?
    var refreshInternetRelayAddresses: (@MainActor () async -> Void)?
    var internetRelayAddresses: () -> [URL] = { [] }
    @ProductPublished private(set) var relayEnrollmentAvailability: RelayEnrollmentAvailability = .unavailable(
        .notConfigured)
    @ProductPublished private(set) var pairingAdmissionFailure: RelayAdmissionError?
    @ProductPublished private(set) var localPairingResult: LocalPairingResult?
    var relayEnrollmentOrigin: URL?
    private(set) var relayEnrollmentRevision = UUID()
    func setRelayEnrollmentAvailability(_ value: RelayEnrollmentAvailability) {
        relayEnrollmentRevision = UUID()
        relayEnrollmentAvailability = value
    }
    @ProductPublished var draft = ""

    @ProductPublished private(set) var phoneUpdateRequired = false
    @ProductPublished private(set) var staleDomains = Set<V2Domain>()
    private let snapshotDecoder: RelaySnapshotDecoder
    private(set) var authenticationBackoff = InternetAuthenticationBackoff()
    private var authenticationWaiting = false
    private var cancelAuthenticatedObservation: (@Sendable () -> Void)?
    private var cancelLocalRouteObservation: (@Sendable () -> Void)?
    private var localRouteDeviceID: String?
    private var progressGate = FileProgressPublicationGate()
    private struct ScreenNetwork: Equatable {
        let route: String
        let remembersChoice: Bool
        var relayRequest: UUID?
    }
    @ProductPublished private var screenNetwork = ScreenNetwork(route: "unknown", remembersChoice: false)
    var networkRoute: String { screenNetwork.route }
    var remembersScreenChoice: Bool { screenNetwork.remembersChoice && !preferences.screenNetworkChoicesUnavailable }
    var effectiveScreenTransport: ProductPreferences.EffectiveScreenTransport {
        if remembersScreenChoice { return preferences.effectiveScreenTransport(for: networkRoute) }
        return screenNetwork.relayRequest == mirror.requestID
            ? .init(transport: .relay, source: .connection)
            : .init(transport: preferences.policy.mobileScreenTransport, source: .policy)
    }
    func clearScreenTransportForCurrentNetwork() {
        if remembersScreenChoice {
            preferences.clearScreenTransport(for: networkRoute)
        } else {
            screenNetwork.relayRequest = nil
        }
    }
    private var productStatus: ProductStatus?
    private var snapshotRevisions: [String: String] = [:]
    private var notificationAcknowledgementVersion = 0
    private var snapshotNotifications: AndroidNotificationSnapshotResponse?
    private var snapshotThreads: AndroidMessageThreadResponse?
    private var snapshotCalls: AndroidCallHistoryResponse?
    private var snapshotCallState: ProductCallState?
    private var needsSnapshotReplay = false
    private var peerClockOffset: Int64 = 0
    private var peerClockReady = false
    var onStatus: ((ProductStatus?) -> Void)?
    var fileTransferAuthority: @MainActor (ProductFeature) -> Bool = { _ in false }
    func requireFileTransferFeature(_ feature: ProductFeature) throws {
        try Task.checkCancellation()
        guard (feature == .files || feature == .photos), fileTransferAuthority(feature) else {
            throw ProductError.remote("permission")
        }
    }
    var onNotifications: ((AndroidNotificationSnapshotResponse, SnapshotFreshness) async -> Bool)?
    var onMessageThreads: ((AndroidMessageThreadResponse, SnapshotFreshness, String?) -> Void)?
    var onCallHistory: ((AndroidCallHistoryResponse, SnapshotFreshness, String?) -> Void)?
    var onCallState: ((ProductCallState) -> Void)?
    var onCallObservation: ((ProductCallState, Date) -> Void)?
    var onClipboardApplied: ((Int64?) -> Void)?
    var onClipboardMatched: ((Int64) -> Void)? { didSet { incomingClipboard.matched = onClipboardMatched } }
    var onScreenRecoveryRequested: (() -> Void)?
    var onAuthenticatedScreenRoute: ((String) -> Void)?
    var onScreenRestartRequested: (() -> Void)?
    var onPeerSessionRecovery: (@MainActor () async -> Void)?
    var onIdleRetirementReady: (() -> Void)?

    private let preferences: ProductPreferences
    let sessionRole: PhoneSessionRole
    private let connection: ConnectionController
    private let mirror: MirroringController
    private let activity: ActivityCenter
    private let pairings: PairedDeviceStore
    private let runner: any CommandRunning
    private let readDisplayState: (URL, String) async throws -> MirrorDisplayState?
    private let fileTransfer = DirectFileTransferWorker()
    private var configuration: RelayConnectionConfiguration?
    private var profileID: String?
    private var cancelProductRequestObservation: (@Sendable () -> Void)?
    private var receivingScope: MobileConnectionScope?
    private var client: RelayWebSocketClient? {
        didSet {
            screenNetwork.relayRequest = nil
            cancelProductRequestObservation?()
            cancelProductRequestObservation = nil
            idleRetirementAwaitingReplies = false
            guard let client else { return }
            cancelProductRequestObservation = client.secureContext.observeProductRequestsDrained {
                [weak self, weak client] in
                Task { @MainActor in
                    guard let self, let client, self.client === client, self.idleRetirementAwaitingReplies,
                        !client.secureContext.hasPendingProductRequests
                    else { return }
                    self.idleRetirementAwaitingReplies = false
                    self.onIdleRetirementReady?()
                }
            }
        }
    }
    func transportDiagnostics() async -> [String: String] {
        await client?.transportDiagnostics() ?? ["route": "disconnected"]
    }
    func gatewayScreenPath() async -> GatewayPhysicalPath? {
        guard let session = screenOwner.session else { return nil }
        let generation = connectionGeneration
        let streamGeneration = screenOwner.generation
        let path = await session.gatewayScreenPath()
        guard generation == connectionGeneration, streamGeneration == screenOwner.generation,
            screenOwner.session === session, state.isConnected
        else { return nil }
        return path
    }
    private var connectionTask: Task<Void, Never>?
    private var relayRetirement: Task<Void, Never>?
    private var initialStatusTask: Task<Void, Never>?
    private(set) var connectionGeneration = UUID()
    private var peerHandshake = RelayPeerHandshakeGate()
    private var remoteSessionGate = RelayRemoteSessionGate()
    private var peerIdlePolicy = RelayPeerIdlePolicy()
    private var idleResourceRelease = false
    private var idleRetirementAwaitingReplies = false
    private var lastPeerAt: TimeInterval?
    private let networkMonitor = NWPathMonitor()
    private var networkTask: Task<Void, Never>?
    private var networkAvailable = true
    private var networkChangeGate = RelayNetworkChangeGate()
    private var wakeObserver: NSObjectProtocol?
    private var keychainLoadFailed = false
    private var operation: Task<Void, Never>?
    private var operationGeneration = UUID()
    private weak var drainingSocket: RelayWebSocketClient?
    private lazy var adbBootstrap: SharedADBBootstrapOwner = {
        let owner = SharedADBBootstrapOwner(
            acquire: { [connection] in connection.acquireTemporaryEndpoint($0) },
            revoke: { [connection] in connection.revokeTemporaryEndpoint($0) },
            connect: { [connection] in try await connection.connectAuxiliaryEndpoint($0) },
            disconnect: { [connection] in await connection.disconnectTemporaryEndpoint($0) })
        owner.stopped = { [weak self] id in
            guard let self, self.screenOwner.bridge?.id == id else { return }
            self.mirror.suspendForRecovery()
            _ = self.detachScreen()
            await ProductDiagnostics.shared.record("screen.tunnelClosed")
        }
        return owner
    }()
    private var rawStreamSupported = false
    private var googleVideoSupported = false
    var screenClock: () -> TimeInterval {
        get { screenOwner.now }
        set { screenOwner.now = newValue }
    }
    var isScreenTunnelActive: Bool { screenOwner.bridge != nil }
    var screenStreamGeneration: UUID { screenOwner.generation }
    private(set) var deviceID: String?
    @ProductPublished private(set) var fileTransferPhase: FileTransferPhase?
    @ProductPublished private(set) var fileTransferID: String?
    private(set) var lastFileTransferMetrics: DirectFileTransferMetrics?
    private let incomingClipboard: IncomingClipboardPolicy
    private var lastClipboardPoll = Date.distantPast
    private var pushedClipboard: ProductClipboard?
    private var clipboardReceptionSuspended = false
    private var clipboardReceptionGeneration = UUID()

    func setClipboardReceptionSuspended(_ suspended: Bool) {
        guard clipboardReceptionSuspended != suspended else { return }
        clipboardReceptionSuspended = suspended
        clipboardReceptionGeneration = UUID()
        pushedClipboard = nil
    }
    private let macControlHandler: (any MacControlRequestHandling)?
    private let localBridge: LocalBridgePool
    private var macControlGeneration: UUID?
    private var macControlSequences = MacControlSequenceGate()

    init(
        preferences: ProductPreferences,
        connection: ConnectionController,
        mirror: MirroringController,
        activity: ActivityCenter,
        pairings: PairedDeviceStore,
        sessionRole: PhoneSessionRole = .owner,
        runner: any CommandRunning = LiveCommandRunner(),
        readDisplayState: @escaping (URL, String) async throws -> MirrorDisplayState? = MirrorScreenPower.read,
        macControlHandler: (any MacControlRequestHandling)? = nil,
        observeNetwork: Bool = true,
        snapshotDecoder: RelaySnapshotDecoder = RelaySnapshotDecoder(),
        incomingClipboard: IncomingClipboardPolicy = IncomingClipboardPolicy(),
        sessionRegistry: RelaySessionRegistry = .shared,
        localBridge: LocalBridgePool = .shared,
        retrySleep: @escaping @MainActor (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        relayMaintenanceSleep: @escaping @MainActor (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        diagnostics: ProductDiagnostics = .shared,
        prepareScreenPeer: @escaping @MainActor (RelayWebSocketClient) async throws -> Void = { socket in
            _ = try await socket.prepareScreenPeerTransport()
        },
        prepareUSBScreenHelper: (
            @MainActor (URL, String, String, @escaping @Sendable () async throws -> Void) async throws -> Void
        )? = nil,
        relayClock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        rebootstrapDefaults: UserDefaults = .standard,
        makeRelayClient:
            @escaping @MainActor (RelaySessionContext, RelayMacEndpoint, UUID, RelayPeerRestartBootstrap?, Bool) throws
            -> RelayWebSocketClient = { context, endpoint, owner, bootstrap, initiates in
                try RelayWebSocketClient(
                    configuration: context.credentials.device.configuration, sessionContext: context,
                    endpoint: endpoint, routeOwner: owner, restartBootstrap: bootstrap,
                    initiatesRelayBootstrap: initiates)
            },
        configureWaitingClient:
            @escaping @MainActor (RelayWebSocketClient, RelayWaitingBootstrapGate, ProductDiagnostics) async -> Void = {
                socket, gate, diagnostics in
                await socket.configureWaitingBootstrap(
                    gate: gate,
                    started: { diagnostics.recordRing(.waitingRelayHelloStarted, .mac) })
            }
    ) {
        self.preferences = preferences
        self.sessionRole = sessionRole
        self.connection = connection
        self.mirror = mirror
        self.activity = activity
        self.pairings = pairings
        self.runner = runner
        self.readDisplayState = readDisplayState
        self.macControlHandler = macControlHandler
        self.snapshotDecoder = snapshotDecoder
        self.incomingClipboard = incomingClipboard
        self.relayClock = relayClock
        self.rebootstrapDefaults = rebootstrapDefaults
        self.makeRelayClient = makeRelayClient
        self.configureWaitingClient = configureWaitingClient
        self.retrySleep = retrySleep
        self.relayMaintenanceSleep = relayMaintenanceSleep
        self.sessionRegistry = sessionRegistry
        self.localBridge = localBridge
        self.diagnostics = diagnostics
        self.prepareScreenPeer = prepareScreenPeer
        self.prepareUSBScreenHelper =
            prepareUSBScreenHelper ?? { adbURL, serial, deviceID, checkOwner in
                let completion = MirrorLabBootstrapCompletion()
                defer { completion.close() }
                try await MirrorLabAuxiliaryBootstrap.prepareUSB(
                    pool: localBridge, completion: completion,
                    adbURL: adbURL, serial: serial, deviceID: deviceID, checkOwner: checkOwner)
            }
        incomingClipboard.applied = { [weak self] revision in self?.onClipboardApplied?(revision) }
        screenOwner.changed = { [weak self] in
            guard let self else { return }
            screenPathState = screenOwner.state
            screenPathFailure = screenOwner.failure
            screenProblem = screenOwner.problem
        }
        guard sessionRole == .owner else { return }
        mirror.prepareRelayStream = { [weak self] serial in try await self?.prepareRawStream(serial: serial) }
        mirror.prepareAdditionalStream = { [weak self] options in
            guard let self else { throw GatewayError.closed }
            return try await self.makeGatewayStream(options: options, primary: false)
        }
        mirror.phoneInteractive = { [weak self] in self?.productStatus?.isInteractive }
        mirror.protection.gatewayConnection = { [weak self] expected in
            guard let self, expected == deviceID, expected == pairings.main?.deviceID,
                preferences.policy.permits(.screen), let client, client.secureContext.ready
            else { throw GatewayError.closed }
            let generation = connectionGeneration
            let gateway = try await client.gatewayConnection()
            guard generation == connectionGeneration, expected == deviceID else { throw GatewayError.closed }
            return gateway
        }
        mirror.gatewayUtility = { [weak self] operation, serial in
            guard let self else { throw GatewayError.closed }
            if serial.hasPrefix("gateway:") {
                return try await self.request(ProductRequest(action: operation.rawValue, target: self.deviceID ?? ""))
            }
            guard let adbURL = self.connection.tool(.adb).executableURL else { throw ProductError.notConnected }
            return try await ADBClient(executableURL: adbURL, runner: self.runner).product(
                ProductRequest(action: operation.rawValue, target: self.pairings.main?.deviceID ?? ""), serial: serial)
        }
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let route = RelayNetworkIdentity.route(for: path)
            Task { @MainActor in
                self?.networkChanged(available: available, route: route.key, remembersScreen: route.remembersScreen)
            }
        }
        if observeNetwork { networkMonitor.start(queue: DispatchQueue(label: "local.androidrelay.direct-network")) }
        cancelAuthenticatedObservation = sessionRegistry.observeAuthenticated { [weak self] context in
            let device = context.credentials.device.deviceID
            Task { @MainActor in self?.sessionAuthenticated(deviceID: device) }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.networkChanged(available: self.networkAvailable, force: true)
            }
        }
    }

    deinit {
        cancelProductRequestObservation?()
        cancelAuthenticatedObservation?()
        cancelLocalRouteObservation?()
    }

    var automaticContentDownloadsAllowed: () -> Bool = { true }
    private func peerContentParameters(refreshBattery: Bool = false) -> [String: String] {
        var value =
            refreshBattery
            ? MacPeerStatus.parameters(battery: .read(), authenticatedV2: true)
            : MacPeerStatus.parameters(authenticatedV2: true)
        value["automaticContentDownloads"] = automaticContentDownloadsAllowed() ? "true" : "false"
        return value
    }

    func resourceActivityChanged() async {
        guard state.isConnected else { return }
        let _: MaintenanceReceipt? = try? await request(
            ProductRequest(
                action: "relayPing",
                parameters: peerContentParameters(), target: deviceID ?? ""))
    }

    func refreshPresentation() async {
        guard state.isConnected else { return }
        let _: MaintenanceReceipt? = try? await request(
            ProductRequest(
                action: "relaySync",
                parameters: peerContentParameters(refreshBattery: true).merging(snapshotRevisions) { _, receipt in
                    receipt
                },
                target: deviceID ?? ""))
    }

    func resetPeerIdlePeriod() {
        peerIdlePolicy = RelayPeerIdlePolicy()
        idleRetirementAwaitingReplies = false
    }

    func reconcileIdleResources(otherWorkActive: Bool) async {
        guard !idleResourceRelease, let client, state.isConnected else { return }
        let generation = connectionGeneration
        let allocated = await client.holdsPeerTransport()
        guard !Task.isCancelled, generation == connectionGeneration, self.client === client else { return }
        let context = RelayResourceContext.shared.activity
        let reduced = productStatus?.isInteractive == false && !context.macActive
        let work = otherWorkActive || context.mirrorOpen || isBusy || operation != nil || screenOwner.session != nil
        let requestsPending = client.secureContext.hasPendingProductRequests
        idleRetirementAwaitingReplies = allocated && reduced && !work && requestsPending
        guard
            peerIdlePolicy.shouldRelease(
                now: ProcessInfo.processInfo.systemUptime,
                allocated: allocated, reducedActivity: reduced, userWorkActive: work,
                requestsPending: requestsPending)
        else { return }

        idleResourceRelease = true
        defer { idleResourceRelease = false }
        await client.releaseIdlePeerTransport()
        guard generation == connectionGeneration, self.client === client,
            !(await client.holdsPeerTransport())
        else { return }
        await ProductDiagnostics.shared.record("direct.idleResourcesReleased")
        diagnostics.recordRing(.idleRelease, .mac)
    }

    @ProductPublished private(set) var internetConnectionSuspended = false
    func setInternetConnectionSuspended(_ suspended: Bool) {
        guard internetConnectionSuspended != suspended else { return }
        internetConnectionSuspended = suspended
        if suspended {
            connectionGeneration = UUID()
            connectionTask?.cancel()
            connectionTask = nil
            waitingToRetry = nil
            retireRelayClient()
            if state != .unconfigured { state = .reconnecting }
        } else {
            start()
        }
    }

    func start(forceReconnect: Bool = false, statusRefresh: Bool = false) {
        guard !internetConnectionSuspended else { return }
        guard let configuration = prepareConnection(forceReconnect: forceReconnect) else { return }
        if configuration.localOnly {
            state = .unconfigured
            message = L10n.render("서버 없이 USB나 같은 Wi-Fi로 연결해요.")
            return
        }
        if connectionTask != nil {
            if !statusRefresh { ProductDiagnostics.shared.recordStartup(.internetRoute, .alreadyRunning) }
            return
        }
        ProductDiagnostics.shared.recordStartup(.internetRoute, .began)
        startConnection(configuration)
    }

    var newPairingUsesRelay: Bool {
        !preferences.policy.relayServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var pairedLocalOnly: Bool { pairings.main?.configuration.localOnly == true }

    func prepareConnection(forceReconnect: Bool = false) -> RelayConnectionConfiguration? {
        guard sessionRole == .owner else {
            ProductDiagnostics.shared.recordStartup(.internetRoute, .helper)
            return nil
        }
        guard pairings.isLoaded, let main = pairings.main else {
            ProductDiagnostics.shared.recordStartup(
                .internetRoute, pairings.isLoaded ? .mainMissing : .pairingsPending,
                deviceCount: pairings.value.devices.count)
            state = .unconfigured
            message = L10n.render("메인 기기를 선택해 주세요.")
            return nil
        }
        observeLocalRoute(deviceID: main.deviceID)
        if configuration != main.configuration || profileID != main.id { authenticationBackoff.clear() }
        let held = main.deviceID.map { sessionRegistry.isPhoneHeld(deviceID: $0) } ?? false
        guard preferences.policy.connectionPermitted,
            preferences.policy.transportSelection != .localOnly || main.configuration.localOnly
        else {
            ProductDiagnostics.shared.recordStartup(
                .internetRoute, .policyDisabled,
                deviceCount: pairings.value.devices.count, mainPresent: true)
            return nil
        }
        if forceReconnect || configuration != main.configuration || profileID != main.id
            || (held && client?.secureContext.permitsApplicationTraffic == true)
        {
            stop()
            profileID = main.id
            configuration = main.configuration
        }
        return main.configuration
    }

    func stop() {
        waitingToRetry = nil
        initialStatusTask?.cancel()
        initialStatusTask = nil
        presenceEvidence = .unknown
        lastAuthenticatedPhoneAt = nil
        lastPeerAt = nil
        automaticReads.cancelReads(on: .mobileData)
        connectionGeneration = UUID()
        authenticationWaiting = false
        networkTask?.cancel()
        connectionTask?.cancel()
        connectionTask = nil
        clipboardReceive.cancel()
        operation?.cancel()
        operation = nil
        operationGeneration = UUID()
        isBusy = false
        configuration = nil
        profileID = nil
        phoneUpdateRequired = false
        staleDomains.removeAll()
        retireRelayClient()
        _ = detachScreen()
        let oldAudio = adbBootstrap.retire()
        Task { await adbBootstrap.release(oldAudio, notifyPeer: false) }
        deviceID = nil
        snapshotRevisions.removeAll()
        snapshotNotifications = nil
        snapshotThreads = nil
        snapshotCalls = nil
        snapshotCallState = nil
        pushedClipboard = nil
        macControlGeneration = nil
        macControlSequences.reset()
        draft = ""
        lastSavedURL = nil
        productStatus = nil
        onStatus?(nil)
        state = .unconfigured
        message = L10n.render("로컬 모드에서 대기 중")
    }

    enum InternetAddressDelivery: Equatable {
        case noAddress, noPhone, delivered, pending(serial: String?)
        var isComplete: Bool { self == .noPhone || self == .delivered }
    }
    var internetAddressDelivery: InternetAddressDelivery {
        let address = preferences.policy.relayServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return .noAddress }
        guard let main = pairings.main else { return .noPhone }
        let addresses = internetRelayAddresses()
        let host = URL(string: address)?.host()
        let fallback = addresses.first { $0.host() != host }
        if main.configuration.serverURL.absoluteString == address,
            fallback == nil || main.configuration.fallbackServerURL == fallback
        {
            return .delivered
        }
        return .pending(serial: provisioningSerial(of: main))
    }
    private func provisioningSerial(of main: PairedDevice) -> String? {
        connection.devices.first {
            (main.adbSerials.contains($0.serial) || connection.isMainLocalDevice($0)) && $0.isReady
                && (ADBClient.permitsSecretProvisioning(serial: $0.serial)
                    || connection.isVerifiedTLSRoute($0.serial) && WirelessSetupContract.endpoint($0.serial) != nil)
        }?.serial
    }
    func removeInternetAddress() async {
        if preferences.policy.connectionPermitted, let main = pairings.main, !main.configuration.localOnly,
            let serial = provisioningSerial(of: main)
        {
            await pairLocalConnection(serial: serial, updatingInternetAddress: true)
        }
        do { try await pairings.update { try $0.removeServers() } } catch { publishFailure(error) }
    }

    @discardableResult func pairUsingLocalConnection(serial: String? = nil, updatingInternetAddress: Bool = false) async
        -> Bool
    {
        await pairLocalConnection(serial: serial, updatingInternetAddress: updatingInternetAddress).didStart
    }
    func sendInternetAddress(serial: String?) async -> String? {
        switch await pairLocalConnection(serial: serial, updatingInternetAddress: true) {
        case .started: nil
        case .failed(_, .busy, _): L10n.render("폰에 주소를 보내지 못했어요.") + " " + L10n.render("다른 작업이 끝난 뒤 다시 시도해 주세요.")
        case .failed: L10n.render("폰에 주소를 보내지 못했어요.") + " " + message
        }
    }
    @discardableResult func pairLocalConnection(serial: String? = nil, updatingInternetAddress: Bool = false) async
        -> LocalPairingResult
    {
        guard !isBusy else { return .failed(step: .checkingDevice, reason: .busy, savedDeviceID: nil) }
        let selected = serial == nil ? connection.adbSnapshot : connection.pairingSnapshot(serial: serial!)
        guard pairings.isLoaded, let context = selected else {
            message = L10n.render("첫 페어링에는 USB 또는 같은 Wi-Fi ADB 연결이 필요해요.")
            let result = LocalPairingResult.failed(step: .checkingDevice, reason: .unavailable, savedDeviceID: nil)
            localPairingResult = result
            return result
        }
        isBusy = true
        pairingAdmissionFailure = nil
        let previous = state
        state = .pairing
        let pairingProfileID = pairings.main?.id
        let pairingMode = pairings.value.mode
        localPairingResult = nil
        var step = LocalPairingStep.checkingDevice
        var savedDeviceID: String?
        defer { isBusy = false }
        do {
            let adb = ADBClient(executableURL: context.executableURL, runner: runner)
            if newPairingUsesRelay { await refreshInternetRelayAddresses?() }
            let service = try await adb.announcedTLSService(serial: context.device.serial)
            let identity = try await adb.provisioningIdentity(
                serial: context.device.serial, verifiedTLSService: service)
            try Task.checkCancellation()
            guard pairingProfileID == pairings.main?.id, pairingMode == pairings.value.mode,
                connection.pairingSnapshot(serial: context.device.serial) != nil
            else { throw ProductError.changedDevice }
            let existing = pairings.value.devices.first { $0.deviceID == identity }
            let otherRole = pairings.value.mode == .test ? pairings.value.normal : pairings.value.test
            guard identity != otherRole?.deviceID else { throw ProductError.changedDevice }
            let hardware = context.device.transport == .usb ? context.device.serial : service?.hardwareSerial
            let reinstalled =
                existing != nil
                ? nil
                : hardware.flatMap { serial in
                    pairings.value.devices.last {
                        $0.deviceID != nil && $0.cleanupPending != true && $0.id != otherRole?.id
                            && $0.matches(serial: serial)
                    }
                }
            var proposed: PairedDevice
            if updatingInternetAddress {
                guard let existing, existing.id == pairingProfileID else { throw ProductError.changedDevice }
                proposed = existing
                proposed.configuration = try makeConfiguration(preserving: existing.configuration)
                proposed.pairingID = try RelayPairingCredentials(device: existing, commitFloor: { _ in }).pairingID
                proposed.minimumPeerProtocol = 2
            } else {
                let configuration = try makeConfiguration()
                let pending = pairings.value.pendingProvisioning?.first {
                    $0.deviceID == identity && $0.pairingID != existing?.pairingID
                }
                if let pending, pending.configuration.serverURL == configuration.serverURL {
                    proposed = pending
                } else {
                    proposed = PairedDevice(
                        id: existing?.id ?? reinstalled?.id ?? pending?.id ?? UUID().uuidString, deviceID: identity,
                        name: existing?.name ?? reinstalled?.name ?? context.device.displayName,
                        adbSerials: [context.device.serial],
                        configuration: configuration, pairingID: UUID().uuidString.lowercased(), minimumPeerProtocol: 2)
                }
            }
            for route in [context.device.serial, service?.name].compactMap({ $0 })
            where !proposed.adbSerials.contains(route) {
                proposed.adbSerials.append(route)
            }
            let staged = proposed
            step = .savingPending
            try await pairings.update { $0.stageProvisioning(staged) }
            if !proposed.configuration.localOnly {
                step = .enrollingRelay
                await refreshRelayEnrollment?()
                try Task.checkCancellation()
                let admissionRevision = relayEnrollmentRevision
                do { try await enrollPairing(proposed.configuration) } catch let error as RelayAdmissionError {
                    throw error
                } catch is URLError { throw RelayAdmissionError.unavailable(.relayUnreachable) } catch {
                    throw RelayAdmissionError.unavailable(.invalidRelayResponse)
                }
                guard relayEnrollmentRevision == admissionRevision else {
                    throw RelayAdmissionError.unavailable(.hostChanged)
                }
                proposed.macRelayURL = relayEnrollmentOrigin
                let enrolled = proposed
                try await pairings.update { $0.stageProvisioning(enrolled) }
            }
            try Task.checkCancellation()
            guard pairingProfileID == pairings.main?.id, pairingMode == pairings.value.mode,
                connection.pairingSnapshot(serial: context.device.serial) != nil
            else { throw ProductError.changedDevice }
            step = .openingCompanion
            _ = try await adb.openCompanion(serial: context.device.serial)
            try Task.checkCancellation()
            guard pairingProfileID == pairings.main?.id, pairingMode == pairings.value.mode,
                connection.pairingSnapshot(serial: context.device.serial) != nil
            else { throw ProductError.changedDevice }
            step = .provisioningPhone
            let ack = try await adb.provision(
                serial: context.device.serial, proposed: proposed, verifiedTLSService: service)
            try Task.checkCancellation()
            guard pairingProfileID == pairings.main?.id, pairingMode == pairings.value.mode,
                connection.pairingSnapshot(serial: context.device.serial) != nil
            else { throw ProductError.changedDevice }
            step = .savingPairing
            try await pairings.update {
                try $0.activateProvisioning(staged.id, pairingID: ack.pairingID, deviceID: ack.deviceID)
            }
            savedDeviceID = ack.deviceID
            if let service {
                connection.rememberProvisionedRoute(context.device.serial, service: service, deviceID: ack.deviceID)
            }
            preferences.setConnection(enabled: true)
            step = .startingRelay
            _ = try await adb.startRelay(serial: context.device.serial)
            keychainLoadFailed = false
            start()
            message =
                proposed.configuration.localOnly
                ? L10n.render("페어링을 저장했어요. 서버 없이 USB나 같은 Wi-Fi로 연결해요.")
                : L10n.render("보안 키를 전달했고 Direct 연결을 시작했어요.")
            let result = LocalPairingResult.started(deviceID: ack.deviceID)
            localPairingResult = result
            return result
        } catch {
            pairingAdmissionFailure = error as? RelayAdmissionError
            let detail: String
            switch error {
            case ADBServerStartupGate.Failure.serverConflict:
                detail = PhoneControlNeed.serverConflict.detail ?? PhoneControlNeed.serverConflict.reason
            case is RelayAdmissionError: detail = L10n.render("릴레이 등록을 확인하지 못했어요. 서버 설정을 확인한 뒤 대기 중인 페어링을 다시 시도해 주세요.")
            default: detail = error.localizedDescription
            }
            if !updatingInternetAddress, !previous.isConnected {
                state = .failed(detail)
            } else if state == .pairing {
                state = previous
            }
            message = detail
            let reason: LocalPairingFailureReason
            switch error {
            case let failure as RelayAdmissionError: reason = .relayAdmission(failure)
            case let failure as ConnectionEngineError: reason = .secureConnection(failure)
            case ProductError.changedDevice: reason = .changedDevice
            case is CancellationError: reason = .cancelled
            case is CommandRunnerError, is CompanionBridgeError: reason = .command
            default: reason = step == .savingPending || step == .savingPairing ? .storage : .unavailable
            }
            let result = LocalPairingResult.failed(step: step, reason: reason, savedDeviceID: savedDeviceID)
            localPairingResult = result
            return result
        }
    }

    func refresh() async {
        if !state.isConnected {
            start()
            return
        }
        do {
            try await refreshStatus(target: "")
            message = L10n.render("Direct 연결을 확인했어요.")
        } catch { publishFailure(error) }
    }

    func retry() {
        guard preferences.policy.connectionPermitted else { return }
        authenticationBackoff.clear()
        start(forceReconnect: client?.secureContext.ready != true)
        if let client, client.secureContext.ready, productStatus == nil {
            beginInitialStatus(using: client)
        }
        onScreenRecoveryRequested?()
    }

    @discardableResult func receiveClipboard() async -> ClipboardReceiveStart {
        switch await receiveClipboardCompletion() {
        case .busy: return .busy
        case .directionOff: return .refused(.directionOff)
        case .sharingOff: return .refused(.sharingOff)
        case .disconnected: return .refused(.disconnected)
        default: return .started
        }
    }
    func receiveClipboardCompletion(receiveImage: (@MainActor () async throws -> Bool)? = nil) async
        -> ClipboardReceiveCompletion
    {
        guard preferences.policy.permitsClipboard(.phoneToMac) else {
            message = L10n.render("폰 → Mac 공유가 꺼져 있어요")
            return .directionOff
        }
        guard !isReceivingClipboard else { return .busy }
        let request = incomingClipboard.beginRequest(mode: .manual)
        return await clipboardReceive.run(receiveImage: receiveImage) { [self] in
            defer { request.finish() }
            try Task.checkCancellation()
            message = L10n.render("텍스트 가져오는 중")
            do {
                let result = try await incomingClipboard.receive(mode: .manual, request: request) {
                    try await self.readIncomingClipboard(mode: .manual)
                }
                try Task.checkCancellation()
                if result.effect == .ignored { throw MobileDataError.noClipboard }
                presentIncomingClipboard(result, manual: true)
                return ClipboardReceiveCompletion(result)
            } catch {
                if !Task.isCancelled { publishFailure(error) }
                throw error
            }
        }
    }
    func cancelClipboardReceive() { clipboardReceive.cancel() }

    @discardableResult func automaticallyReceiveClipboard(
        revisionChanged: Bool = false,
        readCompleted: @MainActor () -> Void = {}
    ) async -> Bool {
        do {
            var readFinished = false
            let result = try await incomingClipboard.receive(mode: .automatic) {
                let source = try await self.readIncomingClipboard(mode: .automatic, revisionChanged: revisionChanged)
                readFinished = source != nil
                return source
            }
            presentIncomingClipboard(result)
            if readFinished, result.effect != .rejectedWrite { readCompleted() }
            return result.wrote
        } catch { return false }
    }

    func baselineClipboardFromPhone() async -> Bool {
        do {
            let result = try await incomingClipboard.receive(mode: .baseline) {
                try await self.readIncomingClipboard(mode: .baseline)
            }
            presentIncomingClipboard(result)
            return result.completed
        } catch { return false }
    }

    func resumeAutomaticClipboardReads() { incomingClipboard.resumeAutomaticReads() }

    private func readIncomingClipboard(mode: IncomingClipboardPolicy.Mode, revisionChanged: Bool = false) async throws
        -> IncomingClipboardPolicy.Read?
    {
        guard !clipboardReceptionSuspended, preferences.policy.connectionPermitted else {
            throw MobileDataError.notConnected
        }
        let permitted = { [preferences] in
            mode == .manual
                ? preferences.policy.permitsClipboard(.phoneToMac)
                : preferences.policy.permitsAutomaticClipboard(.phoneToMac)
        }
        guard permitted() else { throw MobileDataError.clipboardDirectionDisabled }
        guard let device = deviceID else { throw MobileDataError.notConnected }
        let generation = connectionGeneration
        let source = client
        let profile = profileID
        let clipboardGeneration = clipboardReceptionGeneration
        let value: ProductClipboard
        if mode != .manual, let pushedClipboard {
            value = pushedClipboard
            self.pushedClipboard = nil
        } else {
            if mode == .automatic && !revisionChanged {
                guard
                    productStatus?.eventDrivenUpdates != true
                        || productStatus?.clipboardBackground?.captureState == .sensitive
                else { return nil }
                let interval = RelayPowerPolicy(
                    isInteractive: productStatus?.isInteractive, isMetered: productStatus?.isMetered
                ).localHeartbeat
                guard Date().timeIntervalSince(lastClipboardPoll) >= interval else { return nil }
                lastClipboardPoll = Date()
            }
            guard
                let received: ProductClipboard = try await incomingClipboard.readIfPermitted(
                    mode: mode, source: .mobile(generation),
                    read: {
                        try await request(ProductRequest(action: "clipboardGet", target: device))
                    })
            else { return nil }
            value = received
        }
        return .init(
            device: device, value: .init(value),
            validate: { [weak self] in
                guard let self, connectionGeneration == generation, client === source, profileID == profile,
                    !clipboardReceptionSuspended, clipboardReceptionGeneration == clipboardGeneration,
                    preferences.policy.connectionPermitted,
                    profileID == pairings.main?.id, deviceID == device, permitted()
                else { throw ProductError.changedDevice }
            },
            acknowledge: { [weak self] outcome in
                await self?.acknowledgeClipboard(
                    value, device: device, outcome: outcome, source: source, generation: generation)
            }, deferredAcknowledgement: true)
    }
    private func presentIncomingClipboard(_ result: IncomingClipboardPolicy.Result, manual: Bool = false) {
        if let text = result.draft { draft = text }
        switch result.effect {
        case .written: message = manual ? L10n.render("Mac에 복사했어요.") : L10n.render("폰에서 복사한 내용 자동 수신됨")
        case .matched: message = L10n.render("폰과 같은 내용")
        case .rejectedWrite: message = L10n.render("복사하지 못했어요. 다시 시도해 주세요.")
        default: break
        }
    }

    private func acknowledgeClipboard(
        _ value: ProductClipboard, device: String, outcome: V2ClipboardOutcome,
        source: RelayWebSocketClient?, generation: UUID
    ) async {
        guard generation == connectionGeneration, client === source, device == deviceID,
            preferences.policy.permitsClipboard(.phoneToMac)
        else { return }
        var parameters = ["revision": String(value.revision)]
        if value.oneTimeSensitive == true {
            parameters["oneTimeSensitive"] = "true"
            parameters["outcome"] = outcome.rawValue
        }
        let request = ProductRequest(action: "clipboardAck", parameters: parameters, target: device)
        if let source {
            _ = try? await requestReply(request, client: source)
        } else {
            let _: ProductReceipt? = try? await self.request(request)
        }
    }

    func share(_ url: URL) {
        begin(L10n.render("파일 확인 중")) { try await self.sendFile(url) }
    }

    func receiveFile(_ file: ProductFile) {
        do {
            let directory = try ProductReceiveDestination.directory()
            begin(L10n.render("\(file.name) 받는 중")) { try await self.receive(file, into: directory) }
        } catch { publishFailure(error) }
    }

    func cancel() {
        if operation == nil && clipboardReceive.isRunning {
            cancelClipboardReceive()
            return
        }
        guard let operation else { return }
        operationGeneration = UUID()
        operation.cancel()
        self.operation = nil
        isBusy = false
    }

    func openScreen() async {
        screenOwner.setProblem(nil)
        if mirror.state.isActive {
            mirror.stop()
            await closeScreen()
            message = L10n.render("모바일 화면을 닫았어요.")
            return
        }
        guard state.isConnected else {
            message = L10n.render("\(RelayIdentity.current.name) Direct를 먼저 연결하고 화면 기능을 켜 주세요.")
            return
        }
        do {
            screenOwner.resetCounters(network: networkRoute)
            resetScreenTransportAttempts()
            try await prepareScreen()
            await mirror.toggle()
        } catch {
            screenOwner.setProblem(error.localizedDescription)
            publishFailure(error)
        }
    }

    private var canChooseRelay: Bool {
        !mirror.options.viewOnlyProjection && screenOwner.failure(network: networkRoute)?.relayCanHelp != false
    }

    func useRelayForCurrentNetwork() {
        guard canChooseRelay else { return }
        if remembersScreenChoice {
            preferences.setScreenTransport(.relay, for: networkRoute)
        } else {
            screenNetwork.relayRequest = mirror.requestID
        }
        retryDirectScreenPath()
    }

    func retryDirectScreenPath() {
        screenOwner.resetAttempts(network: networkRoute)
        mirror.suspendForRecovery()
        if let onScreenRestartRequested { onScreenRestartRequested() } else { onScreenRecoveryRequested?() }
    }

    var offersRelayAlternative: Bool {
        canChooseRelay && effectiveScreenTransport.transport != .relay
            && screenOwner.attempts(network: networkRoute, relay: false) >= 3
    }

    func resetScreenTransportAttempts() {
        helperPreparationFailure = nil
        screenOwner.resetAttempts()
    }

    func prepareScreen() async throws {
        try await probeWaitingPhone()
        guard state.isConnected, preferences.policy.permits(.screen), let expected = deviceID else {
            throw MobileDataError.notConnected
        }
        let generation = connectionGeneration
        if let client, client.secureContext.ready {
            guard client.secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2") else {
                throw V2Error.capabilityRequired
            }
            mirror.useGatewayTarget(
                deviceID: expected, model: productStatus?.name, options: preferences.policy.mobileScreenOptions)
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let shared = try await prepareADBBootstrap(deviceID: expected, kind: .screen)
            try Task.checkCancellation()
            guard generation == connectionGeneration, state.isConnected, preferences.policy.permits(.screen),
                let bridge = shared.screenBridge,
                let device = connection.devices.first(where: {
                    $0.serial == shared.endpoint.description && $0.isReady
                })
            else { throw MobileDataError.screenADBUnavailable }
            screenOwner.borrow(bridge)
            configureScreenConnection(shared.endpoint)
            connection.selectedDeviceID = device.id
            let profile = preferences.policy.mobileScreenOptions
            message = L10n.render(
                "\(preferences.policy.mobileScreenProfile.title) 화면을 열었어요, 최대 \(profile.videoBitRateMbps) Mbps, \(profile.maxFPS) fps"
            )
        } catch {
            if generation == connectionGeneration, !Task.isCancelled { _ = detachScreen() }
            publishFailure(error)
            throw error
        }
    }

    @discardableResult
    func restoreScreenHelper(deviceID expected: String) async throws -> Bool {
        var retryDelay = 0.5
        var attempts = 0
        while true {
            try Task.checkCancellation()
            guard ApprovedUSBScreenBootstrap.permits(preferences.policy),
                let paired = pairings.main, paired.cleanupPending != true, paired.deviceID == expected,
                let adbURL = connection.tool(.adb).executableURL
            else { return false }
            let devices = try await ADBClient(executableURL: adbURL, runner: runner).devices()
            var serial =
                devices.first(where: { $0.isReady && paired.adbSerials.contains($0.serial) })?.serial
                ?? devices.first(where: { $0.isReady && paired.matches(serial: $0.serial) })?.serial
            if serial == nil {
                for device in devices.sorted(by: { $0.transport == .network && $1.transport != .network })
                where device.isReady && !connection.isLocalBridge(device.serial) {
                    let reply = try? await runner.run(
                        executableURL: adbURL,
                        arguments: ["-s", device.serial, "shell", "getprop", "ro.serialno"])
                    if let reply {
                        if paired.matches(serial: reply.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines))
                        {
                            serial = device.serial
                            break
                        }
                    }
                }
            }
            guard let serial else { return false }
            let checkOwner: @Sendable () async throws -> Void = { [weak self] in
                try Task.checkCancellation()
                try await MainActor.run {
                    guard let self, self.pairings.main?.deviceID == expected,
                        ApprovedUSBScreenBootstrap.permits(self.preferences.policy)
                    else { throw CancellationError() }
                }
            }
            diagnostics.recordRing(code: ApprovedUSBScreenBootstrap.Milestone.began.rawValue, .mac)
            attempts += 1
            do {
                try await prepareUSBScreenHelper(adbURL, serial, expected, checkOwner)
                helperPreparationFailure = nil
                automaticReadOwner?.complete(action: "screenHelperRepair")
                diagnostics.recordRing(code: ApprovedUSBScreenBootstrap.Milestone.prepared.rawValue, .mac)
                return true
            } catch {
                helperPreparationFailure = .classify(error)
                diagnostics.recordRing(code: ApprovedUSBScreenBootstrap.Milestone.failed.rawValue, .mac)
                guard ScreenOperationFailure.classify(error).offersConnectionRepair, attempts < 3 else { throw error }
                try await retrySleep(retryDelay)
                retryDelay *= 2
            }
        }
    }

    private func prepareADBBootstrap(deviceID expected: String, kind: SharedADBBootstrapOwner.Kind) async throws
        -> SharedADBBootstrapOwner.Lease
    {
        guard let configuration, let client, state.isConnected, preferences.policy.connectionPermitted,
            expected == deviceID, expected == pairings.main?.deviceID
        else { throw MobileDataError.notConnected }
        let generation = connectionGeneration
        return try await adbBootstrap.borrow(
            kind: kind, scope: .init(generation: generation, client: ObjectIdentifier(client)),
            isCurrent: { [weak self] in
                guard let self else { return false }
                return generation == self.connectionGeneration && self.state.isConnected && expected == self.deviceID
                    && expected == self.pairings.main?.deviceID
            }, preparePeer: { try await client.preparePeerTransport() },
            makeBridge: { [connection, weak self] stopped in
                let configured = configuration.screenADBPort
                let port: UInt16 =
                    if connection.phoneAuthorizationRequired { 1 } else if configured == 5555 { configured } else {
                        self?.productStatus?.localADBEndpoint.flatMap { NetworkEndpoint.parse($0) }?.port ?? configured
                    }
                return .init(RelayADBTunnel(remotePort: port, client: client, onStopped: stopped))
            })
    }

    func configureScreenConnection(_ endpoint: NetworkEndpoint) {
        screenOwner.remember(endpoint: endpoint, selectedDeviceID: connection.selectedDeviceID)
        connection.useTemporaryEndpoint(endpoint)
        mirror.useRelayOptions(preferences.policy.mobileScreenOptions, serial: endpoint.description)
    }

    func closeScreen(notifyPeer: Bool = true) async {
        _ = detachScreen()
    }

    func closeAudioEndpoint(_ id: String, notifyPeer: Bool = true) async {
    }

    func prepareCompanionUpdateRoute(deviceID expected: String) async throws -> CompanionUpdateLease {
        try await probeWaitingPhone()
        if let client, client.secureContext.ready, state.isConnected, expected == deviceID,
            expected == pairings.main?.deviceID, preferences.policy.connectionPermitted
        {
            let generation = connectionGeneration
            let gateway = try await client.gatewayConnection()
            return CompanionUpdateLease(
                serial: "gateway:" + expected, adbURL: nil, label: L10n.render("인터넷"),
                isCurrent: { [weak self] in
                    self?.connectionGeneration == generation && self?.deviceID == expected
                        && self?.state.isConnected == true
                }, release: {},
                gateway: GatewayUpdateRoute(
                    connection: gateway, bulk: { id in try await client.bulkConnection(transferID: id) }))
        }
        guard let adbURL = connection.tool(.adb).executableURL else { throw MobileDataError.notConnected }
        let generation = connectionGeneration
        let shared = try await prepareADBBootstrap(deviceID: expected, kind: .update)
        let identity: ProductStatus = try await ADBClient(executableURL: adbURL, runner: runner)
            .product(ProductRequest(action: "status", target: expected), serial: shared.endpoint.description)
        try Task.checkCancellation()
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return generation == self.connectionGeneration && self.state.isConnected
                && self.preferences.policy.connectionPermitted && self.deviceID == expected
                && self.pairings.main?.deviceID == expected && self.adbBootstrap.owns(shared.id)
        }
        guard isCurrent(), identity.deviceID == expected, await shared.isAlive else {
            throw ProductError.changedDevice
        }
        return CompanionUpdateLease(
            serial: shared.endpoint.description, adbURL: adbURL,
            label: L10n.render("인터넷"), isCurrent: isCurrent, release: {})
    }

    var helperStatusReceived: ((String, String) -> Void)?
    var helperAvailable: Bool {
        client?.secureContext.ready == true
            && client?.secureContext.channel.negotiatedCapabilities.contains(HelperWire.capability) == true
    }
    var doppPhoneRoute: DoppPhoneRoute? {
        guard let client, client.secureContext.ready,
            client.secureContext.channel.negotiatedCapabilities.contains(DoppPhoneContract.capability),
            let device = deviceID, device == pairings.main?.deviceID
        else { return nil }
        let context = client.secureContext
        return DoppPhoneRoute(key: context.owner, version: productStatus?.appVersionCode) { [weak self] snapshot in
            let reply = try await context.request(
                ProductRequest(
                    action: DoppPhoneContract.action,
                    parameters: ["payload": try snapshot.payload()], target: device), timeout: 8)
            guard self?.deviceID == device else { throw ProductError.changedDevice }
            return try reply.decode(DoppPhoneContract.Reply.self)
        }
    }
    var helperMinor: Int {
        client?.secureContext.channel.negotiatedCapabilities.contains(HelperWire.judgeCapability) == true
            ? 3
            : (client?.secureContext.channel.negotiatedCapabilities.contains(HelperWire.authorityCapability) == true
                ? 2
                : (client?.secureContext.channel.negotiatedCapabilities.contains(HelperWire.minorCapability) == true
                    ? 1 : 0))
    }
    func helperRequest(_ request: HelperWireRequest) async throws -> HelperWireReply {
        guard helperAvailable, let client, let device = deviceID, device == pairings.main?.deviceID else {
            throw HelperError.unavailable
        }
        let result = try await client.secureContext.request(
            ProductRequest(
                action: HelperWire.action(request.value["kind"].string ?? ""),
                parameters: ["payload": try request.value.text()], target: device),
            timeout: HelperWire.productRequestTimeout)
        guard device == pairings.main?.deviceID else { throw HelperError.wrongPeer }
        return try result.decode(HelperWireReply.self)
    }
    func helperKeyOffer(_ payload: String, target: String) async throws -> ProductReply {
        guard helperAvailable, let client, client.secureContext.ready, deviceID == target,
            pairings.main?.deviceID == target,
            client.secureContext.channel.negotiatedCapabilities.contains("helperSyncV1")
        else { throw HelperError.unavailable }
        let reply = try await client.secureContext.request(
            ProductRequest(action: "helperKeyOffer", parameters: ["payload": payload], target: target), timeout: 5)
        guard client.secureContext.ready, deviceID == target, pairings.main?.deviceID == target else {
            throw HelperError.wrongPeer
        }
        return reply
    }
    var supportsGatewayUtilities: Bool {
        client?.secureContext.ready == true
            && client?.secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2") == true
    }
    func permissionRequestTransport(deviceID expected: String) throws -> PermissionRequestTransport {
        guard let client, state.isConnected, expected == deviceID, expected == pairings.main?.deviceID,
            preferences.policy.connectionPermitted
        else { throw ProductError.notConnected }
        let context = client.secureContext
        let lifetime = client.controlRouteLifetime
        let registry = sessionRegistry
        guard context.channel.negotiatedCapabilities.contains(PermissionRequestContract.capability) else {
            throw V2Error.capabilityRequired
        }
        let generation = connectionGeneration
        let owner = PermissionRequestOwner(
            pairingID: context.credentials.pairingID,
            session: try MacControlV2Adapter.sessionUUID(context.channel.authenticatedSessionID ?? ""),
            route: client.controlRouteID, deviceID: expected)
        let live: @Sendable () async -> Bool = { [weak self] in
            await MainActor.run {
                guard let self else { return false }
                return self.connectionGeneration == generation && self.client === client && self.state.isConnected
                    && self.deviceID == expected && self.pairings.main?.deviceID == expected
                    && self.preferences.policy.connectionPermitted
                    && lifetime.isOpen && context.permitsApplicationTraffic && registry.isCurrent(context)
            }
        }
        return .init(
            owner: owner, isLive: live,
            exchange: { [weak self] input in
                guard let self, await live() else { throw ProductError.changedDevice }
                let reply = try await self.requestReply(
                    ProductRequest(
                        action: PermissionRequestContract.action,
                        parameters: input.productParameters(targetDeviceID: expected), target: expected), client: client
                )
                guard await live() else { throw ProductError.changedDevice }
                return try reply.decode(PermissionRequestSnapshot.self)
            })
    }
    func requestGatewayUtility(_ utility: GatewayUtility, deviceID expected: String) async throws
        -> GatewayUtilityResult
    {
        try await probeWaitingPhone()
        guard let client, supportsGatewayUtilities else { throw V2Error.capabilityRequired }
        guard state.isConnected, preferences.policy.connectionPermitted,
            expected == deviceID, expected == pairings.main?.deviceID
        else { throw ProductError.changedDevice }
        let generation = connectionGeneration
        let result: GatewayUtilityResult = try await request(ProductRequest(action: utility.rawValue, target: expected))
        try Task.checkCancellation()
        guard generation == connectionGeneration, self.client === client, supportsGatewayUtilities,
            state.isConnected, expected == deviceID, expected == pairings.main?.deviceID,
            preferences.policy.connectionPermitted
        else { throw ProductError.changedDevice }
        return result
    }
    @discardableResult func wakeDisplay(deviceID expected: String) async throws -> PhoneWakeOutcome {
        guard !isWakingDisplay else { throw ProductError.notConnected }
        let generation = connectionGeneration
        isWakingDisplay = true
        defer { isWakingDisplay = false }
        try await probeWaitingPhone()
        let outcome = try await launchPhoneWake(deviceID: expected)
        try Task.checkCancellation()
        guard generation == connectionGeneration, state.isConnected, expected == deviceID,
            expected == pairings.main?.deviceID, preferences.policy.connectionPermitted,
            preferences.policy.permits(.screen)
        else { throw ProductError.changedDevice }
        return outcome
    }
    private func launchPhoneWake(deviceID expected: String) async throws -> PhoneWakeOutcome {
        if client?.secureContext.ready == true {
            guard expected == deviceID, expected == pairings.main?.deviceID else { throw ProductError.changedDevice }
            return try await requestGatewayWake { operation in
                try await self.requestGatewayUtility(operation, deviceID: expected)
            }
        }
        guard state.isConnected,
            preferences.policy.connectionPermitted, preferences.policy.permits(.screen),
            expected == deviceID, expected == pairings.main?.deviceID,
            let adbURL = connection.tool(.adb).executableURL
        else { throw MobileDataError.notConnected }
        let generation = connectionGeneration
        let adb = ADBClient(executableURL: adbURL, runner: runner)
        func launch(_ endpoint: NetworkEndpoint) async throws -> PhoneWakeOutcome {
            let identity: ProductStatus = try await adb.product(
                ProductRequest(action: "status", target: expected), serial: endpoint.description)
            try Task.checkCancellation()
            guard generation == connectionGeneration, state.isConnected, expected == deviceID,
                expected == pairings.main?.deviceID, identity.deviceID == expected,
                preferences.policy.connectionPermitted,
                identity.policy["screen"] == true, preferences.policy.permits(.screen)
            else { throw ProductError.changedDevice }
            try await adb.wakeDisplay(serial: endpoint.description)
            try Task.checkCancellation()
            guard generation == connectionGeneration, expected == deviceID,
                expected == pairings.main?.deviceID
            else { throw ProductError.changedDevice }
            let observed = try? await readDisplayState(adbURL, endpoint.description)
            return observed == .on ? .confirmed : .requested
        }
        let shared = try await prepareADBBootstrap(deviceID: expected, kind: .helper)
        return try await launch(shared.endpoint)
    }

    func requestGatewayWake(request: (GatewayUtility) async throws -> GatewayUtilityResult) async throws
        -> PhoneWakeOutcome
    {
        let accepted = try await request(.wake)
        guard accepted.requested else { throw GatewayError.closed }
        try Task.checkCancellation()
        let observed = try? await request(.displayState)
        try Task.checkCancellation()
        return observed?.state == .on ? .confirmed : .requested
    }

    private func detachScreen() -> (bridge: RelayADBTunnel?, endpoint: NetworkEndpoint?) {
        let retired = screenOwner.retire()
        mirror.clearGatewayTarget()
        if let endpoint = retired?.endpoint {
            mirror.clearRelayOptions(serial: endpoint.description)
            connection.clearTemporaryEndpoint()
            if let selectedDeviceID = retired?.selectedDeviceID,
                connection.devices.contains(where: { $0.id == selectedDeviceID && $0.isReady })
            {
                connection.selectedDeviceID = selectedDeviceID
            }
            if let local = connection.localRecoverySnapshot {
                connection.selectProvenLocalRoute(serial: local.device.serial)
            }
        }
        return (retired?.bridge, retired?.endpoint)
    }

    func prepareRawStream(serial: String) async throws -> (ScreenStreamSession, ScreenStreamSession.Launch)? {
        if serial.hasPrefix("gateway:") {
            let options = mirror.gatewayOptions(preferences.policy.mobileScreenOptions)
            return try await makeGatewayStream(options: options, primary: true)
        }
        if mirror.options.viewOnlyProjection { throw V2Error.capabilityRequired }
        if !ScreenStreamRecovery.requiresStream(serial: serial) || connection.isLocalBridge(serial) {
            return nil
        }
        guard ScreenStreamRecovery.requiresStream(serial: serial) else { return nil }
        guard let tunnel = screenOwner.bridge, screenOwner.restore?.endpoint.description == serial,
            adbBootstrap.owns(tunnel.id), state.isConnected, deviceID == pairings.main?.deviceID,
            let client, let adbURL = connection.tool(.adb).executableURL
        else { throw ScreenStreamWaiting() }
        let network = networkRoute
        let selection = effectiveScreenTransport.transport
        let relay = selection == .relay
        guard screenOwner.delay == 0 else { throw ScreenStreamWaiting() }
        let streamGeneration = screenOwner.beginPrimary()
        let generation = connectionGeneration
        if ScreenStreamRecovery.usesRealtime(selection) && !googleVideoSupported {
            throw ScreenPathSelectionError(L10n.render("폰 앱이 실시간 영상을 지원하지 않아요."))
        }
        if ScreenStreamRecovery.usesRealtime(selection) {
            let profile = preferences.policy.mobileScreenOptions
            let google = GoogleScreenReceiver.Options(
                maxSize: profile.maxSize, fps: profile.maxFPS,
                bitrate: profile.videoBitRateMbps * 1_000_000, codec: profile.videoCodec.rawValue,
                localBitrateMbps: mirror.options.videoBitRateMbps)
            let session = ScreenStreamSession(client: client, phoneVersion: productStatus?.appVersionCode) {
                [weak self] in
                guard let self, generation == connectionGeneration, streamGeneration == screenOwner.generation else {
                    return
                }
                mirror.suspendForRecovery(preservingProtection: true)
                retryScreenStream(
                    generation: generation, streamGeneration: streamGeneration, network: network, relay: relay)
                Task { await ProductDiagnostics.shared.record("screen.googleRetry") }
            }
            _ = screenOwner.adopt(session, generation: streamGeneration)
            do {
                let launch = try await session.start(
                    adbURL: adbURL, serial: serial, runner: runner, googleOptions: google)
                guard generation == connectionGeneration, streamGeneration == screenOwner.generation, state.isConnected
                else {
                    session.stop()
                    throw CancellationError()
                }
                await ProductDiagnostics.shared.record("screen.googleReady")
                screenOwner.ready(network: network)
                return (session, launch)
            } catch {
                session.stop()
                guard streamGeneration == screenOwner.generation else { throw CancellationError() }
                screenOwner.discard(generation: streamGeneration)
                guard generation == connectionGeneration, state.isConnected else { throw CancellationError() }
                if ConnectionFailure.classify(error).isPermanent {
                    screenOwner.setProblem(error.localizedDescription)
                    throw error
                }
                retryScreenStream(
                    generation: generation, streamGeneration: streamGeneration, network: network, relay: relay)
                await ProductDiagnostics.shared.record("screen.googleSetupRetry")
                throw ScreenStreamWaiting()
            }
        }
        guard rawStreamSupported else {
            throw ScreenPathSelectionError(L10n.render("선택한 영상 경로를 쓸 수 없어요. 자동 선택으로 다시 연결해 주세요."))
        }
        let route: RelayTunnelRoute
        do { route = try selection.tunnelRoute.resolved(directReady: await client.isDirectTransportReady()) } catch {
            guard generation == connectionGeneration, streamGeneration == screenOwner.generation else {
                throw CancellationError()
            }
            retryScreenStream(
                generation: generation, streamGeneration: streamGeneration, network: network, relay: relay)
            throw ScreenStreamWaiting()
        }
        guard generation == connectionGeneration, streamGeneration == screenOwner.generation else {
            throw CancellationError()
        }
        let legacy = ScreenStreamSession(client: client) { [weak self] in
            guard let self, generation == connectionGeneration, streamGeneration == screenOwner.generation else {
                return
            }
            mirror.suspendForRecovery(preservingProtection: true)
            retryScreenStream(
                generation: generation, streamGeneration: streamGeneration, network: network, relay: relay)
            Task { await ProductDiagnostics.shared.record("screen.rawStreamRetry") }
        }
        _ = screenOwner.adopt(legacy, generation: streamGeneration)
        do {
            let launch = try await legacy.start(adbURL: adbURL, serial: serial, runner: runner)
            guard generation == connectionGeneration, streamGeneration == screenOwner.generation, state.isConnected
            else {
                legacy.stop()
                throw CancellationError()
            }
            await ProductDiagnostics.shared.record("screen.rawStreamReady")
            screenOwner.ready(network: network)
            await ProductDiagnostics.shared.record(
                route == .direct ? "screen.path.directStream" : "screen.path.wssRelay")
            return (legacy, launch)
        } catch {
            legacy.stop()
            guard streamGeneration == screenOwner.generation else { throw CancellationError() }
            screenOwner.discard(generation: streamGeneration)
            guard generation == connectionGeneration, state.isConnected else { throw CancellationError() }
            if ConnectionFailure.classify(error).isPermanent {
                screenOwner.setProblem(error.localizedDescription)
                throw error
            }
            retryScreenStream(
                generation: generation, streamGeneration: streamGeneration, network: network, relay: relay)
            throw ScreenStreamWaiting()
        }
    }

    func retryScreenStream(
        generation: UUID, streamGeneration: UUID, network: String, relay: Bool,
        reason: ScreenPathState.Failure = .disconnected,
        gatewayError: GatewayError? = nil
    ) {
        guard generation == connectionGeneration, streamGeneration == screenOwner.generation else { return }
        screenOwner.failed(
            generation: streamGeneration, network: network, relay: relay, connected: state.isConnected,
            reason: reason, gatewayError: gatewayError, retryMessage: screenRetryMessage,
            mayWake: { [weak self] in
                guard let self else { return false }
                return connectionGeneration == generation && state.isConnected
                    && preferences.policy.connectionPermitted && preferences.policy.permits(.screen)
                    && deviceID == pairings.main?.deviceID && mirror.wantsScreen
            }, wake: { [weak self] in self?.onScreenRecoveryRequested?() })
    }

    private func makeGatewayStream(options: ScrcpyOptions, primary: Bool) async throws -> (
        ScreenStreamSession, ScreenStreamSession.Launch
    ) {
        guard let client, client.secureContext.ready, deviceID == pairings.main?.deviceID,
            preferences.policy.permits(.screen)
        else { throw MobileDataError.notConnected }
        let realtimeClient =
            client.secureContext.channel.negotiatedCapabilities.contains(RealtimeScreenSignal.capability)
            ? client : nil
        return try await startGatewayStream(options: options, primary: primary, realtimeClient: realtimeClient) {
            try await client.gatewayConnection()
        }
    }

    func startGatewayStream(
        options: ScrcpyOptions, primary: Bool,
        realtimeClient: RelayWebSocketClient? = nil,
        connect: () async throws -> GatewayConnection
    ) async throws
        -> (ScreenStreamSession, ScreenStreamSession.Launch)
    {
        let generation = connectionGeneration
        let network = networkRoute
        let selection = effectiveScreenTransport.transport
        let relay = selection == .relay
        let realtime =
            primary && (options.viewOnlyProjection || ScreenStreamRecovery.usesRealtime(selection))
            && realtimeClient != nil
        let failures = screenOwner.attempts(network: network, relay: relay)
        if primary, let failure = screenOwner.failure(network: network), !failure.isTransient,
            let error = failure.gatewayError
        {
            throw error
        }
        guard !primary || screenOwner.delay == 0 else { throw ScreenStreamWaiting() }
        let streamGeneration = primary ? screenOwner.beginPrimary() : screenOwner.generation
        if primary { screenOwner.connecting(attempt: failures + 1, relay: relay) }
        do {
            let gateway = try await connect()
            guard generation == connectionGeneration, !Task.isCancelled,
                !primary || streamGeneration == screenOwner.generation
            else { throw CancellationError() }
            let session = ScreenStreamSession(
                gateway: gateway, phoneVersion: productStatus?.appVersionCode,
                diagnosticRole: primary ? 1 : 2, realtimeClient: realtime ? realtimeClient : nil
            ) { [weak self] in
                guard let self, primary, generation == connectionGeneration, streamGeneration == screenOwner.generation
                else { return }
                mirror.suspendForRecovery(preservingProtection: true)
                retryScreenStream(
                    generation: generation, streamGeneration: streamGeneration, network: network, relay: relay)
            }
            let expected = pairings.main?.deviceID
            session.writeLargeClipboard = { [weak self] clipboard in
                guard let self, let expected, generation == self.connectionGeneration, self.deviceID == expected else {
                    throw ProductError.changedDevice
                }
                let revision = Int64(max(0, NSPasteboard.relay.changeCount))
                let value: ProductClipboard = try await self.request(
                    ProductRequest(
                        action: "clipboardSet",
                        parameters: [
                            "text": clipboard.text, "revision": String(revision),
                            "observedAtMacMilliseconds": String(Int64(Date().timeIntervalSince1970 * 1_000)),
                        ], target: expected))
                let result = try ClipboardDeliveryResult.result(value, revision: revision)
                guard result.confirmedApplied else {
                    throw GatewayError.rejected(result.phoneRejectionReason ?? .unavailable)
                }
            }
            session.onControlFailure = { [weak self] error in self?.publishFailure(error) }
            session.restoreHelper = { [weak self] in
                guard let expected else { return false }
                return try await self?.restoreScreenHelper(deviceID: expected) ?? false
            }
            if primary { _ = screenOwner.adopt(session, generation: streamGeneration) }
            do {
                let launch = try await session.startGateway(options: options)
                guard generation == connectionGeneration, deviceID == pairings.main?.deviceID,
                    !primary || streamGeneration == screenOwner.generation
                else { throw CancellationError() }
                if primary {
                    screenOwner.ready(network: network, relay: relay)
                }
                return (session, launch)
            } catch {
                session.stop()
                throw error
            }
        } catch {
            guard generation == connectionGeneration, !Task.isCancelled,
                !primary || streamGeneration == screenOwner.generation
            else { throw CancellationError() }
            guard primary else { throw error }
            screenOwner.discard(generation: streamGeneration)
            if case .rejected(let code)? = error as? GatewayError {
                let refusal: [V2ErrorCode: ProductDiagnostics.RingEvent] = [
                    .busy: .screenStartBusy,
                    .unavailable: .screenStartUnavailable, .expired: .screenStartExpired,
                ]
                if let event = refusal[code] { diagnostics.recordRing(event, .phone) }
            }
            let rejection: V2ErrorCode?
            switch error as? GatewayError {
            case .rejected(let code) where ![.busy, .unavailable, .shell_bootstrap_required, .expired].contains(code):
                rejection = code
            case .unsupportedProfile: rejection = .unsupported_operation
            case .wrongRoute: rejection = .permission
            case .sequence: rejection = .invalid
            default: rejection = nil
            }
            if let rejection {
                screenOwner.rejected(
                    network: network, reason: .bootstrap, error: error as? GatewayError,
                    attempts: failures + 1, relay: relay, code: rejection)
                throw error
            }
            if ConnectionFailure.classify(error).isPermanent { throw error }
            let reason: ScreenPathState.Failure
            if (error as? GatewayError) == .directUnavailable {
                reason = .directUnavailable
            } else if case RelayWebSocketError.peerUnavailable = error {
                reason = .directUnavailable
            } else {
                reason = .bootstrap
            }
            retryScreenStream(
                generation: generation, streamGeneration: streamGeneration, network: network, relay: relay,
                reason: reason, gatewayError: error as? GatewayError)
            throw ScreenStreamWaiting()
        }
    }

    private var screenRetryMessage: String {
        effectiveScreenTransport.transport == .relay
            ? L10n.render("인터넷 중계 연결을 세 번 시도했지만 연결되지 않았어요. 다시 시도해 주세요.")
            : ConnectionEngineError.retryExhausted.localizedDescription
    }

    func request<T: Decodable & Sendable>(
        _ request: ProductRequest,
        as type: T.Type = T.self
    ) async throws -> T {
        if sessionRole == .owner, request.transportRequestID == nil,
            let lane = AutomaticReadCoordinator.lane(for: request.action)
        {
            try await recoverWaitingAutomaticReadiness()
            return try await automaticReads.read(
                key: AutomaticReadCoordinator.key(
                    action: request.action,
                    parameters: request.parameters, target: request.target, type: type), lane: lane,
                priority: AutomaticReadCoordinator.priority(for: request.action), transport: .mobileData,
                scope: connectionGeneration.uuidString
            ) { [self] in
                try await self.ensureAutomaticReadiness()
                let attempt = ProductRequest(
                    action: request.action, parameters: request.parameters, target: request.target)
                return try await self.requestAdmitted(attempt, as: type)
            }
        }
        return try await requestAdmitted(request, as: type)
    }

    func requestAdmitted<T: Decodable & Sendable>(_ request: ProductRequest, as type: T.Type = T.self) async throws -> T
    {
        if RequestFailureContext.current == nil {
            let context = RequestFailureContext()
            do {
                return try await RequestFailureContext.$current.withValue(context) {
                    try await self.requestAdmitted(request, as: type)
                }
            } catch {
                if !(error is CancellationError) {
                    diagnostics.recordRequestFailure(
                        error, action: request.action,
                        automatic: AutomaticReadCoordinator.lane(for: request.action) != nil, context: context)
                }
                throw error
            }
        }
        try Task.checkCancellation()
        guard (state.isConnected || isWaiting), profileID == pairings.main?.id,
            deviceID == pairings.main?.deviceID, let client
        else { throw MobileDataError.notConnected }
        guard request.target.isEmpty || request.target == deviceID else { throw ProductError.changedDevice }
        let generation = connectionGeneration
        if isWaiting { RequestFailureContext.current?.mark(.alreadyWaiting) }
        if isWaiting, !client.secureContext.ready {
            let probe = try await requestReply(ProductRequest(action: "status", target: deviceID ?? ""), client: client)
            let status = try probe.decode(ProductStatus.self)
            guard generation == connectionGeneration else { throw ProductError.changedDevice }
            apply(status, source: client)
        }
        let reply = try await requestReply(request, client: client)
        try Task.checkCancellation()
        guard generation == connectionGeneration, profileID == pairings.main?.id else {
            throw ProductError.changedDevice
        }
        let offset = client.secureContext.phoneClockOffset
        return try await BackgroundWork.run {
            try reply.decode(type, clipboardAction: request.action, phoneClockOffset: offset)
        }
    }

    private var isWaiting: Bool {
        if case .waiting = state { return true }
        return false
    }

    private func probeWaitingPhone() async throws {
        guard isWaiting else { return }
        try await refreshStatus(target: deviceID ?? "")
    }

    private func refreshStatus(target: String) async throws {
        let source = client
        let status: ProductStatus = try await request(ProductRequest(action: "status", target: target))
        apply(status, source: source)
    }

    func queuedFileTransfer(target: String, feature: ProductFeature = .files) async throws -> QueuedFileTransferSession
    {
        try requireFileTransferFeature(feature)
        try await probeWaitingPhone()
        let peer = try transferPeerSnapshot()
        guard peer.deviceID == target else { throw ProductError.changedDevice }
        if let client { try await client.preparePeerTransport() }
        try ensureCurrent(peer, feature: feature)
        return QueuedFileTransferSession(
            peer: peer, endpoint: directFileTransferEndpoint(peer: peer, feature: feature), worker: fileTransfer)
    }

    nonisolated static func phoneRequestIsUnreachable(_ error: Error) -> Bool {
        if case MobileDataError.notConnected = error { return true }
        if case MobileDataError.timeout = error { return true }
        return false
    }

    private func transferPeerSnapshot() throws -> DirectFileTransferPeer {
        guard state.isConnected else { throw MobileDataError.notConnected }
        guard let profileID, let deviceID, let main = pairings.main,
            profileID == main.id, deviceID == main.deviceID
        else { throw ProductError.changedDevice }
        return DirectFileTransferPeer(
            generation: connectionGeneration, profileID: profileID, deviceID: deviceID,
            pairingID: client?.secureContext.credentials.pairingID)
    }

    private func ensureCurrent(_ snapshot: DirectFileTransferPeer) throws {
        try Task.checkCancellation()
        guard snapshot.generation == connectionGeneration,
            snapshot.profileID == profileID,
            snapshot.profileID == pairings.main?.id,
            snapshot.deviceID == deviceID,
            snapshot.deviceID == pairings.main?.deviceID
        else { throw ProductError.changedDevice }
        guard state.isConnected else { throw MobileDataError.notConnected }
    }

    private func ensureCurrent(_ peer: DirectFileTransferPeer, feature: ProductFeature) throws {
        try ensureCurrent(peer)
        try requireFileTransferFeature(feature)
    }

    private func directFileTransferEndpoint(peer: DirectFileTransferPeer, feature: ProductFeature = .files)
        -> DirectFileTransferEndpoint
    {
        DirectFileTransferEndpoint(
            bulkValidatesPeer: true,
            bulkConnect: { [weak self] id, peer in
                guard let self else { throw ProductError.notConnected }
                return try await self.bulkFileConnection(id, peer: peer, feature: feature)
            },
            transferState: { [weak self] id, phase in
                await self?.setFileTransferState(id, phase: phase, peer: peer, feature: feature)
            },
            request: { [weak self] request, peer in
                guard let self else { throw ProductError.notConnected }
                return try await self.directFileTransferReply(request, peer: peer, feature: feature)
            },
            validatePeer: { [weak self] peer in
                guard let self else { throw ProductError.notConnected }
                try await self.ensureCurrent(peer, feature: feature)
            },
            publishReceivedFile: { [weak self] staged, directory, name, peer in
                guard let self else { throw ProductError.notConnected }
                return try await self.publishReceivedFile(
                    staged: staged,
                    directory: directory,
                    name: name,
                    peer: peer, feature: feature
                )
            },
            validatePublishedOwner: { [weak self] peer in
                guard let self else { throw ProductError.notConnected }
                try await self.ensurePublishedOwner(peer, feature: feature)
            }
        )
    }

    private func ensurePublishedOwner(_ peer: DirectFileTransferPeer, feature: ProductFeature) throws {
        try Task.checkCancellation()
        guard let main = pairings.main, peer.profileID == main.id, peer.deviceID == main.deviceID
        else { throw ProductError.changedDevice }
        guard feature == .files || feature == .photos, preferences.policy.connectionPermitted,
            preferences.policy.permits(feature)
        else { throw ProductError.remote("permission") }
    }

    private func bulkFileConnection(_ id: String, peer: DirectFileTransferPeer, feature: ProductFeature) async throws
        -> BulkTransferConnection?
    {
        try ensureCurrent(peer, feature: feature)
        guard let client else { throw ProductError.notConnected }
        let result = try await client.bulkConnection(transferID: id)
        do { try ensureCurrent(peer, feature: feature) } catch {
            result?.close()
            throw error
        }
        guard let base = result else { return nil }
        return BulkTransferConnection(
            transport: base.transport, inbox: base.inbox,
            send: { [weak self] bytes, kind in
                guard let self else { throw ProductError.notConnected }
                try await self.ensureCurrent(peer, feature: feature)
                try await base.send(bytes, kind)
                try await self.ensureCurrent(peer, feature: feature)
            }, close: base.close)
    }
    func reconcileFileTransfer(id: String, cancel: Bool = false, feature: ProductFeature = .files) async throws
        -> FileTransferPhase
    {
        try requireFileTransferFeature(feature)
        try await probeWaitingPhone()
        let peer = try transferPeerSnapshot()
        return try await fileTransfer.reconcileFileTransfer(
            id: id, cancel: cancel, feature: feature, peer: peer,
            endpoint: directFileTransferEndpoint(peer: peer, feature: feature))
    }

    private func setFileTransferState(
        _ id: String, phase: FileTransferPhase, peer: DirectFileTransferPeer, feature: ProductFeature
    ) {
        guard (try? ensureCurrent(peer, feature: feature)) != nil else { return }
        fileTransferID = id
        fileTransferPhase = phase
    }

    private func directFileTransferReply(
        _ request: ProductRequest,
        peer: DirectFileTransferPeer, feature: ProductFeature
    ) async throws -> ProductReply {
        try ensureCurrent(peer, feature: feature)
        guard request.target == peer.deviceID, let client else { throw ProductError.changedDevice }
        let reply = try await requestReply(request, client: client)
        try ensureCurrent(peer, feature: feature)
        return reply
    }

    private func updateTransferProgress(
        _ update: DirectFileTransferProgressUpdate,
        peer: DirectFileTransferPeer
    ) {
        guard (try? ensureCurrent(peer, feature: .files)) != nil else { return }
        guard progressGate.shouldPublish(bytes: update.completedBytes, total: update.totalBytes) else { return }
        message = "\(update.completedBytes) / \(update.totalBytes) bytes"
    }

    private func publishReceivedFile(
        staged: URL,
        directory: URL,
        name: String,
        peer: DirectFileTransferPeer, feature: ProductFeature
    ) throws -> URL {
        try ensureCurrent(peer, feature: feature)
        let url = try ReceivedFileCommit.publish(
            staged: staged,
            directory: directory,
            name: name
        )
        return url
    }

    private func requestReply(
        _ request: ProductRequest,
        client: RelayWebSocketClient
    ) async throws -> ProductReply {
        try await client.secureContext.request(request, phoneVersionCode: productStatus?.appVersionCode)
    }

    private func retireRelayClient() {
        guard let previous = client else { return }
        client = nil
        relayRetirement = Task { await previous.disconnect() }
    }

    private struct MaintenanceReceipt: Decodable, Sendable {}

    private func startConnection(_ configuration: RelayConnectionConfiguration) {
        guard !configuration.localOnly, !internetConnectionSuspended else { return }
        waitingToRetry = nil
        guard sessionRole == .owner else { return }
        staleDomains.formUnion([.device, .calls, .messages, .notifications, .contacts])
        rawStreamSupported = false
        googleVideoSupported = false
        screenOwner.cancelRetry()
        macControlGeneration = nil
        macControlSequences.reset()
        peerHandshake.reset()
        resetPeerIdlePeriod()
        guard networkAvailable else {
            ProductDiagnostics.shared.recordStartup(.internetRoute, .networkUnavailable)
            state = .reconnecting
            message = PhoneGap.macOffline.title
            return
        }
        let generation = UUID()
        connectionGeneration = generation
        authenticationWaiting = false
        connectionTask?.cancel()
        retireRelayClient()
        connectionTask = Task { [weak self] in
            guard let self else { return }
            var delay = 0.5
            var restart: RelayPeerRestartBootstrap?
            while !Task.isCancelled, connectionGeneration == generation {
                var active: RelayWebSocketClient?
                do {
                    let owner = UUID()
                    let held = pairings.main?.deviceID.map { sessionRegistry.isPhoneHeld(deviceID: $0) } ?? false
                    let context = try sessionRegistry.session(
                        configuration: configuration, owner: owner, route: .relay,
                        freshBootstrap: held || restart != nil)
                    let main = pairings.main
                    let endpoint = try RelayMacEndpoint(
                        configuration: configuration, localOrigin: main?.macRelayURL,
                        relayVersion: main?.relayProtocolVersion ?? 1)
                    let socket = try makeRelayClient(context, endpoint, owner, restart, !held)
                    restart = nil
                    active = socket
                    client = socket
                    let scope = MobileConnectionScope(generation: generation, client: ObjectIdentifier(socket))
                    receivingScope = scope
                    state = .connecting
                    await socket.observePhoneActivity { [weak self, weak socket] at, heartbeat in
                        Task { @MainActor in
                            guard let self, let socket, self.client === socket else { return }
                            self.updatePhonePresence(
                                now: V2MonotonicClock.now(), authenticatedAt: at,
                                negotiatedHeartbeat: heartbeat, peerPresenceAvailable: socket.endpoint.relayVersion == 2
                            )
                        }
                    }
                    try await socket.connect()
                    try await Self.receiveMessages(
                        socket: socket,
                        identify: { [weak self] in
                            guard let self else { throw CancellationError() }
                            guard client === socket, let authenticatedMain = pairings.main,
                                profileID == authenticatedMain.id,
                                socket.secureContext.credentials.device.deviceID == authenticatedMain.deviceID
                            else { throw ProductError.changedDevice }
                            deviceID = authenticatedMain.deviceID
                        }
                    ) { [weak self] received in
                        guard let self, self.connectionGeneration == generation, self.receivingScope == scope else {
                            return
                        }
                        do {
                            if let envelope = received.envelope {
                                try await self.apply(envelope, receiveScope: scope)
                            } else {
                                try await self.applySecure(received, socket: socket)
                            }
                        } catch {}
                    }
                } catch {
                    if state.isConnected { delay = 0.5 }
                    let closeCause = await active?.lastCloseCause()
                    await active?.disconnect()
                    guard !Task.isCancelled, connectionGeneration == generation else { return }
                    if let seed = error as? RelayPeerRestartBootstrap { restart = seed }
                    if restart == nil {
                        let code = diagnostics.recordFailure(error, connectionStage: .receiving)
                        let ring = ProductDiagnostics.connectionRing(error, code: code, cause: closeCause)
                        diagnostics.recordRing(code: ring.code, ring.initiator)
                    }
                    if ConnectionFailure.classify(error) == .authentication {
                        active?.secureContext.close()
                        client = nil
                        let wait = authenticationBackoff.failed()
                        ProductDiagnostics.shared.recordStartup(
                            .internetRoute, .authenticationBlocked,
                            deviceCount: pairings.value.devices.count, mainPresent: pairings.main != nil)
                        state = authenticationBackoff.showsFailure ? Self.failedState(error) : .reconnecting
                        if !networkAvailable {
                            connectionTask = nil
                            return
                        }
                        authenticationWaiting = true
                        do { try await retrySleep(wait) } catch {
                            if connectionGeneration == generation {
                                authenticationWaiting = false
                                connectionTask = nil
                            }
                            return
                        }
                        guard !Task.isCancelled, connectionGeneration == generation else { return }
                        authenticationWaiting = false
                        delay = 0.5
                        continue
                    }
                    client = nil
                    state = .reconnecting
                    if !networkAvailable {
                        connectionTask = nil
                        return
                    }
                    if restart != nil {
                        delay = 0.5
                        continue
                    }
                    if let device = localRouteDeviceID,
                        let near = sessionRegistry.pathManager(deviceID: device).current,
                        [.usb, .lan, .wirelessADB].contains(near.kind)
                    {
                        connectionTask = nil
                        return
                    }
                    do { try await retrySleep(delay) } catch { return }
                    delay = min(5, delay * 2)
                }
            }
        }
    }
    private func networkChanged(
        available: Bool, route: String = "wake", remembersScreen: Bool = true, force: Bool = false
    ) {
        let changed = networkChangeGate.observe(available: available, route: route, force: force)
        networkAvailable = available
        if changed || available, let client { Task { await client.networkEnvironmentChanged() } }
        if route != "wake" {
            screenNetwork = ScreenNetwork(
                route: route, remembersChoice: remembersScreen,
                relayRequest: changed ? nil : screenNetwork.relayRequest)
            screenOwner.selectNetwork(route)
        }
        if changed, available { authenticationRecovered() }
        if available, connectionTask == nil { start() }
    }

    private func sessionAuthenticated(deviceID device: String?) {
        guard let device, device == pairings.main?.deviceID else { return }
        authenticationRecovered()
    }

    private func authenticationRecovered() {
        guard authenticationBackoff.failures > 0 else { return }
        authenticationBackoff.clear()
        if case .failed = state { state = .reconnecting }
        guard authenticationWaiting || connectionTask == nil else { return }
        authenticationWaiting = false
        connectionTask?.cancel()
        connectionTask = nil
        start()
    }

    private func observeLocalRoute(deviceID device: String?) {
        guard sessionRole == .owner, let device, device != localRouteDeviceID else { return }
        cancelLocalRouteObservation?()
        localRouteDeviceID = device
        let paths = sessionRegistry.pathManager(deviceID: device)
        let presence = LocalCarrierPresence()
        let id = paths.observe { [weak self] carrier in
            guard presence.lost(local: carrier.map { [.usb, .lan, .wirelessADB].contains($0.kind) } ?? false) else {
                return
            }
            Task { @MainActor in self?.localCarrierLost(deviceID: device) }
        }
        cancelLocalRouteObservation = { paths.removeObserver(id) }
    }

    private func localCarrierLost(deviceID device: String) {
        guard device == localRouteDeviceID else { return }
        if authenticationBackoff.failures > 0 {
            authenticationRecovered()
        } else if networkAvailable, connectionTask == nil {
            start()
        }
    }
    func sharedRouteEnvironmentChanged(available: Bool, route: String, remembersScreen: Bool = true) async {
        networkChanged(available: available, route: route, remembersScreen: remembersScreen, force: true)
    }

    func apply(
        _ envelope: RelayEnvelope, observation: V2Observation? = nil,
        context: RelaySessionContext? = nil, receivedAt: TimeInterval = V2MonotonicClock.now(),
        receiveScope: MobileConnectionScope? = nil
    ) async throws {
        guard client?.secureContext.channel.state != .legacyLimited,
            context?.channel.state != .legacyLimited
        else { throw V2Error.updatePhone }
        let epoch = connectionGeneration
        let isCurrent: @MainActor () -> Bool = {
            epoch == self.connectionGeneration && (receiveScope == nil || self.receivingScope == receiveScope)
        }
        let decoded = try await snapshotDecoder.decode(envelope)
        guard isCurrent() else { throw CancellationError() }
        guard let profileID, profileID == pairings.main?.id else { throw ProductError.changedDevice }
        if envelope.kind != .hello && envelope.kind != .productStatus,
            deviceID == nil || deviceID != pairings.main?.deviceID
        {
            throw ProductError.changedDevice
        }
        var freshness = SnapshotFreshness(observation: observation, receivedAt: receivedAt)
        if let observation, let context {
            let decision = try context.consider(
                observation, receivedAt: receivedAt, callState: envelope.kind == .callEvent)
            guard decision == .applyFresh || decision == .applyStale else { return }
            freshness = SnapshotFreshness(decision: decision, observation: observation, receivedAt: receivedAt)
            if decision == .applyStale {
                staleDomains.insert(observation.domain)
            } else {
                staleDomains.remove(observation.domain)
            }
            if observation.domain == .device, decision != .applyFresh {
                productStatus = nil
                state = .waiting(lastSeen: lastAuthenticatedPhoneAt)
                message = state.label
                onStatus?(nil)
                return
            }
            if envelope.kind == .callEvent, decision != .applyFresh {
                if let client, context === client.secureContext {
                    Task { [weak self] in await self?.readCallState(using: client, generation: epoch) }
                }
                return
            }
        }
        switch envelope.kind {
        case .hello:
            phoneUpdateRequired = true
            let hello = try envelope.decodedPayload(as: RelayHello.self)
            try await pairings.update { try $0.bind(profileID, deviceID: hello.deviceID, name: hello.deviceName) }
            if remoteSessionGate.observe(hello.macControlSession) {
                await ProductDiagnostics.shared.record("direct.peerSessionChanged")
                throw RelayWebSocketError.peerUnavailable
            }
            rawStreamSupported = hello.screenStreamFormat == ScreenStreamContract.format
            googleVideoSupported = hello.screenMediaFormat == GoogleScreenMediaSignal.formatName
            if deviceID != hello.deviceID {
                pushedClipboard = nil
                snapshotRevisions.removeAll()
                snapshotNotifications = nil
                snapshotThreads = nil
                snapshotCalls = nil
                snapshotCallState = nil
            }
            let firstHello = !peerClockReady
            peerClockOffset = envelope.sentAtEpochMilliseconds - Int64(Date().timeIntervalSince1970 * 1_000)
            peerClockReady = true
            let peerRequested = hello.peerTransport == RelayWebSocketClient.peerTransportFormat
            let handshakeMode = RelayPeerHandshakeGate.mode(for: hello.peerHandshakeFormat)
            let tunnelRequested = hello.tunnelFormat == RelayTunnelWire.format
            var offeredMacControls = false
            if (tunnelRequested || handshakeMode == .sessionConfirmed), let client {
                var negotiated: [String: String] = [:]
                if peerRequested {
                    negotiated["peerTransport"] = RelayWebSocketClient.peerTransportFormat
                }
                if macControlHandler != nil,
                    let controlSession = hello.macControlSession, UUID(uuidString: controlSession) != nil
                {
                    negotiated["macControlFormat"] = MacControlContract.format
                    offeredMacControls = true
                }
                negotiated["clientSession"] = client.clientSessionID
                if handshakeMode == .sessionConfirmed {
                    negotiated["peerHandshakeFormat"] = RelayWebSocketClient.peerHandshakeFormat
                    negotiated["deviceID"] = hello.deviceID
                }
                let acknowledgementID = UUID().uuidString.lowercased()
                if handshakeMode == .sessionConfirmed {
                    peerHandshake.begin(
                        replyTo: acknowledgementID, generation: epoch,
                        clientSession: client.clientSessionID, deviceID: hello.deviceID,
                        peerRequested: peerRequested)
                }
                _ = try await client.send(
                    kind: .helloAcknowledged, payload: negotiated,
                    replyTo: envelope.id, id: acknowledgementID)
                guard isCurrent(), profileID == pairings.main?.id,
                    let currentClient = self.client, currentClient === client
                else {
                    throw ProductError.changedDevice
                }
            }
            guard isCurrent(), profileID == pairings.main?.id else { throw ProductError.changedDevice }
            deviceID = hello.deviceID
            macControlGeneration = offeredMacControls ? epoch : nil
            macControlSequences.beginSession(offeredMacControls ? hello.macControlSession : nil)
            if handshakeMode == .legacy, peerRequested {
                await client?.authorizePeerTransport()
            }
            if productStatus == nil { state = .connecting }
            if firstHello, let client {
                _ = try await client.send(
                    kind: .productRequest,
                    payload: RelayProductRequestPayload(
                        request: ProductRequest(
                            action: "relaySync",
                            parameters: peerContentParameters(refreshBattery: true).merging(snapshotRevisions) {
                                _, receipt in receipt
                            },
                            target: ""
                        ).withClockOffset(peerClockOffset)))
            }
            message = await client?.transportSummary() ?? L10n.render("인터넷 중계, 종단간 암호화")
        case .helloAcknowledged:
            guard let client, let deviceID else { break }
            let value = try envelope.decodedPayload(as: [String: String].self)
            let confirmation = peerHandshake.consume(
                replyTo: envelope.replyTo, payload: value,
                generation: epoch, clientSession: client.clientSessionID, deviceID: deviceID,
                arrivedViaWebSocket: true)
            guard confirmation == .available,
                isCurrent(), profileID == pairings.main?.id
            else { break }
            await client.authorizePeerTransport()
        case .productStatus:
            guard let status = decoded.status else { throw V2Error.invalid }
            guard pairings.value.accepts(deviceID: status.deviceID) else { throw ProductError.changedDevice }
            let source =
                observation?.delivery == .live && freshness.decision == .applyFresh
                    && context === client?.secureContext ? client : nil
            apply(status, source: source)
            rememberRevision(decoded.revision, key: "status")
            if needsSnapshotReplay {
                needsSnapshotReplay = false
                if observation == nil {
                    if let snapshotNotifications { _ = await onNotifications?(snapshotNotifications, .stale) }
                    if let snapshotThreads {
                        onMessageThreads?(snapshotThreads, .stale, snapshotRevisions["snapshot.messages"])
                    }
                    if let snapshotCalls { onCallHistory?(snapshotCalls, .stale, snapshotRevisions["snapshot.calls"]) }
                }
            }
        case .productReply:
            return
        case .macControlRequest:
            Task { [weak self] in
                do { try await self?.handleMacControl(envelope, generation: epoch) } catch {
                    ProductDiagnostics.shared.recordFailure(error)
                }
            }
        case .notificationSnapshot:
            guard let value = decoded.notifications else { throw V2Error.invalid }
            let ordered = value.ordered(observation)
            snapshotNotifications = ordered
            notificationAcknowledgementVersion += 1
            let acknowledgementVersion = notificationAcknowledgementVersion
            Task { @MainActor [weak self] in
                guard let self, isCurrent() else { return }
                if await onNotifications?(ordered, freshness) == true, isCurrent(),
                    acknowledgementVersion == notificationAcknowledgementVersion
                {
                    rememberRevision(decoded.revision, key: "notifications")
                    if let observation, observation.delivery == .live, ordered.isComplete, ordered.permissionGranted,
                        let context, context === client?.secureContext,
                        context.channel.negotiatedCapabilities.contains(V2Capabilities.readDelta)
                    {
                        _ = try? await context.request(
                            ProductRequest(
                                action: "relayPing",
                                parameters: [
                                    "notificationBase": observation.sequence,
                                    "automaticContentDownloads": automaticContentDownloadsAllowed() ? "true" : "false",
                                ], target: deviceID ?? ""))
                    }
                }
            }
        case .messageThreads:
            guard let value = decoded.threads else { throw V2Error.invalid }
            snapshotThreads = value
            onMessageThreads?(value, freshness, decoded.revision)
            rememberRevision(decoded.revision, key: "messages")
        case .callHistory:
            guard let value = decoded.calls else { throw V2Error.invalid }
            snapshotCalls = value
            onCallHistory?(value, freshness, decoded.revision)
            rememberRevision(decoded.revision, key: "calls")
        case .callEvent:
            guard let value = decoded.callState else { throw V2Error.invalid }
            snapshotCallState = value
            if let observation {
                onCallObservation?(value, Date(timeIntervalSince1970: Double(observation.observedAtMs) / 1_000))
            } else {
                onCallState?(value)
            }
            rememberRevision(decoded.revision, key: "callState")
        case .clipboard:
            guard !clipboardReceptionSuspended, preferences.policy.connectionPermitted,
                preferences.policy.permitsAutomaticClipboard(.phoneToMac)
            else { break }
            let needsRead = !freshness.isFresh()
            if needsRead {
                pushedClipboard = nil
            } else {
                var value = try envelope.decodedPayload(as: ProductClipboard.self)
                value.createdAtMacMilliseconds = ClipboardClockCalibration.macMilliseconds(
                    value.createdAtMilliseconds,
                    offset: context?.phoneClockOffset)
                guard !value.text.isEmpty, value.text.utf8.count <= SharingContract.maximumClipboardBytes else {
                    return
                }
                pushedClipboard = value
            }
            if incomingClipboard.hasBaseline(device: deviceID ?? "") {
                Task { [weak self] in _ = await self?.automaticallyReceiveClipboard(revisionChanged: needsRead) }
            }
        case .tunnelStatus, .tunnelData, .tunnelClose:
            await adbBootstrap.handle(envelope)
            await screenOwner.session?.handle(envelope)
        case .screenSignal:
            await screenOwner.session?.handle(envelope)
        default:
            break
        }
    }

    nonisolated static func initialRelaySyncRequest(
        target: String, revisions: [String: String], automaticContentDownloads: Bool = true
    ) -> ProductRequest {
        let content = ["automaticContentDownloads": automaticContentDownloads ? "true" : "false"]
        return ProductRequest(
            action: "relaySync",
            parameters: MacPeerStatus.parameters(authenticatedV2: true).merging(revisions) { _, applied in applied }
                .merging(content) { _, value in value }, target: target)
    }

    private func rememberRevision(_ value: String?, key: String) {
        if let value { snapshotRevisions["snapshot." + key] = value }
    }

    nonisolated private static func snapshotKind(_ domain: V2Domain, isEvent: Bool = false) -> RelayMessageKind? {
        switch domain {
        case .device: .productStatus
        case .notifications: .notificationSnapshot
        case .messages: .messageThreads
        case .calls: isEvent ? .callEvent : .callHistory
        case .clipboard: .clipboard
        default: nil
        }
    }

    private enum ReceiveLane: CaseIterable {
        case inputControl, screenAudio, requestsEvents, bulk
        case device, notifications, messages, calls, clipboard
        var buffering: AsyncStream<RelayReceivedMessage>.Continuation.BufferingPolicy {
            switch self {
            case .device, .notifications, .messages, .calls, .clipboard: .bufferingNewest(1)
            default: .unbounded
            }
        }
        static func lane(_ received: RelayReceivedMessage) -> Self {
            if received.established || received.nativeLANRestartHint != nil || received.peerPresent != nil {
                return .inputControl
            }
            if let kind = received.record?.kind, [.macControlRequest, .close, .rekey, .productReply].contains(kind) {
                return .inputControl
            }
            let snapshot = received.record?.message as? V2Snapshot
            switch received.envelope?.kind
                ?? snapshot.flatMap({ MobileDataController.snapshotKind($0.observation.domain) })
            {
            case .macControlRequest, .productReply, .hello, .helloAcknowledged: return .inputControl
            case .tunnelStatus, .tunnelData, .tunnelClose, .screenSignal: return .screenAudio
            case .productStatus: return .device
            case .notificationSnapshot: return .notifications
            case .messageThreads: return .messages
            case .callHistory: return .calls
            case .clipboard: return .clipboard
            case .callEvent, nil: return .requestsEvents
            default: return .bulk
            }
        }
    }
    nonisolated static func shouldBuffer(
        _ observation: V2Observation, authenticatedEpoch: String?,
        order: inout V2ObservationGate
    ) throws -> Bool {
        guard let authenticatedEpoch else { return false }
        try order.bindAuthenticatedEpoch(authenticatedEpoch)
        switch try order.consider(observation) {
        case .applyFresh, .applyStale: return true
        case .ignoreEpoch, .ignoreSequence: return false
        }
    }

    @concurrent private static func receiveMessages(
        socket: RelayWebSocketClient,
        identify: @escaping @MainActor @Sendable () throws -> Void,
        receive: @escaping @MainActor @Sendable (RelayReceivedMessage) async -> Void
    ) async throws {
        let lanes = Dictionary(
            uniqueKeysWithValues: ReceiveLane.allCases.map {
                ($0, AsyncStream<RelayReceivedMessage>.makeStream(bufferingPolicy: $0.buffering))
            })
        let workers = lanes.values.map { lane in
            Task {
                for await received in lane.stream {
                    guard !Task.isCancelled else { return }
                    await receive(received)
                }
            }
        }
        defer {
            lanes.values.forEach { $0.continuation.finish() }
            if Task.isCancelled { workers.forEach { $0.cancel() } }
        }
        var order = V2ObservationGate()
        var sourceEpoch: String?
        while !Task.isCancelled {
            let received = try await socket.receiveMessage()
            sourceEpoch = socket.secureContext.channel.authenticatedPeerHello?.sourceEpoch ?? sourceEpoch
            if received.established && !socket.secureContext.phoneHold { try await identify() }
            if received.record?.kind == .close {
                await receive(received)
                continue
            }
            if let snapshot = received.record?.message as? V2Snapshot,
                try !shouldBuffer(snapshot.observation, authenticatedEpoch: sourceEpoch, order: &order)
            {
                continue
            }
            lanes[ReceiveLane.lane(received)]?.continuation.yield(received)
        }
    }

    private func beginInitialStatus(using socket: RelayWebSocketClient) {
        let generation = connectionGeneration
        let target = deviceID ?? ""
        initialStatusTask?.cancel()
        initialStatusTask = Task { [weak self] in
            guard let self else { return }
            do {
                var attempt = 0
                var ready = false
                while true {
                    guard self.connectionGeneration == generation, self.client === socket else { return }
                    do {
                        if !ready {
                            try await self.recoverAutomaticReadiness()
                            guard self.connectionGeneration == generation, self.client === socket else { return }
                            ready = true
                            Task { await self.readCallState(using: socket, generation: generation) }
                        }
                        let _: MaintenanceReceipt = try await self.request(
                            Self.initialRelaySyncRequest(
                                target: target, revisions: self.snapshotRevisions,
                                automaticContentDownloads: self.automaticContentDownloadsAllowed()))
                        break
                    } catch {
                        let retryable: Bool
                        switch error {
                        case MobileDataError.timeout, CommandRunnerError.timeout, ProductError.remote("timeout"),
                            ProductError.remote("unavailable"),
                            ProductError.remote("busy"), ProductError.remote("expired"), V2Error.busy, V2Error.expired:
                            retryable = socket.secureContext.ready
                        case ConnectionEngineError.staleObservation, ConnectionEngineError.waiting: retryable = true
                        default: retryable = false
                        }
                        guard retryable else { throw error }
                        self.diagnostics.recordFailure(error, connectionStage: .initialStatus)
                        try await Task.sleep(for: .seconds(AutomaticReadCoordinator.busyDelay(attempt)))
                        attempt = min(attempt + 1, 4)
                    }
                }
            } catch {
                guard !(error is CancellationError), self.connectionGeneration == generation,
                    self.client === socket
                else { return }
                ProductDiagnostics.shared.recordFailure(error, connectionStage: .initialStatus)
                if !self.state.isConnected {
                    self.publishFailure(error)
                    self.state = Self.failedState(error)
                }
            }
        }
    }

    private func readCallState(using socket: RelayWebSocketClient, generation: UUID) async {
        guard connectionGeneration == generation, client === socket,
            preferences.policy.permits(.calls), productStatus?.policy["calls"] == true
        else { return }
        do {
            let callState: ProductCallState = try await request(
                ProductRequest(action: "callState", target: deviceID ?? ""))
            guard connectionGeneration == generation, client === socket else { return }
            snapshotCallState = callState
            onCallState?(callState)
        } catch {
            ProductDiagnostics.shared.recordFailure(error)
        }
    }

    private func applySecure(_ received: RelayReceivedMessage, socket: RelayWebSocketClient) async throws {
        let replyScope = MobileConnectionScope(generation: connectionGeneration, client: ObjectIdentifier(socket))
        if socket.secureContext.phoneHold {
            if received.established {
                deviceID = socket.secureContext.credentials.device.deviceID
                productStatus = nil
                onStatus?(nil)
                state = .waiting(lastSeen: nil)
            }
            if let record = received.record, record.kind == .peerSignal,
                (try? JSONDecoder().decode([String: String].self, from: record.plaintext)) == ["type": "phoneResumed"],
                let device = socket.secureContext.credentials.device.deviceID
            {
                sessionRegistry.phoneResumed(deviceID: device, from: socket.secureContext)
                await socket.disconnect()
            }
            return
        }
        if received.peerPresent == false {
            updatePhonePresence(
                now: V2MonotonicClock.now(), authenticatedAt: socket.secureContext.lastAuthenticatedAt,
                peerPresent: false,
                peerPresenceAvailable: socket.endpoint.relayVersion == 2)
            return
        }
        if received.established {
            diagnostics.recordRing(
                .relayConnected,
                socket.secureContext.channel.initiatedRelayBootstrap ? .mac : .phone)
            phoneUpdateRequired = false
            RelayRebootstrapKnowledge.record(
                supported: socket.secureContext.channel.negotiatedCapabilities.contains(
                    V2Capabilities.relayRebootstrap),
                pairingID: socket.secureContext.credentials.pairingID, defaults: rebootstrapDefaults)
            await pairings.refreshCommittedMetadata()
            guard self.client === socket, let main = pairings.main, profileID == main.id else {
                throw ProductError.changedDevice
            }
            deviceID = main.deviceID
            guard socket.secureContext.credentials.device.deviceID == main.deviceID else {
                throw ProductError.changedDevice
            }
            if screenOwner.authenticated(network: networkRoute, routeID: socket.controlRouteID) {
                mirror.refreshTransientPreparationAttempts()
            }
            admitAuthenticatedScreenRecovery(socket: socket)
            prewarmRequestedScreen(socket: socket, deviceID: main.deviceID)
            if macControlHandler != nil,
                socket.secureContext.channel.negotiatedCapabilities.contains(MacControlV2Adapter.capability),
                let sessionID = socket.secureContext.channel.authenticatedSessionID
            {
                macControlGeneration = connectionGeneration
                macControlSequences.beginSession(try MacControlV2Adapter.sessionUUID(sessionID))
            } else {
                macControlGeneration = nil
                macControlSequences.reset()
            }
            beginInitialStatus(using: socket)
        }
        guard let record = received.record else { return }
        if record.kind == .close {
            if let onPeerSessionRecovery { await onPeerSessionRecovery() } else { retry() }
            return
        }
        if let diagnostic = record.message as? V2Diagnostic {
            ProductDiagnostics.shared.record(diagnostic)
            return
        }
        if record.message is V2ProductReply { return }
        if record.kind == .rekey || socket.secureContext.channel.needsRekey {
            if drainingSocket !== socket {
                drainingSocket = socket
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    await socket.disconnect()
                }
            }
            if record.kind == .rekey { return }
        }
        if record.kind == .macControlRequest {
            let envelope = try MacControlV2Adapter.envelope(record.plaintext, kind: record.kind)
            let generation = connectionGeneration
            Task { [weak self] in
                do { try await self?.handleMacControl(envelope, generation: generation) } catch {
                    ProductDiagnostics.shared.recordFailure(error)
                }
            }
            return
        }
        let observation: V2Observation
        let payload: [String: V2JSONValue]
        let isEvent: Bool
        if let wire = record.message as? V2Snapshot {
            let snapshot = try socket.secureContext.expandedSnapshot(wire)
            observation = snapshot.observation
            payload = snapshot.payload
            isEvent = false
        } else if let event = record.message as? V2Event {
            observation = event.observation
            payload = event.payload
            isEvent = true
        } else {
            return
        }
        try CallWireObservation.validate(payload, observation: observation)
        guard let kind = Self.snapshotKind(observation.domain, isEvent: isEvent) else { return }
        try await apply(
            RelayEnvelope(sentAtEpochMilliseconds: observation.observedAtMs, kind: kind, payload: payload),
            observation: observation, context: socket.secureContext, receivedAt: received.receivedAt,
            receiveScope: replyScope)
    }

    private func prewarmRequestedScreen(socket: RelayWebSocketClient, deviceID: String?) {
        guard client === socket, socket.secureContext.ready,
            socket.secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2"),
            requiresRawScreenPeer(socket: socket),
            mirror.recoveryIntent.canResume(
                deviceID: deviceID, connected: true,
                permitted: preferences.policy.permits(.screen))
        else { return }
        let generation = connectionGeneration
        Task { [weak self] in
            guard let self, generation == connectionGeneration, client === socket,
                mirror.recoveryIntent.canResume(
                    deviceID: deviceID, connected: true,
                    permitted: preferences.policy.permits(.screen)),
                requiresRawScreenPeer(socket: socket)
            else { return }
            do {
                try await prepareScreenPeer(socket)
                guard generation == connectionGeneration, client === socket, !Task.isCancelled else { return }
                helperPreparationFailure = nil
                admitAuthenticatedScreenRecovery(socket: socket, prepared: true)
            } catch {
                guard generation == connectionGeneration, client === socket, !Task.isCancelled,
                    !(error is CancellationError)
                else { return }
                if ApprovedUSBScreenBootstrap.isRequired(error), let deviceID {
                    do {
                        if try await restoreScreenHelper(deviceID: deviceID) {
                            admitAuthenticatedScreenRecovery(socket: socket)
                            return
                        }
                    } catch is CancellationError { return } catch is ScreenStreamWaiting { return } catch {
                        guard generation == connectionGeneration, client === socket, !Task.isCancelled else { return }
                    }
                }
                diagnostics.recordScreenPreparationFailure(error, stage: .stream)
                helperPreparationFailure = .classify(error)
                screenOwner.setProblem(error.localizedDescription)
                publishFailure(error)
            }
        }
    }

    private func requiresRawScreenPeer(socket: RelayWebSocketClient) -> Bool {
        let selection = effectiveScreenTransport.transport
        return selection != .relay
            && !(ScreenStreamRecovery.usesRealtime(selection)
                && socket.secureContext.channel.negotiatedCapabilities.contains(RealtimeScreenSignal.capability))
    }

    private func admitAuthenticatedScreenRecovery(socket: RelayWebSocketClient, prepared: Bool = false) {
        guard client === socket, socket.secureContext.ready, let deviceID,
            deviceID == pairings.main?.deviceID, preferences.policy.connectionPermitted,
            preferences.policy.permits(.screen)
        else { return }
        onAuthenticatedScreenRoute?(deviceID)
    }

    private func handleMacControl(_ envelope: RelayEnvelope, generation: UUID) async throws {
        guard macControlGeneration == generation,
            generation == connectionGeneration,
            (state.isConnected || client?.secureContext.ready == true), preferences.policy.connectionPermitted,
            let handler = macControlHandler,
            let client,
            let deviceID,
            deviceID == pairings.main?.deviceID
        else { throw RelayWebSocketError.invalidEnvelope }

        let reply: MacControlReply
        var turnedOff = false
        do {
            let value = try envelope.decodedPayload(as: RelayMacControlRequestPayload.self)
            if value.format == MacControlContract.format {
                let now = Int64(Date().timeIntervalSince1970 * 1_000)
                let normalized = try value.normalized(
                    nowEpochMilliseconds: now,
                    sentAtEpochMilliseconds: envelope.sentAtEpochMilliseconds, requestID: envelope.id)
                let capabilities = Set(client.secureContext.channel.negotiatedCapabilities)
                try MacControlV2Adapter.validateCapabilities(normalized, capabilities: capabilities)
                if normalized.action == .lock,
                    let earlier = await handler.lockReply(
                        requestID: envelope.id,
                        pairedPrincipal: client.secureContext.credentials.pairingID)
                {
                    reply = earlier
                } else if macControlSequences.accept(normalized) {
                    let context = client.secureContext
                    let lifetime = client.controlRouteLifetime
                    let registry = sessionRegistry
                    if normalized.findSound?.operation == .watch {
                        context.watchMacFind(
                            handler: handler, requestID: envelope.id,
                            authorized: { [weak context] in
                                guard let context else { return false }
                                return registry.isCurrent(context)
                            })
                        return
                    }
                    reply = await handler.handle(
                        normalized, nowEpochMilliseconds: now, pairedPrincipal: context.credentials.pairingID,
                        deviceID: context.credentials.device.deviceID, capabilities: capabilities,
                        route: context.owner.uuidString, sessionLive: { context.permitsApplicationTraffic },
                        authorized: {
                            lifetime.isOpen && context.permitsApplicationTraffic && registry.isCurrent(context)
                        })
                    turnedOff = normalized.action == .phoneOff && reply.ok
                } else {
                    reply = .failure(.stale)
                }
            } else {
                reply = .failure(.unsupported)
            }
        } catch let error as MacControlErrorCode {
            reply = .failure(error)
        } catch {
            reply = .failure(.invalidRequest)
        }
        defer { if turnedOff { client.secureContext.close() } }
        try await sendMacControlReply(reply, to: envelope.id, over: client, generation: generation)
    }

    private func sendMacControlReply(
        _ reply: MacControlReply,
        to requestID: String,
        over client: RelayWebSocketClient,
        generation: UUID
    ) async throws {
        guard macControlGeneration == generation,
            connectionGeneration == generation,
            self.client === client,
            deviceID == pairings.main?.deviceID
        else { throw ProductError.changedDevice }
        _ = try await client.send(
            kind: .macControlReply,
            payload: RelayMacControlReplyPayload(
                reply: MacControlV2Adapter.project(
                    reply, capabilities: Set(client.secureContext.channel.negotiatedCapabilities))),
            replyTo: requestID)
    }

    private func apply(_ status: ProductStatus, source: RelayWebSocketClient?) {
        AutomaticReadExecution.publish { applyStatusOutsideRequest(status, source: source) }
    }
    private func applyStatusOutsideRequest(_ status: ProductStatus, source: RelayWebSocketClient?) {
        guard profileID == pairings.main?.id, pairings.value.accepts(deviceID: status.deviceID) else { return }
        if let source, source === client, source.secureContext.ready, status.deviceID == pairings.main?.deviceID,
            let installation = status.helperInstallationID
        {
            helperStatusReceived?(installation, status.deviceID)
        }
        incomingClipboard.observePermission(status)
        if let source, source === client, source.secureContext.ready {
            source.secureContext.gateway.guardReleaseReason = status.screenGuard?.lastReleaseReason
        }
        if let source, source === client, let session = source.secureContext.channel.authenticatedSessionID,
            screenOwner.observeAuthorization(
                sessionID: session,
                screenAllowed: status.policy["screen"] == true && status.phoneAdbPaired != false
                    && preferences.policy.permits(.screen),
                capabilities: Set(source.secureContext.channel.negotiatedCapabilities))
        {
            mirror.resetPreparationAttempts()
        }
        let statusChanged = productStatus != status
        productStatus = status
        deviceID = status.deviceID
        if case .failed = state { message = State.connected(status.name).label }
        authenticationBackoff.clear()
        if state != .connected(status.name) { state = .connected(status.name) }
        connection.observePhoneAuthorization(status.phoneAdbPaired, deviceID: status.deviceID)
        connection.observeLocalEndpoint(status.localADBEndpoint, deviceID: status.deviceID)
        if statusChanged { onStatus?(status) }
    }

    func updatePhonePresence(
        now: TimeInterval, authenticatedAt: TimeInterval? = nil,
        negotiatedHeartbeat: TimeInterval? = nil, peerPresent: Bool? = nil,
        peerPresenceAvailable: Bool
    ) {
        let newEvidence = authenticatedAt.map { $0 > (lastPeerAt ?? -.infinity) } ?? false
        if let authenticatedAt, newEvidence {
            lastPeerAt = authenticatedAt
            lastAuthenticatedPhoneAt = Date().addingTimeInterval(-max(0, now - authenticatedAt))
        }
        let policy = RelayPowerPolicy(
            isInteractive: productStatus?.isInteractive,
            isMetered: productStatus?.isMetered, isCharging: productStatus?.isCharging)
        let age = lastPeerAt.map { max(0, now - $0) }
        if peerPresent == false
            || (productStatus != nil
                && (age ?? 0)
                    >= policy.waitingTimeout(
                        negotiatedHeartbeat: negotiatedHeartbeat,
                        peerPresenceAvailable: peerPresenceAvailable))
        {
            presenceEvidence = peerPresent == false ? .relayPeerAbsent : .waitingForProbe
            let waiting = State.waiting(lastSeen: lastAuthenticatedPhoneAt)
            if state != waiting { state = waiting }
            if message != state.label { message = state.label }
        } else if newEvidence {
            presenceEvidence = .authenticated
            if isWaiting, let productStatus { state = .connected(productStatus.name) }
        }
    }

    private func makeConfiguration(preserving existing: RelayConnectionConfiguration? = nil) throws
        -> RelayConnectionConfiguration
    {
        let value = preferences.policy.relayServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let localOnly = value.isEmpty
        guard let url = localOnly ? RelayConnectionConfiguration.localOnlyServerURL : URL(string: value) else {
            throw MobileDataError.invalidServer
        }
        let addresses = internetRelayAddresses()
        return try RelayConnectionConfiguration(
            serverURL: url,
            channelID: try existing?.channelID ?? "pair_\(randomURLSafe(byteCount: 18))",
            authorizationToken: try existing?.authorizationToken ?? randomURLSafe(byteCount: 32),
            encryptionKey: try existing?.encryptionKey ?? randomURLSafe(byteCount: RelayFrameCipher.keyByteCount),
            screenADBPort: existing?.screenADBPort ?? UInt16(preferences.policy.screenADBPort), localOnly: localOnly,
            fallbackServerURL: localOnly ? nil : addresses.first { $0.host() != url.host() }
        )
    }

    private func randomURLSafe(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) == errSecSuccess else {
            throw MobileDataError.randomFailed
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func begin(_ status: String, _ body: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        let token = UUID()
        operationGeneration = token
        isBusy = true
        message = status
        operation = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.operationGeneration == token {
                    self.isBusy = false
                    self.operation = nil
                }
            }
            do { try await body() } catch is CancellationError {
                if self.operationGeneration == token { self.message = L10n.render("취소했어요.") }
            } catch { if self.operationGeneration == token { self.publishFailure(error) } }
        }
    }

    private func sendFile(_ url: URL) async throws {
        let peer = try transferPeerSnapshot()
        if let client { try await client.preparePeerTransport() }
        try ensureCurrent(peer, feature: .files)
        lastFileTransferMetrics = nil
        progressGate = FileProgressPublicationGate()
        let metrics = try await fileTransfer.sendFile(
            url,
            peer: peer,
            endpoint: directFileTransferEndpoint(peer: peer),
            onProgress: { [weak self] update in
                await self?.updateTransferProgress(update, peer: peer)
            }
        )
        try ensureCurrent(peer, feature: .files)
        lastFileTransferMetrics = metrics
        message = L10n.render("폰의 내려받기에 저장했어요.")
    }

    private func receive(_ file: ProductFile, into directory: URL) async throws {
        let peer = try transferPeerSnapshot()
        if let client { try await client.preparePeerTransport() }
        try ensureCurrent(peer, feature: .files)
        lastFileTransferMetrics = nil
        progressGate = FileProgressPublicationGate()
        let result = try await fileTransfer.receiveFile(
            file,
            into: directory,
            peer: peer,
            endpoint: directFileTransferEndpoint(peer: peer),
            onProgress: { [weak self] update in
                await self?.updateTransferProgress(update, peer: peer)
            }
        )
        try ensureCurrent(peer, feature: .files)
        if file.mime.isPhotoOrVideoMIMEType {
            await SavedPhotoLibrary.shared.recordAndWait(result.savedURL, mime: file.mime, deviceID: peer.deviceID)
        }
        try ensureCurrent(peer, feature: .files)
        lastSavedURL = result.savedURL
        lastFileTransferMetrics = result.metrics
        message = L10n.render("Mac에 저장했어요.")
    }
}

enum MobileDataError: LocalizedError {
    case invalidServer
    case randomFailed
    case notConnected
    case timeout
    case noClipboard
    case clipboardChanged
    case clipboardDirectionDisabled
    case screenADBUnavailable

    var messageID: ProductConnectionMessage? {
        switch self {
        case .notConnected: .directNotConnected
        case .noClipboard: .noSharedClipboard
        default: nil
        }
    }
    var errorDescription: String? {
        switch self {
        case .invalidServer: L10n.render("wss://로 시작하는 \(RelayIdentity.current.name) 서버 주소를 입력해 주세요.")
        case .randomFailed: L10n.render("보안 키를 만들지 못했어요.")
        case .notConnected: L10n.render(ProductConnectionMessage.directNotConnected.content())
        case .timeout: L10n.render("폰 응답 시간이 초과됐어요. 연결을 확인해 주세요.")
        case .noClipboard: L10n.render(ProductConnectionMessage.noSharedClipboard.content())
        case .clipboardChanged: L10n.render("작업 중 Mac 클립보드가 바뀌어 덮어쓰지 않았어요.")
        case .clipboardDirectionDisabled: L10n.render("클립보드 공유 방향이 꺼져 있어요.")
        case .screenADBUnavailable:
            L10n.render("폰의 로컬 ADB 화면 포트에 연결하지 못했어요. 먼저 USB에서 무선 디버깅 포트를 준비해 주세요.")
        }
    }
}
