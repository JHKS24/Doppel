import AndroidRelayCore
import AppKit
import Combine
import CryptoKit
import Foundation
import Network

enum ProductScreenRoute: Equatable {
    case local(serial: String)
    case internet
    case nativeLAN(routeID: UUID)
}

private final class HelperConnectionLoss: @unchecked Sendable {
    private let lock = NSLock()
    private var lost = false
    func observe(_ carrier: PathManager.Carrier?) { if carrier == nil { lock.withLock { lost = true } } }
    var observed: Bool { lock.withLock { lost } }
}

@MainActor private final class HelperConnectionVerification {
    let paths: PathManager
    let loss = HelperConnectionLoss()
    let observer: UUID
    var resources: Task<Void, Never>?
    var resourcesFinished = false
    var request: Task<Void, Never>?
    var confirmed: (expected: SettingBundle, revision: Int64, carrier: UUID, generation: UUID)?
    init(paths: PathManager) {
        self.paths = paths
        let loss = loss
        observer = paths.observe { loss.observe($0) }
    }
    func finish() {
        paths.removeObserver(observer)
        resources?.cancel()
        request?.cancel()
    }
}

@MainActor final class ProductService: ProductObservable {
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    let uiPublication = ProductUIPublication()
    @ProductPublished private(set) var status: ProductStatus?
    @ProductPublished private(set) var clipboardDetection: ClipboardDetection?
    @ProductPublished private(set) var readPermissions = ProductReadPermissions()
    var onQuietStatus: ((ProductStatus, ProductStatus) -> Void)?
    private var resumePermissionByDevice: [String: Bool] = [:]
    @ProductPublished private(set) var nativePhoneResumeAllowed: Bool?
    var authenticatedAllowMacResume: Bool? {
        if let device = mainDeviceID,
            let allowed = physicalRouteRegistry.authenticatedPhoneResumeAllowed(deviceID: device)
        {
            return allowed
        }
        return nativePhoneResumeAllowed ?? mainDeviceID.flatMap { resumePermissionByDevice[$0] }
    }
    @ProductPublished private(set) var connectivity: ConnectionHealth.State = .lost {
        didSet {
            if oldValue != connectivity, connectivity == .degraded {
                RelayRuntimeMetrics.shared.record("connection.degradedEntered")
            } else if oldValue == .degraded, connectivity == .connected {
                RelayRuntimeMetrics.shared.record("connection.degradedRecovered")
            }
        }
    }
    @ProductPublished private(set) var identityEpoch = 0
    var consecutiveHealthFailures: Int { 0 }
    @ProductPublished private(set) var phase = ConnectionPhase.searching {
        didSet {
            if oldValue != phase {
                diagnostics.recordConnectionPhase(phase)
            }
        }
    }
    @ProductPublished private(set) var activeTransport: ProductConnectionMode = .local
    @ProductPublished private(set) var screenRoute: ProductScreenRoute?
    @ProductPublished var viewOnlyProjection = false
    @ProductPublished private(set) var phoneFilePickerAvailability: PhoneFilePickerAvailability = .unavailable(
        .notConnected)
    @ProductPublished private(set) var adbFeatureStates: [ADBDependentFeature: ADBFeatureAvailability] = [:]
    @ProductPublished private(set) var debuggingState: PhoneConnectionDebugging.State?
    @ProductPublished private(set) var debuggingBusy = false
    @ProductPublished private(set) var debuggingFailure: String?
    @ProductPublished private(set) var mirrorADBEnableFailure: PhoneADBUserEnable.Reason?
    var mirrorADBAvailability: ADBFeatureAvailability {
        adbFeatureStates[.legacyMirroring] ?? adbAvailability(for: .legacyMirroring)
    }
    @ProductPublished var problem: String?
    private(set) var problemAction: String?
    @ProductPublished private(set) var connectionIssue: ConnectionEngineError?
    let preferences: ProductPreferences
    let sessionRole: PhoneSessionRole
    let connection: ConnectionController
    private var generation = UUID() {
        didSet {
            phonePermissionRequests.cancel()
            mirrorADBEnableFailure = nil
        }
    }
    private var helperConnectionVerifications: [String: HelperConnectionVerification] = [:]
    let phonePermissionRequests = PhonePermissionRequestController()
    private var polling: Task<Void, Never>?
    private let monitorSleep: @Sendable (Duration) async throws -> Void
    private let monitoringEnabled: Bool
    private var cancelPhoneHoldObservation: (@Sendable () -> Void)?
    private var observedUSBSerials = Set<String>()
    private var observedRoutes = [AndroidDevice]()
    private var routesRefreshPending = false
    private var readyOwner: UUID?
    private var readyCarrier: UUID?
    private var wirelessNetwork: String?
    private var checkingPhoneHold = false
    private var phoneHoldCheckWaiters: [CheckedContinuation<Void, Never>] = []
    var phoneHeld: Bool { mainDeviceID.map { physicalRouteRegistry.isPhoneHeld(deviceID: $0) } ?? false }
    var missingPhoneTitle: String {
        mainDeviceID == nil ? L10n.render("폰을 연결해 주세요") : L10n.render("폰과 연결되어 있지 않아요")
    }
    var phoneOff: Bool { mainDeviceID.map { physicalRouteRegistry.isPhoneOff(deviceID: $0) } ?? false }
    private var bridgeChanges: Task<Void, Never>?
    private var bridgeCallObserver: Task<UUID, Never>?
    private let localBridge: LocalBridgePool
    private let physicalRouteRegistry: RelaySessionRegistry
    private let physicalRouteOwner: @Sendable (URL, String) async throws -> UUID
    let nativeLAN: NativeLANController
    private let nativeEnabled: Bool
    var nativeEndpoint: NativeLANController.Endpoint? { nativeLAN.endpoint }
    @ProductPublished private(set) var gap: PhoneGap?
    private var lastPhoneResponseAt: Date?
    private var patience: Task<Void, Never>?
    private enum Attempt { case automatic, manual, timedOut }
    private var attempt: Attempt = .automatic
    private let patienceSleep: @Sendable (Duration) async throws -> Void
    var networkHasSignal: Bool?
    private var hotspotRoute = PhoneHotspotRoutePolicy()
    @ProductPublished private(set) var onPhoneHotspot = false
    private let hotspotLink: ([String]) -> PhoneHotspotRoutePolicy.LinkSnapshot?
    private var wakeObserver: NotificationLifecycleObservers?
    private let wallpaper = MacWallpaperSender()
    private var monitor: NWPathMonitor?
    private var stopped = false {
        didSet { mobileData?.setClipboardReceptionSuspended(stopped) }
    }
    var sessionReady: (@MainActor () -> Void)?
    var onCarrierChange: (@MainActor () -> Void)?
    var closeHeldScreenInput: (@MainActor () -> Task<Void, Never>?)?
    var onPhoneHoldChanged: (@MainActor (Bool) -> Void)?

    private var pausedUntil = Date.distantPast
    private var pauseExpiry: Task<Void, Never>?
    private var localStatus: ProductStatus?
    private var localStatusSerial: String?
    private var deviceSubscription: AnyCancellable?
    private var pickerRouteSubscription: AnyCancellable?
    private var pickerPolicySubscription: AnyCancellable?
    private(set) var paths: PathManager?
    private var pathObservation: UUID?
    private var unsupportedLocalSerials = Set<String>()
    private var carrierOpenings: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    var session: RelaySessionContext? { mainDeviceID.flatMap { physicalRouteRegistry.currentSession(deviceID: $0) } }
    private let diagnostics: ProductDiagnostics
    private let runner: any CommandRunning
    private let readDisplayState: (URL, String) async throws -> MirrorDisplayState?
    private let probeRunner: any CommandRunning
    private let now: () -> Date
    private let fileStream: any ADBFileStreaming
    private let pauseSleep: @Sendable (Duration) async throws -> Void
    private let permissionUtilityTransport: (any PhoneUtilityRequestTransport)?
    var onIdentityChange: (() -> Void)?
    let identityChanges = PassthroughSubject<Void, Never>()
    var onCallObservation: ((ProductCallState, Date) -> Void)?
    var onPlaybackRouteChange: (() -> Void)?
    weak var mobileData: MobileDataController? {
        didSet {
            mobileData?.automaticReadOwner = self
            mobileData?.setClipboardReceptionSuspended(stopped)
            mobileData?.onPeerSessionRecovery = { [weak self] in
                await self?.refreshSession(initiatedByUser: false)
            }
            applyCarrierPolicy(preferences.policy)
        }
    }
    private let automaticReadSleep: @MainActor (TimeInterval) async throws -> Void
    lazy var automaticReads = AutomaticReadCoordinator(
        isReady: { [weak self] in
            guard let self else { return false }
            return activeTransport == .mobileData
                ? mobileData?.automaticReadsAreReady == true : isConnected && connectivity == .connected
        },
        recover: { [weak self] in
            guard let self, !stopped, preferences.policy.connectionPermitted else { throw ProductError.notConnected }
            if activeTransport == .mobileData {
                guard let mobileData else { throw ProductError.notConnected }
                try await mobileData.recoverAutomaticReadiness()
            } else {
                await refresh(force: true)
                guard isConnected, connectivity == .connected else { throw ConnectionEngineError.waiting }
            }
        }, sleep: automaticReadSleep)
    func transportDiagnostics() async -> [String: String] {
        var value = paths?.diagnostics ?? ["route": "disconnected"]
        value["phoneNetwork"] = status?.network ?? "unknown"
        value["internetScreenTunnelActive"] = mobileData?.isScreenTunnelActive == true ? "true" : "false"
        return value
    }
    private(set) var mainDeviceID: String?
    func setMainDevice(_ id: String?) {
        guard mainDeviceID != id else { return }
        if disconnectReleaseToken == connectionIntentToken { finishDisconnect() }
        connectionIntentToken = UUID()
        connectionIntentTask?.cancel()
        connectionIntentTask = nil
        pendingConnectionDebugEnable = false
        phoneResumeRequestedAt = nil
        debuggingState = nil
        debuggingFailure = nil
        if let paths, let pathObservation { paths.removeObserver(pathObservation) }
        carrierOpenings.values.forEach { $0.task.cancel() }
        carrierOpenings.removeAll()
        unsupportedLocalSerials.removeAll()
        mainDeviceID = id
        readyOwner = nil
        readyCarrier = nil
        observedRoutes.removeAll()
        observedUSBSerials.removeAll()
        hotspotRoute = PhoneHotspotRoutePolicy()
        onPhoneHotspot = false
        if preferences.policy.connectionPermitted { stopped = false }
        connection.setPhoneHeld(phoneHeld)
        paths = id.map { physicalRouteRegistry.pathManager(deviceID: $0) }
        applyCarrierPolicy(preferences.policy)
        pathObservation = paths?.observe { [weak self] carrier in
            Task { @MainActor in
                guard let self else { return }
                self.publishCurrentPath()
                if carrier == nil { self.readyCarrier = nil }
                self.connection.authenticatedPathChanged(carrier?.kind)
                ProductDiagnostics.shared.recordRing(
                    code: 9_340_000 + Int64(carrier.map { $0.kind.rawValue + 1 } ?? 0), .mac)
                if carrier != nil { self.onCarrierChange?() }
                await self.refresh(force: true)
            }
        }
        problemAction = nil
        publishProblem(nil)
        nativeLAN.configure(
            deviceID: id,
            enabled: nativeEnabled && sessionRole == .owner && !stopped && preferences.policy.connectionPermitted
                && (preferences.policy.automaticTransport || preferences.policy.connectionMode == .local))
        connectionIssue = nil
        wakeAttempt = UUID()
        wakeOutcome = nil
        lastPhoneResponseAt = nil
        presentationRefreshPending = true
        lastPhonePresentation = nil
        identityEpoch += 1
        RelayRuntimeMetrics.shared.record("connection.identityChanged")
        onIdentityChange?()
        invalidate()
        identityChanges.send()
        publishPhase(
            !preferences.policy.connectionEnabled
                ? .disconnected : !preferences.policy.connectionPermitted || Date() < pausedUntil ? .paused : .searching
        )
        if phoneHeld { phoneHoldChanged() } else { startPolling() }
    }
    private let fileTransferJournal: FileTransferJournal
    init(
        connection: ConnectionController, preferences: ProductPreferences,
        runner: any CommandRunning = LiveCommandRunner(), startMonitoring: Bool = true,
        sessionRole: PhoneSessionRole = .owner,
        fileStream: any ADBFileStreaming = ADBFileStream(),
        fileTransferJournal: FileTransferJournal = .application,
        probeRunner: (any CommandRunning)? = nil,
        macControlHandler: (any MacControlRequestHandling)? = nil,
        monitorSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        pauseSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        patienceSleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0, clock: .suspending)
        },
        permissionUtilityTransport: (any PhoneUtilityRequestTransport)? = nil,
        localBridge: LocalBridgePool = .shared,
        nativeLAN: NativeLANController? = nil,
        physicalRouteRegistry: RelaySessionRegistry = .shared,
        physicalRouteOwner: (@Sendable (URL, String) async throws -> UUID)? = nil,
        diagnostics: ProductDiagnostics = .shared,
        automaticReadSleep: @escaping @MainActor (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        },
        readDisplayState: @escaping (URL, String) async throws -> MirrorDisplayState? = MirrorScreenPower.read,
        hotspotLink: @escaping ([String]) -> PhoneHotspotRoutePolicy.LinkSnapshot? = PhoneHotspotRoutePolicy.inspect,
        now: @escaping () -> Date = Date.init
    ) {
        self.connection = connection
        self.monitorSleep = monitorSleep
        self.monitoringEnabled = startMonitoring && sessionRole == .owner
        self.localBridge = localBridge
        self.physicalRouteRegistry = physicalRouteRegistry
        self.physicalRouteOwner =
            physicalRouteOwner ?? { try await localBridge.physicalRouteOwner(adbURL: $0, serial: $1) }
        self.nativeLAN = nativeLAN ?? NativeLANController(control: startMonitoring ? macControlHandler : nil)
        self.nativeEnabled = startMonitoring || nativeLAN != nil
        self.diagnostics = diagnostics
        self.automaticReadSleep = automaticReadSleep
        self.preferences = preferences
        self.sessionRole = sessionRole
        self.runner = runner
        self.readDisplayState = readDisplayState
        self.probeRunner = probeRunner ?? runner
        self.now = now
        self.hotspotLink = hotspotLink
        self.fileStream = fileStream
        self.fileTransferJournal = fileTransferJournal
        self.pauseSleep = pauseSleep
        self.patienceSleep = patienceSleep
        self.permissionUtilityTransport = permissionUtilityTransport
        pausedUntil = Date(timeIntervalSince1970: preferences.policy.pauseUntilEpochSeconds)
        schedulePauseExpiry()
        publishTransport(preferences.policy.connectionMode)
        connection.onVerifiedUSBRouteLost = { [weak self] deviceID in
            guard let self, self.sessionRole == .owner, self.mainDeviceID == deviceID else { return }
            self.nativeLAN.verifiedUSBRouteLost()
        }
        connection.onLocalRoutesChanged = { [weak self] in self?.scheduleRouteRefresh() }
        connection.hasUsableUSBRoute = { [weak self] in self?.paths?.current?.kind == .usb }
        deviceSubscription = connection.$devices.sink { [weak self] _ in self?.scheduleRouteRefresh() }
        pickerPolicySubscription = preferences.$policy.sink { [weak self] policy in
            guard let self else { return }
            let permitted = policy.connectionPermitted
            let permissionChanged = self.preferences.policy.connectionPermitted != permitted
            if !permitted {
                self.endPatience()
                self.gap = nil
                self.publishPhase(policy.connectionEnabled ? .paused : .disconnected)
            } else if permissionChanged {
                self.stopped = false
                self.pausedUntil = .distantPast
                self.pauseExpiry?.cancel()
                self.pauseExpiry = nil
                self.publishPhase(self.phoneHeld ? .paused : .searching)
            }
            if permissionChanged || self.preferences.policy.transportSelection != policy.transportSelection {
                Task { @MainActor [weak self] in self?.startPolling() }
            }
            self.applyCarrierPolicy(policy)
            self.updatePhoneFilePickerAvailability(policy: policy)
            self.nativeLAN.configure(
                deviceID: self.mainDeviceID,
                enabled: self.nativeEnabled && self.sessionRole == .owner && !self.stopped && permitted
                    && (policy.automaticTransport || policy.connectionMode == .local))
        }
        pickerRouteSubscription = connection.objectWillChange.sink { [weak self] in
            Task { @MainActor [weak self] in
                self?.updatePhoneFilePickerAvailability()
                self?.updateADBFeatureStates()
            }
        }
        bridgeCallObserver = Task { [weak self] in
            await localBridge.setAuthenticatedPeerCloseObserver { [weak self] notice in
                await self?.receiveAuthenticatedLocalClose(notice)
            }
            await localBridge.setStatusObserver { [weak self] context, serial, status in
                await self?.applyLocalStatus(status, context: context, serial: serial)
            }
            return await localBridge.observeCalls { [weak self] observation in
                await self?.applyLocalCallObservation(observation)
            }
        }
        self.nativeLAN.onAuthenticatedPeerClose = { [weak self] notice in
            await self?.receiveAuthenticatedLocalClose(notice)
        }
        self.nativeLAN.onChange = { [weak self] endpoint in
            guard let self else { return }
            self.nativeChanged(endpoint)
        }
        self.nativeLAN.onCall = { [weak self] state, date in
            guard let self, self.allows(.calls) else { return }
            self.onCallObservation?(state, date)
        }
        cancelPhoneHoldObservation = physicalRouteRegistry.observePhoneHold { [weak self] device, _ in
            Task { @MainActor in
                guard let self, self.mainDeviceID == device else { return }
                self.phoneHoldChanged()
            }
        }
        guard startMonitoring, sessionRole == .owner else { return }
        wallpaper.observeDesktop { [weak self] in self?.isConnected == true }
        Task { await localBridge.setMacControlHandler(macControlHandler) }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.networkHasSignal = path.status == .satisfied
                if self?.isExpensiveNetwork != path.isExpensive { self?.isExpensiveNetwork = path.isExpensive }
                let route = RelayNetworkIdentity.route(for: path).key
                let network = path.status == .satisfied ? route : ""
                if self?.wirelessNetwork != network {
                    self?.wirelessNetwork = network
                    if self?.patience != nil { self?.restartPatience() }
                    self?.connection.wirelessNetworkChanged()
                }
                self?.connection.dropSilentWirelessRoutes()
                self?.nativeLAN.networkChanged(
                    available: path.status == .satisfied
                        && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)), route: route)
                self?.refreshHotspotRoute()
                self?.paths?.probeNow()
                self?.onPlaybackRouteChange?()
                await self?.refresh()
            }
        }
        monitor.start(queue: DispatchQueue(label: "local.androidrelay.network"))
        let wakeToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.patience != nil { self?.restartPatience() }
                self?.connection.wirelessNetworkChanged()
                await self?.connection.refresh(reported: false)
                self?.connection.dropSilentWirelessRoutes()
                self?.nativeLAN.networkChanged()
                self?.paths?.probeNow()
                await self?.refresh(force: true)
            }
        }
        let activeToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.nativeLAN.permissionMayHaveChanged() }
        }
        wakeObserver = NotificationLifecycleObservers([
            { NSWorkspace.shared.notificationCenter.removeObserver(wakeToken) },
            { NotificationCenter.default.removeObserver(activeToken) },
        ])
        bridgeChanges = Task { [weak self, localBridge = self.localBridge] in
            for await serial in await localBridge.changes() {
                guard let self else { return }
                if self.connection.devices.contains(where: {
                    $0.serial == serial && self.connection.isMainLocalDevice($0)
                }) {
                    await self.refresh(watch: true)
                }
            }
        }
        startPolling()
    }
    private func scheduleRouteRefresh() {
        guard !routesRefreshPending else { return }
        routesRefreshPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            routesRefreshPending = false
            let (routes, ready) = currentRoutes()
            guard observedRoutes != routes || observedUSBSerials != ready else { return }
            observedRoutes = routes
            let attached = ready.subtracting(observedUSBSerials)
            observedUSBSerials = ready
            if !attached.isEmpty { await recheckPhoneHold(serials: attached.sorted()) }
            await refresh(force: true)
        }
    }

    private func currentRoutes() -> ([AndroidDevice], Set<String>) {
        let routes = connection.devices.filter { $0.transport == .usb || connection.isMainLocalDevice($0) }
        return (routes, Set(routes.filter { $0.transport == .usb && connection.isMainLocalDevice($0) }.map(\.serial)))
    }

    private func notifySessionReady() {
        guard let session, session.ready, let carrier = paths?.current,
            readyOwner != session.owner || readyCarrier != carrier.id
        else { return }
        readyOwner = session.owner
        readyCarrier = carrier.id
        sessionReady?()
    }

    private func startPolling() {
        guard monitoringEnabled, mainDeviceID != nil, !phoneHeld, !stopped, preferences.policy.connectionPermitted,
            preferences.policy.automaticTransport || preferences.policy.connectionMode == .local
                || mobileData?.pairedLocalOnly == true
        else {
            polling?.cancel()
            polling = nil
            return
        }
        guard polling == nil else { return }
        let sleep = monitorSleep
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil, self?.phoneHeld == false else { return }
                await self?.refresh(watch: true)
                do { try await sleep(.seconds(self?.isConnected == true ? 30 : 2)) } catch { return }
            }
        }
    }
    private var heldUSBRecheck: Task<Void, Never>?
    private func startHeldUSBRecheck() {
        guard monitoringEnabled, heldUSBRecheck == nil, phoneHeld, !phoneOff, sessionRole == .owner else { return }
        let sleep = monitorSleep
        heldUSBRecheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(.seconds(30)) } catch { return }
                guard let self else { return }
                guard phoneHeld, !phoneOff, !stopped, preferences.policy.connectionPermitted else {
                    heldUSBRecheck = nil
                    return
                }
                let serials = connection.devices.filter {
                    $0.isReady && $0.transport == .usb && connection.isMainLocalDevice($0)
                }.map(\.serial)
                await recheckPhoneHold(serials: serials)
            }
        }
    }
    private func phoneHoldChanged() {
        connection.setPhoneHeld(phoneHeld)
        onPhoneHoldChanged?(phoneHeld)
        if phoneHeld {
            applyCarrierPolicy(preferences.policy)
            if let device = mainDeviceID,
                let allowed = physicalRouteRegistry.authenticatedPhoneResumeAllowed(deviceID: device)
            {
                resumePermissionByDevice[device] = allowed
            }
            polling?.cancel()
            polling = nil
            carrierOpenings.values.forEach { $0.task.cancel() }
            carrierOpenings.removeAll()
            if !stopped { mobileData?.start() }
            invalidate()
            publishPhase(.paused)
            startHeldUSBRecheck()
            resumePhoneForPendingUserRequest()
        } else {
            heldUSBRecheck?.cancel()
            heldUSBRecheck = nil
            startPolling()
            Task { @MainActor [weak self] in await self?.refresh(force: true) }
        }
    }
    deinit {
        connectionIntentTask?.cancel()
        heldUSBRecheck?.cancel()
        cancelPhoneHoldObservation?()
        pauseExpiry?.cancel()
        patience?.cancel()
        polling?.cancel()
        bridgeChanges?.cancel()
        if let registration = bridgeCallObserver {
            let pool = localBridge
            Task { await pool.removeCallObserver(registration.value) }
        }
        carrierOpenings.values.forEach { $0.task.cancel() }
        monitor?.cancel()
        let native = nativeLAN
        Task { @MainActor in native.stop() }
    }
    @discardableResult
    private func applyLocalStatus(_ status: ProductStatus, context: RelaySessionContext, serial: String?) -> Bool {
        guard !stopped, session === context, preferences.policy.connectionPermitted, !phoneHeld,
            status.deviceID == mainDeviceID
        else { return false }
        if context.ready {
            context.gateway.guardReleaseReason = status.screenGuard?.lastReleaseReason
            observeHelperStatus(status)
        }
        localStatus = status
        localStatusSerial = serial
        publishStatus(status)
        return true
    }
    private func applyLocalCallObservation(_ observation: LocalCallObservation) {
        guard isConnected, allows(.calls), observation.deviceID == mainDeviceID,
            connection.devices.contains(where: { $0.serial == observation.serial && connection.isMainLocalDevice($0) })
        else { return }
        do {
            if let state = try observation.accept() { onCallObservation?(state, observation.observedAt) }
        } catch {
            RelayRuntimeMetrics.shared.record("bridge.invalidCallObservation")
        }
    }
    @ProductPublished private(set) var isExpensiveNetwork = false
    var backgroundRefreshInterval: TimeInterval {
        let power = RelayPowerPolicy(
            isInteractive: status?.isInteractive, isMetered: status?.isMetered,
            isCharging: status?.isCharging)
        return power.localHeartbeat
    }
    var isConnected: Bool {
        preferences.policy.connectionPermitted && phase == .connected && status != nil
            && status?.deviceID == mainDeviceID
    }
    var phoneMediaOwnerKey: String? { allows(.files) ? session?.channel.authenticatedSessionID : nil }
    var deviceName: String { status?.name ?? connection.selectedDevice?.displayName ?? L10n.render("폰") }
    var notificationUpdatesPaused: Bool { activeTransport == .mobileData && status?.notificationUpdatesPaused == true }
    var playbackRoute: ProductScreenRoute? { isConnected ? screenRoute : nil }
    func allows(_ feature: ProductFeature) -> Bool {
        guard preferences.policy.connectionPermitted, isConnected, preferences.policy.permits(feature),
            status?.policy[feature.rawValue] == true
        else { return false }
        switch feature {
        case .messages: return status?.messagesReady == true
        case .calls: return true
        case .notifications: return status?.notificationsReady == true
        case .clipboard: return status?.isPrimaryMac != false
        default: return true
        }
    }
    private var connectionIntentToken = UUID()
    private var disconnectReleaseToken: UUID?
    private var pendingConnectionDebugEnable = false
    private var phoneResumeRequestedAt: Date?
    private var phoneResumeRequested: Bool { phoneResumeRequestedAt.map { now().timeIntervalSince($0) < 60 } == true }
    private var connectionIntentTask: Task<Void, Never>?
    private var liftingPhoneHold = false
    private var phoneResumeCandidates: [AndroidDevice] {
        connection.devices.filter { $0.isReady && ($0.transport == .usb || connection.isMainLocalDevice($0)) }
            .filter { PairedDevice.isPersistentADBRoute($0.serial) }
            .sorted { ($0.transport == .usb ? 0 : 1, $0.serial) < ($1.transport == .usb ? 0 : 1, $1.serial) }
    }
    var phoneOnCable: Bool {
        phoneResumeCandidates.contains { $0.transport == .usb && connection.isMainLocalDevice($0) }
    }
    var phoneHoldLiftAvailable: Bool {
        !phoneOff && !liftingPhoneHold && mainDeviceID.map { physicalRouteRegistry.hasPairing(deviceID: $0) } == true
            && (nativeLAN.heldResumeAllowed == true
                || (connection.tool(.adb).executableURL != nil && !phoneResumeCandidates.isEmpty))
    }
    func liftPhoneHold() async {
        guard phoneHoldLiftAvailable, let device = mainDeviceID else { return }
        let intent = connectionIntentToken
        liftingPhoneHold = true
        defer { liftingPhoneHold = false }
        var failure: Error = ProductError.notConnected
        if nativeLAN.heldResumeAllowed == true {
            do {
                try await nativeLAN.liftPhoneHold()
                guard connectionIntentToken == intent, mainDeviceID == device, !Task.isCancelled else { return }
                publishProblem(nil)
                await reconnect()
                return
            } catch { failure = error }
        }
        guard let adb = connection.tool(.adb).executableURL else {
            publishProblem(human(failure))
            return
        }
        for candidate in phoneResumeCandidates {
            guard connectionIntentToken == intent, mainDeviceID == device, !Task.isCancelled else { return }
            do {
                try await localBridge.liftPhoneHold(adbURL: adb, serial: candidate.serial, deviceID: device)
                guard connectionIntentToken == intent, mainDeviceID == device, !Task.isCancelled else { return }
                publishProblem(nil)
                await reconnect()
                return
            } catch { failure = error }
        }
        if connectionIntentToken == intent, mainDeviceID == device { publishProblem(human(failure)) }
    }
    func reconnect() async {
        connectionIntentToken = UUID()
        connectionIntentTask?.cancel()
        connectionIntentTask = nil
        pendingConnectionDebugEnable = true
        phoneResumeRequestedAt = now()
        await refreshSession(initiatedByUser: true)
        if phoneHeld { await liftPhoneHold() }
        sendPendingConnectionDebugEnable()
    }
    private static func connectionDebuggingScope(_ status: ProductStatus?) -> PhoneConnectionDebugging.Scope {
        status?.debuggingFollowsConnection == true ? .connection : .all
    }
    private func sendPendingConnectionDebugEnable() {
        guard pendingConnectionDebugEnable, !stopped, preferences.policy.connectionPermitted,
            let context = session, context.ready, !context.phoneHold, let device = mainDeviceID, let status
        else { return }
        let scope = Self.connectionDebuggingScope(status)
        pendingConnectionDebugEnable = false
        phoneResumeRequestedAt = nil
        guard context.channel.negotiatedCapabilities.contains(PhoneConnectionDebugging.capability) else { return }
        let token = connectionIntentToken
        connectionIntentTask = Task { [weak self] in
            guard let self, token == connectionIntentToken, !Task.isCancelled else { return }
            _ = try? await context.request(
                ProductRequest(
                    action: PhoneConnectionDebugging.action,
                    parameters: PhoneConnectionDebugging.parameters(enabled: true, scope: scope), target: device),
                timeout: 2)
            if token == connectionIntentToken { connectionIntentTask = nil }
        }
    }
    private func resumePhoneForPendingUserRequest() {
        guard phoneResumeRequested, !stopped, preferences.policy.connectionPermitted,
            phoneHeld, !phoneOff, phoneHoldLiftAvailable
        else { return }
        Task { [weak self] in
            guard let self, phoneResumeRequested, !stopped else { return }
            await liftPhoneHold()
        }
    }
    func recoverAfterAuthenticatedPeerClose(isCurrent: @MainActor () -> Bool) async {
        guard isCurrent() else { return }
        await refreshSession(initiatedByUser: false)
    }
    private func receiveAuthenticatedLocalClose(_ notice: LocalSessionCloseNotice) async {
        let epoch = generation
        let device = mainDeviceID
        let route = screenRoute
        await recoverAfterAuthenticatedPeerClose {
            notice.isCurrent() && physicalRouteRegistry.isCurrentAuthority(notice.context)
                && generation == epoch && mainDeviceID == device && screenRoute == route
                && device != nil && notice.context.credentials.device.deviceID == device
        }
    }
    func applyHelperReconnect() async throws {
        guard preferences.isAuthority, preferences.policy.connectionPermitted, !stopped, !phoneHeld, !phoneOff else {
            throw HelperError.unavailable
        }
        await refreshSession(initiatedByUser: false)
    }
    func applyHelperConnectionResume() async throws {
        guard preferences.isAuthority else { throw HelperError.unavailable }
        pauseExpiry?.cancel()
        pauseExpiry = nil
        connectionIntentTask?.cancel()
        connectionIntentTask = nil
        pendingConnectionDebugEnable = false
        phoneResumeRequestedAt = nil
        preferences.setConnection(enabled: true)
        stopped = false
        pausedUntil = .distantPast
        await refreshSession(initiatedByUser: false)
    }
    var helperRelayLive: Bool { paths?.available.contains { $0.kind == .relayDirect || $0.kind == .relayWSS } ?? false }
    func helperPeerLiveness() -> HelperPeerLiveness {
        let live = !(paths?.available.isEmpty ?? true)
        return HelperPeerLiveness(
            binding: mainDeviceID ?? "", live: live,
            intended: !stopped && preferences.policy.connectionPermitted && !phoneHeld && !phoneOff)
    }
    func helperBeginConnectionVerification(_ operation: String) {
        helperEndConnectionVerification(operation)
        if let paths { helperConnectionVerifications[operation] = HelperConnectionVerification(paths: paths) }
    }
    func helperEndConnectionVerification(_ operation: String) {
        helperConnectionVerifications.removeValue(forKey: operation)?.finish()
    }
    private func helperConnectionPolicyMatches(_ expected: SettingBundle) -> Bool {
        if expected.groupID == "mac.autoReconnect" {
            return expected.values["value"].bool == connection.autoReconnectEnabled
        }
        return (try? preferences.helperBundle("mac.routing")) == expected
    }
    func helperConnectionObservation(_ operation: String, expected: SettingBundle) -> HelperRecoveryObservation {
        guard let verification = helperConnectionVerifications[operation], verification.paths === paths else {
            return .init(state: .pending)
        }
        if let confirmed = verification.confirmed, confirmed.expected == expected,
            confirmed.revision == preferences.policy.revision, confirmed.carrier == paths?.current?.id,
            confirmed.generation == generation, helperConnectionPolicyMatches(expected)
        {
            if verification.loss.observed { return .init(state: .failed("connectionLost")) }
            return .init(
                state: .passed,
                details: .object(["policyTransitionComplete": .bool(true), "statusAfterCommit": .bool(true)]))
        }
        guard verification.resourcesFinished else {
            if verification.resources == nil {
                verification.resources = Task { [weak verification, connection] in
                    await connection.helperAwaitPolicyResources()
                    guard !Task.isCancelled else { return }
                    verification?.resourcesFinished = true
                }
            }
            return .init(state: .pending)
        }
        guard !connection.helperPolicyTransitionPending else { return .init(state: .pending) }
        if verification.loss.observed { return .init(state: .failed("connectionLost")) }
        guard helperConnectionPolicyMatches(expected) else { return .init(state: .pending) }
        guard verification.request == nil, let session, session.ready, let carrier = paths?.current,
            let device = mainDeviceID
        else { return .init(state: .pending) }
        let epoch = generation
        let revision = preferences.policy.revision
        verification.request = Task { [weak self, weak verification] in
            guard let self, let verification else { return }
            defer { verification.request = nil }
            do {
                let reply = try await session.request(
                    ProductRequest(
                        action: "status", parameters: MacPeerStatus.parameters(authenticatedV2: true), target: device),
                    timeout: 5)
                let status = try reply.decode(ProductStatus.self)
                guard !Task.isCancelled, generation == epoch, preferences.policy.revision == revision,
                    helperConnectionVerifications[operation] === verification, self.session === session,
                    paths?.current?.id == carrier.id, status.deviceID == device, session.ready,
                    helperConnectionPolicyMatches(expected), !verification.loss.observed
                else { return }
                verification.confirmed = (expected, revision, carrier.id, epoch)
            } catch {}
        }
        return .init(state: .pending)
    }
    func helperDiagnostics() async throws -> HelperJSON { try await diagnostics.helperSnapshot() }
    func helperScreenProgress() async throws -> ScreenProgressSample? {
        try JSONDecoder().decode(ScreenProgressExport.self, from: await diagnostics.exportScreenProgress()).main
    }
    private func refreshSession(initiatedByUser: Bool) async {
        if initiatedByUser {
            unsupportedLocalSerials.removeAll()
            preferences.setConnection(enabled: true)
            stopped = false
            pausedUntil = .distantPast
        }
        if initiatedByUser, phoneHeld {
            await connection.refresh()
            (observedRoutes, observedUSBSerials) = currentRoutes()
            await recheckPhoneHold(
                serials: phoneResumeCandidates.filter(connection.isMainLocalDevice).map(\.serial), initiatedByUser: true
            )
        }
        guard preferences.policy.connectionPermitted, !stopped else { return }
        if phoneHeld {
            mobileData?.start()
            return
        }
        startPolling()
        if initiatedByUser {
            restartPatience(manual: true)
            publishCurrentPath()
        }
        if initiatedByUser { mobileData?.retry() } else { mobileData?.start() }
        await connection.refresh(reported: initiatedByUser)
        await refresh(force: true)
        notifySessionReady()
    }
    private func recheckPhoneHold(serials: [String], initiatedByUser: Bool = false) async {
        if checkingPhoneHold, initiatedByUser {
            await withCheckedContinuation { phoneHoldCheckWaiters.append($0) }
            return
        }
        guard !checkingPhoneHold, phoneHeld, (!phoneOff || initiatedByUser), sessionRole == .owner,
            preferences.policy.connectionPermitted, !stopped, let device = mainDeviceID,
            let serial = serials.first(where: { serial in
                connection.devices.contains { $0.serial == serial && connection.isMainLocalDevice($0) }
            }), let adb = connection.tool(.adb).executableURL
        else { return }
        checkingPhoneHold = true
        defer {
            checkingPhoneHold = false
            let waiters = phoneHoldCheckWaiters
            phoneHoldCheckWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        do {
            _ = try await localBridge.gatewayConnection(
                adbURL: adb, serial: serial, timeout: 3, freshBootstrap: true, target: device)
        } catch {
            if mainDeviceID == device, !(error is PhoneHoldError) { diagnostics.recordFailure(error) }
        }
    }
    func disconnect() {
        connectionIntentToken = UUID()
        let token = connectionIntentToken
        pendingConnectionDebugEnable = false
        phoneResumeRequestedAt = nil
        connectionIntentTask?.cancel()
        connectionIntentTask = nil
        let context = session
        let scope = Self.connectionDebuggingScope(status)
        let release = closeHeldScreenInput?()
        preferences.persistDisconnectIntent()
        polling?.cancel()
        polling = nil
        stopped = true
        invalidate()
        publishPhase(.disconnected)
        guard let context, context.ready, !context.phoneHold, let device = mainDeviceID,
            context.channel.negotiatedCapabilities.contains(PhoneConnectionDebugging.capability)
        else {
            guard let release else {
                finishDisconnect()
                return
            }
            disconnectReleaseToken = token
            finishIntent(after: release) { [weak self] in self?.finishDisconnect() }
            return
        }
        disconnectReleaseToken = token
        connectionIntentTask = Task { [weak self] in
            await release?.value
            _ = try? await context.request(
                ProductRequest(
                    action: PhoneConnectionDebugging.action,
                    parameters: PhoneConnectionDebugging.parameters(enabled: false, scope: scope), target: device),
                timeout: 2)
            guard let self, token == connectionIntentToken, !Task.isCancelled else { return }
            connectionIntentTask = nil
            finishDisconnect()
        }
    }
    private func finishIntent(after release: Task<Void, Never>, perform: @escaping @MainActor () -> Void) {
        let token = connectionIntentToken
        connectionIntentTask = Task { [weak self] in
            await release.value
            guard let self, token == connectionIntentToken, !Task.isCancelled else { return }
            connectionIntentTask = nil
            perform()
        }
    }
    private func finishDisconnect() {
        disconnectReleaseToken = nil
        heldUSBRecheck?.cancel()
        heldUSBRecheck = nil
        pauseExpiry?.cancel()
        pauseExpiry = nil
        mobileData?.stop()
        nativeLAN.stop()
        if let mainDeviceID { physicalRouteRegistry.retire(deviceID: mainDeviceID) }
        preferences.setConnection(enabled: false)
        stopped = true
        if let mainDeviceID { physicalRouteRegistry.phoneResumed(deviceID: mainDeviceID) }
        invalidate()
        publishPhase(.disconnected)
    }
    func pause() {
        connectionIntentToken = UUID()
        pendingConnectionDebugEnable = false
        phoneResumeRequestedAt = nil
        connectionIntentTask?.cancel()
        connectionIntentTask = nil
        polling?.cancel()
        polling = nil
        heldUSBRecheck?.cancel()
        heldUSBRecheck = nil
        carrierOpenings.values.forEach { $0.task.cancel() }
        carrierOpenings.removeAll()
        guard let release = closeHeldScreenInput?() else {
            finishPause()
            return
        }
        finishIntent(after: release) { [weak self] in self?.finishPause() }
    }
    private func finishPause() {
        nativeLAN.stop()
        if let mainDeviceID { physicalRouteRegistry.retire(deviceID: mainDeviceID) }
        pausedUntil = now().addingTimeInterval(ConnectionEnginePolicy.Status.pauseSeconds)
        preferences.setConnection(enabled: true, pausedUntil: pausedUntil.timeIntervalSince1970)
        paths?.setAllowedKinds([])
        invalidate()
        publishPhase(.paused)
        mobileData?.stop()
        schedulePauseExpiry()
    }
    private func schedulePauseExpiry() {
        pauseExpiry?.cancel()
        guard pausedUntil.timeIntervalSince1970 > 0 else { return }
        let deadline = pausedUntil
        let pauseSleep = pauseSleep
        pauseExpiry = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.pausedUntil == deadline, let current = self?.now() else { return }
                let remaining = deadline.timeIntervalSince(current)
                if remaining > 0 {
                    do { try await pauseSleep(.seconds(min(remaining, 60))) } catch { return }
                    continue
                }
                guard let self else { return }
                self.preferences.reload()
                guard self.preferences.policy.connectionEnabled,
                    self.preferences.policy.pauseUntilEpochSeconds == deadline.timeIntervalSince1970
                else { return }
                self.preferences.setConnection(enabled: true)
                self.pausedUntil = .distantPast
                self.startPolling()
                self.mobileData?.start()
                await self.refresh(force: true)
                return
            }
        }
    }
    private func invalidate() {
        endPatience()
        gap = nil
        debuggingState = nil
        automaticReads.reset()
        generation = UUID()
        publishStatus(nil)
        localStatus = nil
        localStatusSerial = nil
        publishScreenRoute(nil)
        if connectivity != .lost { connectivity = .lost }
    }
    private var refreshing = false
    private var refreshPending = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var presentationRefreshPending = true
    private var macChargePending = false
    private var lastPhonePresentation: (deviceID: String, revision: Int64)?
    var readMacBattery: @MainActor () -> MacBatteryStatus = MacBatteryStatus.read
    func macChargeChanged(_ battery: MacBatteryStatus) async {
        guard sessionRole == .owner, let main = mainDeviceID else { return }
        var parameters = MacPeerStatus.parameters(battery: battery)
        parameters["refreshStatus"] = "false"
        parameters["automaticContentDownloads"] =
            mobileData?.automaticContentDownloadsAllowed() == false ? "false" : "true"
        let sessions = physicalRouteRegistry.connectedSessions
        let mainConnected = sessions.contains { $0.credentials.device.deviceID == main }
        let mainAsleep = mainConnected && status?.isInteractive == false
        let told = await withTaskGroup(of: String?.self, returning: Set<String>.self) { group in
            for session in sessions {
                guard let device = session.credentials.device.deviceID, !(mainAsleep && device == main) else {
                    continue
                }
                let request = ProductRequest(action: "relayPing", parameters: parameters, target: device)
                group.addTask { (try? await session.request(request, timeout: 5))?.ok == true ? device : nil }
            }
            var told = Set<String>()
            for await device in group { if let device { told.insert(device) } }
            return told
        }
        guard !told.contains(main), mainDeviceID == main else { return }
        if mainAsleep {
            macChargePending = true
            return
        }
        presentationRefreshPending = true
        if mainConnected { await refresh(force: true) }
    }
    func refreshPresentation() async {
        if activeTransport == .mobileData, mobileData?.state.isConnected == true {
            await mobileData?.refreshPresentation()
        } else {
            presentationRefreshPending = true
            if refreshing {
                refreshPending = true
                return
            }
            await refresh(force: true)
        }
    }
    func companionVersionConfirmed(serial: String) async {
        await localBridge.clearUnsupportedFailure(serial: serial)
        unsupportedLocalSerials.remove(serial)
    }

    @discardableResult func refresh(watch: Bool = false, force: Bool = false, waitForFreshStatus: Bool = false) async
        -> Bool
    {
        await refreshStatus(watch: watch, force: force, waitForFreshStatus: waitForFreshStatus)
    }
    private func refreshStatus(watch: Bool = false, force: Bool = false, waitForFreshStatus: Bool = false) async -> Bool
    {
        guard sessionRole == .owner, !stopped,
            preferences.policy.connectionPermitted, !phoneHeld, let device = mainDeviceID
        else { return false }
        nativeLAN.configure(
            deviceID: device,
            enabled: nativeEnabled
                && (preferences.policy.automaticTransport || preferences.policy.connectionMode == .local))
        mobileData?.start(statusRefresh: true)
        let candidates = connection.devices.filter(connection.isMainLocalDevice)
        let readyUSB = Set(
            connection.devices.filter { RelayIdentity.current.allowsSetupTransport($0.transport) && $0.isReady }.map(
                \.serial))
        var liveSerials = Set<String>()
        for carrier in paths?.available ?? [] {
            if carrier.kind == .usb && !readyUSB.contains(carrier.serial ?? "") {
                paths?.down(carrier.id)
            } else if let serial = carrier.serial, carrier.kind == .usb || carrier.kind == .wirelessADB {
                liveSerials.insert(serial)
            }
        }
        let candidateSerials = Set(candidates.map(\.serial))
        unsupportedLocalSerials.formIntersection(candidateSerials)
        for serial in carrierOpenings.keys where !candidateSerials.contains(serial) {
            carrierOpenings.removeValue(forKey: serial)?.task.cancel()
        }
        if let adb = connection.tool(.adb).executableURL {
            for candidate in candidates
            where carrierOpenings[candidate.serial] == nil && !liveSerials.contains(candidate.serial)
                && !unsupportedLocalSerials.contains(candidate.serial)
            {
                let serial = candidate.serial
                let openingGeneration = generation
                let openingID = UUID()
                let opening = Task { [weak self, localBridge] in
                    defer {
                        if self?.carrierOpenings[serial]?.id == openingID { self?.carrierOpenings[serial] = nil }
                    }
                    var attempt = 0
                    while !Task.isCancelled, self?.mainDeviceID == device,
                        self?.preferences.policy.connectionPermitted == true, self?.stopped == false,
                        self?.phoneHeld == false,
                        self?.connection.devices.contains(where: {
                            $0.serial == serial && self?.connection.isMainLocalDevice($0) == true
                        }) == true
                    {
                        do {
                            _ = try await localBridge.gatewayConnection(
                                adbURL: adb, serial: serial, timeout: 2, target: device)
                            self?.publishCurrentPath()
                            return
                        } catch {
                            if let self, self.generation == openingGeneration, self.mainDeviceID == device,
                                self.session?.ready != true,
                                let issue = error as? ConnectionEngineError
                            {
                                self.connectionIssue = issue
                                self.publishProblem(issue.localizedDescription)
                                self.publishCurrentPath()
                            }
                            let failure = ConnectionFailure.classify(error)
                            if failure == .unsupported, self?.carrierOpenings[serial]?.id == openingID {
                                self?.unsupportedLocalSerials.insert(serial)
                            }
                            if error is PhoneHoldError || failure.isPermanent { return }
                            do {
                                try await Task.sleep(for: .seconds(TransportProbeSchedule.delay(afterFailure: attempt)))
                            } catch { return }
                            attempt += 1
                        }
                    }
                }
                carrierOpenings[serial] = (openingID, opening)
            }
        }
        publishCurrentPath()
        if refreshing {
            if waitForFreshStatus {
                await withCheckedContinuation { refreshWaiters.append($0) }
                guard !Task.isCancelled else { return false }
                return await refreshStatus(force: force, waitForFreshStatus: true)
            } else {
                refreshPending = refreshPending || force
            }
            return false
        }
        guard let session, paths?.current != nil else { return false }
        let refreshGeneration = generation
        refreshing = true
        let presenting = presentationRefreshPending
        let charging = macChargePending
        var presented = false
        presentationRefreshPending = false
        macChargePending = false
        defer {
            refreshing = false
            if presenting, !presented { presentationRefreshPending = true }
            if charging, !presented { macChargePending = true }
            let waiters = refreshWaiters
            refreshWaiters.removeAll()
            waiters.forEach { $0.resume() }
            if refreshPending {
                refreshPending = false
                Task { [weak self] in await self?.refresh(force: true) }
            }
        }
        let failureContext = RequestFailureContext()
        var parameters = MacPeerStatus.parameters(
            battery: presenting || charging ? readMacBattery() : nil, authenticatedV2: true)
        parameters["refreshStatus"] = String(presenting)
        do {
            let reply = try await RequestFailureContext.$current.withValue(failureContext) { [parameters] in
                try await session.request(ProductRequest(action: "status", parameters: parameters, target: device))
            }
            let response = try reply.decode(ProductStatus.self)
            guard generation == refreshGeneration else { return false }
            guard response.deviceID == mainDeviceID else { throw ProductError.changedDevice }
            guard applyLocalStatus(response, context: session, serial: paths?.current?.serial) else { return false }
            presented = true
            connection.observeAuthenticatedADBRoute(serial: paths?.current?.serial, deviceID: response.deviceID)
            if connectionIssue != nil { connectionIssue = nil }
            publishProblem(nil)
            publishCurrentPath()
            notifySessionReady()
            return true
        } catch {
            if case ProductError.changedDevice = error {
                session.close()
            } else if !(error is CancellationError), mainDeviceID == device {
                let code = diagnostics.recordFailure(error, connectionStage: .request)
                diagnostics.recordRing(code: code, .mac)
                diagnostics.recordRequestFailure(error, action: "status", automatic: true, context: failureContext)
            }
            return false
        }
    }
    private func applyCarrierPolicy(_ policy: ProductPolicy) {
        if disconnectReleaseToken == connectionIntentToken { return }
        let kinds = hotspotRoute.allowedKinds(
            automatic: policy.automaticTransport, mobileData: policy.connectionMode == .mobileData)
        let suspended = !kinds.contains(.relayWSS)
        if suspended { mobileData?.setInternetConnectionSuspended(true) }
        paths?.setAllowedKinds(policy.connectionPermitted && !stopped ? kinds : [])
        if !suspended { mobileData?.setInternetConnectionSuspended(false) }
    }
    private func refreshHotspotRoute() {
        hotspotRoute.networkChanged(gateways: hotspotGateways, inspect: hotspotLink)
        onPhoneHotspot = hotspotRoute.onPhoneHotspot
    }
    private func hotspotGateways(on interfaces: Set<String>) -> [[UInt8]] {
        monitor?.currentPath.gateways.compactMap { endpoint -> [UInt8]? in
            guard case .hostPort(let host, _) = endpoint else { return nil }
            if let interface = host.interface, !interfaces.contains(interface.name) { return nil }
            switch host {
            case .ipv4(let address) where !address.isLinkLocal: return Array(address.rawValue)
            case .ipv6(let address) where !address.isLinkLocal: return Array(address.rawValue)
            default: return nil
            }
        } ?? []
    }
    private func restartPatience(manual: Bool = false) {
        let retrying = manual || attempt == .manual
        endPatience()
        guard paths?.current == nil else { return }
        if retrying { attempt = .manual }
        let sleep = patienceSleep
        patience = Task { [weak self] in
            do { try await sleep(.seconds(PhoneGap.patience)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            attempt = .timedOut
            publishCurrentPath()
        }
    }
    private func endPatience() {
        patience?.cancel()
        patience = nil
        attempt = .automatic
    }
    private var gapEvidence: PhoneGap.Evidence {
        let policy = preferences.policy
        let local = policy.automaticTransport || policy.connectionMode == .local
        let localPairing = mobileData?.pairedLocalOnly == true
        return .init(
            pairingMissing: connectionIssue == .pairingMissing,
            needsNearby: localPairing && policy.transportSelection == .directOnly,
            usbUnready: local && connection.devices.contains { $0.transport == .usb && !$0.isReady },
            usbSilent: local
                && connection.devices.contains { $0.transport == .usb && connection.isMainLocalDevice($0) },
            macOnline: networkHasSignal,
            internetRefusals: mobileData?.authenticationBackoff.failures ?? 0,
            blocked: local ? connection.localNetworkProblem : nil,
            nearbyOnly: localPairing || policy.transportSelection == .localOnly,
            absentFromServer: mobileData?.presenceEvidence == .relayPeerAbsent,
            patienceSpent: attempt == .timedOut,
            last: lastPhoneResponse)
    }
    var lastPhoneResponse: Date? {
        [lastPhoneResponseAt, mobileData?.lastAuthenticatedPhoneAt].compactMap { $0 }.max()
    }
    func internetStateChanged() {
        guard mainDeviceID != nil, paths?.current == nil else { return }
        publishCurrentPath()
    }
    private func publishCurrentPath() {
        guard preferences.policy.connectionPermitted, !stopped, !phoneHeld else { return }
        guard let carrier = paths?.current else {
            if patience == nil { restartPatience() }
            gap = attempt == .manual ? nil : PhoneGap.resolve(gapEvidence)
            publishScreenRoute(nil)
            if connectivity != .lost { connectivity = .lost }
            publishPhase(attempt == .manual || lastPhoneResponseAt != nil ? .reconnecting : .searching)
            return
        }
        endPatience()
        gap = nil
        switch carrier.kind {
        case .usb, .wirelessADB:
            publishTransport(.local)
            if let serial = carrier.serial {
                connection.selectProvenLocalRoute(serial: serial)
                publishScreenRoute(.local(serial: serial))
            }
        case .lan:
            publishTransport(.local)
            publishScreenRoute(.nativeLAN(routeID: carrier.id))
        case .relayDirect, .relayWSS:
            publishTransport(.mobileData)
            publishScreenRoute(.internet)
        }
        if let status, status.deviceID == mainDeviceID {
            if connectivity != .connected { connectivity = .connected }
            publishPhase(status.connected ? .connected : .paused)
        }
    }
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String] = [:], feature: ProductFeature? = nil,
        target: String? = nil, as type: T.Type = T.self
    ) async throws -> T {
        try await dispatchRequest(
            action, parameters: parameters, feature: feature, target: target, requestID: nil, as: type)
    }
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String] = [:],
        feature: ProductFeature? = nil, target: String? = nil, requestID: String, as type: T.Type = T.self
    ) async throws -> T {
        guard UUID(uuidString: requestID)?.uuidString.lowercased() == requestID else { throw V2Error.invalid }
        return try await dispatchRequest(
            action, parameters: parameters, feature: feature, target: target, requestID: requestID, as: type)
    }
    private func dispatchRequest<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String],
        feature: ProductFeature?, target: String?, requestID: String?, as type: T.Type
    ) async throws -> T {
        let automatic = requestID == nil && Self.isAutomaticRead(action)
        let prefetch = AutomaticReadExecution.prefetch
        let userInitiated = ContentDownloadExecution.userInitiated
        let contentAutomatic = prefetch && !userInitiated && AutomaticContentReadIntent.actions.contains(action)
        let context = RequestFailureContext()
        var started = false
        var recorded = false
        let recordFailure: @MainActor (Error) -> Void = { [self] error in
            guard started, !recorded, !(error is CancellationError) else { return }
            recorded = true
            let code = diagnostics.recordFailure(error, connectionStage: .request)
            diagnostics.recordRing(code: code, .mac)
            diagnostics.recordRequestFailure(error, action: action, automatic: automatic, context: context)
        }
        let operation: @MainActor () async throws -> T = { [self] in
            started = true
            do {
                let result = try await RequestFailureContext.$current.withValue(context) {
                    try await ContentDownloadExecution.$userInitiated.withValue(userInitiated) {
                        try await AutomaticReadExecution.$prefetch.withValue(prefetch) {
                            try await performRequest(
                                action, parameters: parameters, feature: feature, target: target, requestID: requestID,
                                as: type)
                        }
                    }
                }
                complete(action: action)
                return result
            } catch {
                recordFailure(error)
                throw error
            }
        }
        if automatic, sessionRole == .owner, preferences.policy.connectionPermitted, !stopped, Date() >= pausedUntil,
            let lane = AutomaticReadCoordinator.lane(for: action)
        {
            if activeTransport == .mobileData { try await mobileData?.recoverWaitingAutomaticReadiness() }
            let token = generation
            do {
                return try await automaticReads.read(
                    key: AutomaticReadCoordinator.key(
                        action: action, parameters: parameters,
                        target: target ?? mainDeviceID, type: type), lane: lane,
                    priority: AutomaticReadCoordinator.priority(for: action), transport: activeTransport,
                    scope: token.uuidString + "/"
                        + preferences.policy.enabled.map(\.rawValue).sorted().joined(separator: ",")
                        + "/contentAutomatic:\(contentAutomatic)",
                    operation: operation)
            } catch {
                if token != generation { throw ProductError.changedDevice }
                recordFailure(error)
                throw error
            }
        }
        return try await operation()
    }
    var notificationRetentionAuthority: NotificationRetentionAuthority? {
        guard isConnected else { return nil }
        return notificationRetentionAuthority(status: status, transport: activeTransport)
    }
    func notificationRetentionAuthority(status snapshot: ProductStatus?, transport: ProductConnectionMode)
        -> NotificationRetentionAuthority?
    {
        .snapshot(
            snapshot, device: mainDeviceID, generation: generation,
            connectionPermitted: preferences.policy.connectionPermitted && !stopped,
            notificationFeaturePermitted: preferences.policy.permits(.notifications), transport: transport)
    }
    static func isAutomaticRead(_ action: String) -> Bool { AutomaticReadCoordinator.lane(for: action) != nil }
    var automaticContentDownloadsAllowed: () -> Bool = { true }
    private func performRequest<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String], feature: ProductFeature?,
        target: String?, requestID: String?, as type: T.Type
    ) async throws -> T {
        func notSubmitted(_ error: Error) -> Error {
            action == "notificationAction" ? ProductRequestNotSubmitted(underlying: error) : error
        }
        guard sessionRole == .owner, preferences.policy.connectionPermitted, !stopped, Date() >= pausedUntil,
            let status,
            status.connected, status.deviceID == mainDeviceID
        else { throw notSubmitted(ProductError.notConnected) }
        let contentReadAutomatic = AutomaticReadExecution.prefetch && !ContentDownloadExecution.userInitiated
        if contentReadAutomatic, AutomaticContentReadIntent.downloadActions.contains(action),
            !automaticContentDownloadsAllowed()
        {
            throw CancellationError()
        }
        let parameters = AutomaticContentReadIntent.parameters(
            parameters, action: action, automatic: contentReadAutomatic,
            supported: status.contentSyncPolicy != nil)
        if let feature, !allows(feature) { throw notSubmitted(ProductError.remote("disabled")) }
        if let target, target != status.deviceID { throw notSubmitted(ProductError.changedDevice) }
        if contentReadAutomatic, NotificationUpdatePolicy.blocks(action, paused: notificationUpdatesPaused) {
            throw notSubmitted(ProductError.remote("notifications_paused_cellular"))
        }
        if action == "mediaCommand", !allows(.notifications) { throw ProductError.remote("disabled") }
        guard let session else { throw notSubmitted(ProductError.notConnected) }
        let result: ProductReply
        do {
            result = try await session.request(
                ProductRequest(
                    action: action, parameters: parameters,
                    target: status.deviceID, transportRequestID: requestID), phoneVersionCode: status.appVersionCode)
        } catch {
            guard mainDeviceID == status.deviceID else { throw ProductError.changedDevice }
            throw error
        }
        try Task.checkCancellation()
        guard mainDeviceID == status.deviceID else { throw ProductError.changedDevice }
        if let feature, !preferences.policy.permits(feature) { throw ProductPolicyRevoked() }
        let decodeGeneration = generation
        let decodeEpoch = identityEpoch
        let decoded = try await BackgroundWork.run { try result.decode(type) }
        try Task.checkCancellation()
        guard generation == decodeGeneration, identityEpoch == decodeEpoch, mainDeviceID == status.deviceID else {
            throw ProductError.changedDevice
        }
        if let source = result.readEvidence?.observation.sourceEpoch,
            let current = self.session?.channel.authenticatedPeerHello?.sourceEpoch,
            source != current
        {
            throw ConnectionEngineError.staleObservation
        }
        if let feature, !preferences.policy.permits(feature) { throw ProductPolicyRevoked() }
        if action == "subscriptions" || action == "callSubscriptions", let roster = decoded as? ProductSubscriptions,
            self.session === session, isConnected,
            status.subscriptionsSourceEpoch == self.status?.subscriptionsSourceEpoch,
            status.subscriptionsRevision == self.status?.subscriptionsRevision
        {
            readPermissions.subscriptions = roster.permissionGranted
        } else if action == "recent", feature == .files, parameters["kind"] == "files",
            let page = decoded as? ProductRecentPage,
            self.session === session, isConnected
        {
            readPermissions.observeFiles(page.access)
        }
        return decoded
    }
    func streamPreparedFile(
        _ file: ProductFile, to destination: URL,
        feature: ProductFeature, target: String
    ) async throws -> Bool {
        guard let context = session, !stopped, Date() >= pausedUntil else { throw ProductError.notConnected }
        guard mainDeviceID == target else { throw ProductError.changedDevice }
        guard feature == .photos || feature == .files, allows(feature) else { throw ProductError.remote("disabled") }
        let worker = BulkFileTransferWorker(journal: FilePreviewStorage.transferJournal(for: destination))
        let result = try await worker.download(
            file, into: destination.deletingLastPathComponent(), device: target, feature: feature,
            connect: { id in try context.bulkConnection(id) },
            publish: { [weak self] partial, _, _ in
                try await MainActor.run {
                    try Task.checkCancellation()
                    guard let self, self.mainDeviceID == target else { throw ProductError.changedDevice }
                    guard self.allows(feature) else { throw ProductError.remote("disabled") }
                    if FileManager.default.fileExists(atPath: destination.path) {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
                    } else {
                        try FileManager.default.moveItem(at: partial, to: destination)
                    }
                    return destination
                }
            })
        return result != nil
    }

    @ProductPublished private(set) var wakeOutcome: PhoneWakeOutcome?
    private var wakeAttempt = UUID()

    @discardableResult func wakeDisplay() async throws -> PhoneWakeOutcome {
        let attempt = UUID()
        wakeAttempt = attempt
        wakeOutcome = nil
        do {
            let outcome = try await requestDisplayWake()
            guard wakeAttempt == attempt else { throw ProductError.changedDevice }
            wakeOutcome = outcome
            return outcome
        } catch {
            if wakeAttempt == attempt { wakeOutcome = .failed(.classify(error)) }
            throw error
        }
    }

    private func requestDisplayWake() async throws -> PhoneWakeOutcome {
        guard allows(.screen), let target = status?.deviceID else { throw ProductError.notConnected }
        if session?.channel.negotiatedCapabilities.contains("helperGatewayV2") == true {
            let result: GatewayUtilityResult = try await request(
                GatewayUtility.wake.rawValue, feature: .screen, target: target)
            guard mainDeviceID == target, allows(.screen) else { throw ProductError.changedDevice }
            return result.state == .on ? .confirmed : (result.requested ? .requested : .failed(.unavailable))
        }
        if activeTransport == .mobileData {
            guard let mobileData else { throw ProductError.notConnected }
            let token = generation
            let outcome = try await mobileData.wakeDisplay(deviceID: target)
            guard token == generation, mainDeviceID == target, status?.deviceID == target,
                allows(.screen)
            else { throw ProductError.changedDevice }
            return outcome
        }
        guard let snapshot = connection.adbSnapshot,
            localStatus?.deviceID == target, localStatusSerial == snapshot.device.serial
        else { throw ProductError.changedDevice }
        let token = generation
        let adb = ADBClient(executableURL: snapshot.executableURL, runner: runner)
        let identity: ProductStatus = try await adb.product(
            ProductRequest(action: "status", target: target), serial: snapshot.device.serial)
        try Task.checkCancellation()
        guard token == generation, identity.deviceID == target, status?.deviceID == target,
            mainDeviceID == target, activeTransport == .local, allows(.screen),
            identity.policy["screen"] == true,
            connection.adbSnapshot?.device.serial == snapshot.device.serial
        else { throw ProductError.changedDevice }
        try await adb.wakeDisplay(serial: snapshot.device.serial)
        try Task.checkCancellation()
        guard token == generation, mainDeviceID == target, status?.deviceID == target,
            activeTransport == .local, allows(.screen),
            connection.adbSnapshot?.device.serial == snapshot.device.serial
        else { throw ProductError.changedDevice }
        let observed = try? await readDisplayState(snapshot.executableURL, snapshot.device.serial)
        try Task.checkCancellation()
        guard token == generation, mainDeviceID == target, status?.deviceID == target,
            activeTransport == .local, allows(.screen),
            connection.adbSnapshot?.device.serial == snapshot.device.serial
        else { throw ProductError.changedDevice }
        return observed == .on ? .confirmed : .requested
    }

    func chooseFileOnPhone() async -> PhoneFilePickerResult {
        updatePhoneFilePickerAvailability()
        guard phoneFilePickerAvailability.isAvailable, let target = mainDeviceID, status?.deviceID == target else {
            return .localConnectionRequired
        }
        if case .nativeLAN = screenRoute {
            do {
                let result: GatewayUtilityResult = try await request(
                    GatewayUtility.filePicker.rawValue, feature: .files, target: target)
                guard mainDeviceID == target, status?.deviceID == target else { return .changedDevice }
                return result.requested ? .opened : .failed
            } catch {
                if Task.isCancelled || mainDeviceID != target { return .changedDevice }
                return .failed
            }
        }
        if activeTransport == .mobileData {
            guard let utility = permissionUtilityTransport ?? mobileData,
                utility.supportsGatewayUtilities, status?.phoneAdbPaired == true,
                sessionRole == .owner, allows(.files)
            else { return .failed }
            let token = generation
            do {
                try Task.checkCancellation()
                let result = try await utility.requestGatewayUtility(.filePicker, deviceID: target)
                try Task.checkCancellation()
                guard token == generation, mainDeviceID == target, status?.deviceID == target,
                    sessionRole == .owner, allows(.files),
                    status?.phoneAdbPaired == true, utility.supportsGatewayUtilities
                else { return .changedDevice }
                return result.requested ? .opened : .failed
            } catch {
                if Task.isCancelled || token != generation || mainDeviceID != target {
                    return .changedDevice
                }
                if case ProductError.changedDevice = error { return .changedDevice }
                return .failed
            }
        }
        guard let snapshot = connection.adbSnapshot else { return .localConnectionRequired }
        let token = generation
        do {
            let adb = ADBClient(executableURL: snapshot.executableURL, runner: runner)
            let identity: ProductStatus = try await adb.product(
                ProductRequest(action: "status", target: target), serial: snapshot.device.serial)
            guard !Task.isCancelled, token == generation, identity.deviceID == target,
                mainDeviceID == target, status?.deviceID == target, activeTransport == .local,
                connection.adbSnapshot?.device.serial == snapshot.device.serial
            else { return .changedDevice }
            if identity.policy["files"] != true {
                localStatus = identity
                publishStatus(identity)
                return .failed
            }
            guard allows(.files) else { return .failed }
            _ = try await adb.requestOutboundFileSelection(serial: snapshot.device.serial)
            guard !Task.isCancelled, token == generation, mainDeviceID == target, activeTransport == .local,
                allows(.files), connection.adbSnapshot?.device.serial == snapshot.device.serial
            else { return .changedDevice }
            return .opened
        } catch { return .failed }
    }

    private func updatePhoneFilePickerAvailability(policy: ProductPolicy? = nil) {
        updateADBFeatureStates(policy: policy)
        let policy = policy ?? preferences.policy
        let next: PhoneFilePickerAvailability
        if sessionRole != .owner || !policy.connectionPermitted || phase != .connected || status == nil
            || status?.deviceID != mainDeviceID
        {
            next = .unavailable(.notConnected)
        } else if !policy.permits(.files) || status?.policy["files"] != true {
            next = .unavailable(.filesDisabled)
        } else if case .nativeLAN(let route) = screenRoute {
            next =
                nativeEndpoint?.routeID == route && nativeEndpoint?.status.phoneAdbPaired == true
                ? .available : .unavailable(.unverifiedLocalRoute)
        } else if activeTransport == .mobileData {
            let utility = permissionUtilityTransport ?? mobileData
            next =
                utility?.supportsGatewayUtilities == true && status?.phoneAdbPaired == true
                ? .available : .unavailable(.gatewayUnavailable)
        } else if let snapshot = connection.adbSnapshot, localStatus?.deviceID == mainDeviceID,
            localStatusSerial == snapshot.device.serial, connection.isMainLocalDevice(snapshot.device)
        {
            next = .available
        } else {
            next = .unavailable(.unverifiedLocalRoute)
        }
        if phoneFilePickerAvailability != next { phoneFilePickerAvailability = next }
    }

    var sensitiveNotificationRoute: String? {
        guard let target = mainDeviceID, connection.currentMainDeviceID == target, !connection.devicesAreStale else {
            return nil
        }
        return connection.adbSnapshot?.device.serial
    }

    func sensitiveNotificationAccess(allow: Bool = false) async throws -> SensitiveNotificationAccess {
        try await phoneAccess(allow: allow) { adb, serial in
            if allow { return try await adb.allowSensitiveNotifications(serial: serial) }
            return try await adb.sensitiveNotificationAccess(serial: serial)
        }
    }

    func reconnectNotificationListener() async throws -> SensitiveNotificationAccess {
        try await phoneAccess(allow: true) { adb, serial in
            try await adb.reconnectNotificationListener(serial: serial)
            return .allowed
        }
    }

    func allowHiddenChats() async throws -> SensitiveNotificationAccess {
        try await phoneAccess(allow: true) { try await $0.allowRestrictedMessages(serial: $1) }
    }

    func allowMessageReads() async throws -> SensitiveNotificationAccess {
        try await phoneAccess(allow: true) { try await $0.allowMessageReads(serial: $1) }
    }

    private func phoneAccess(
        allow: Bool,
        _ request: (ADBClient, String) async throws -> SensitiveNotificationAccess
    ) async throws -> SensitiveNotificationAccess {
        if allow, !preferences.isAuthority { throw ProductError.remote("permission") }
        guard let target = mainDeviceID, sensitiveNotificationRoute != nil, let snapshot = connection.adbSnapshot else {
            return .unavailable
        }
        let adb = ADBClient(executableURL: snapshot.executableURL, runner: runner)
        let access = try await request(adb, snapshot.device.serial)
        guard mainDeviceID == target, connection.adbSnapshot?.device.serial == snapshot.device.serial else {
            throw ProductError.changedDevice
        }
        return access
    }

    func adbAvailability(for feature: ADBDependentFeature, policy: ProductPolicy? = nil) -> ADBFeatureAvailability {
        let policy = policy ?? preferences.policy
        let required: ProductFeature = feature == .backgroundClipboard ? .clipboard : .screen
        let saved = mainDeviceID.flatMap { connection.adbRecovery.record(deviceID: $0) }
        let conflict: Bool
        switch connection.adbServerFailure {
        case .serverConflict, .verificationTimeout: conflict = true
        default: conflict = false
        }
        return .evaluate(
            feature: feature, connected: isConnected,
            enabled: policy.permits(required) && status?.policy[required.rawValue] == true,
            macRoute: !connection.devicesAreStale && connection.adbSnapshot != nil,
            phoneReady: status?.phoneAdbReady == true,
            trusted: connection.usesForeignADB ? !connection.waitingForUSBApproval : saved?.macKeyTrusted == true,
            wirelessEnabled: status?.wirelessDebuggingEnabled, serverConflict: conflict,
            usbMissing: connection.usbUnavailableToADB, canRequestEnable: status?.phoneAdbCanUserEnable == true,
            foreignServer: connection.usesForeignADB,
            pausedForApp: status?.debuggingBlocked == PhoneConnectionDebugging.appInUse)
    }
    private func updateADBFeatureStates(policy: ProductPolicy? = nil) {
        let next = Dictionary(
            uniqueKeysWithValues: ADBDependentFeature.allCases.map { ($0, adbAvailability(for: $0, policy: policy)) })
        if adbFeatureStates != next { adbFeatureStates = next }
        let current = policy ?? preferences.policy
        clipboardDetection =
            isConnected && current.connectionPermitted && current.permitsAutomaticClipboard(.phoneToMac)
            ? ClipboardDetection.pending(status, hasADB: clipboardStartRoute != nil) : nil
    }
    var canEnablePhoneFeaturesForSetup: Bool {
        sessionRole == .owner && isConnected && status?.phoneFeatureEnableSupported == true
            && status?.isPrimaryMac != false
    }

    func turnOnPhoneScreen() async -> PhoneControlNeed? {
        guard isConnected, let device = mainDeviceID, !allows(.screen) else { return nil }
        if !preferences.policy.permits(.screen) { preferences.set(.screen, enabled: true) }
        if !allows(.screen), canEnablePhoneFeaturesForSetup {
            _ = try? await requestPhoneFeatureEnable(.screen, deviceID: device)
        }
        guard isConnected, mainDeviceID == device, !allows(.screen) else { return nil }
        return .screenFeatureOff(macOn: preferences.policy.permits(.screen), canEnablePhone: false)
    }

    func requestPhoneFeaturesEnable(
        deviceID: String, except: Set<ProductFeature> = [],
        authorized: @MainActor () -> Bool
    ) async throws -> Set<ProductFeature> {
        let epoch = generation
        var failed: Set<ProductFeature> = []
        let features = ProductFeature.allCases.filter { !except.contains($0) }
        for feature in features where status?.policy[feature.rawValue] != true && status?.isPrimaryMac != false {
            guard authorized(), generation == epoch else { throw ProductError.changedDevice }
            do { try await writePhoneFeatureEnable(feature, deviceID: deviceID) } catch { failed.insert(feature) }
        }
        guard authorized(), generation == epoch else { throw ProductError.changedDevice }
        try await refreshPhoneFeaturesForSetup(deviceID: deviceID, failedFeatures: failed)
        return Set(features.filter { status?.policy[$0.rawValue] == false })
    }

    func refreshPhoneFeaturesForSetup(deviceID: String, failedFeatures: Set<ProductFeature> = []) async throws {
        let epoch = generation
        guard mainDeviceID == deviceID, isConnected else { throw ProductError.changedDevice }
        let fresh = await refreshStatus(force: true, waitForFreshStatus: true)
        try Task.checkCancellation()
        guard generation == epoch, mainDeviceID == deviceID, isConnected else { throw ProductError.changedDevice }
        guard fresh else { throw PhoneFeatureSetupError.statusUnavailable(failedFeatures: failedFeatures) }
    }

    @discardableResult func requestPhoneFeatureEnable(_ feature: ProductFeature, deviceID: String) async throws
        -> PhoneFeatureEnableReceipt
    {
        let epoch = generation
        let reply = try await writePhoneFeatureEnable(feature, deviceID: deviceID)
        try await refreshPhoneFeaturesForSetup(deviceID: deviceID)
        try Task.checkCancellation()
        guard generation == epoch, mainDeviceID == deviceID, isConnected else { throw ProductError.changedDevice }
        return reply
    }
    @discardableResult private func writePhoneFeatureEnable(_ feature: ProductFeature, deviceID: String) async throws
        -> PhoneFeatureEnableReceipt
    {
        guard mainDeviceID == deviceID, status?.deviceID == deviceID, isConnected else {
            throw ProductError.changedDevice
        }
        guard canEnablePhoneFeaturesForSetup else { throw V2Error.updatePhone }
        guard preferences.policy.permits(feature) else { throw ProductError.remote("disabled") }
        let epoch = generation
        let reply: PhoneFeatureEnableReceipt = try await request(
            "phoneFeatureEnable",
            parameters: ["feature": feature.rawValue, "userInitiated": "true"], target: deviceID,
            requestID: UUID().uuidString.lowercased())
        guard generation == epoch, mainDeviceID == deviceID, isConnected else { throw ProductError.changedDevice }
        guard preferences.policy.permits(feature) else { throw ProductPolicyRevoked() }
        guard reply.feature == feature else { throw ProductError.invalidFile }
        guard reply.enabled else { throw ProductError.remote("permission") }
        return reply
    }

    var helperStatusReceived: ((String, String) -> Void)?
    private func observeHelperStatus(_ status: ProductStatus) {
        guard status.deviceID == mainDeviceID, let installation = status.helperInstallationID else { return }
        helperStatusReceived?(installation, status.deviceID)
    }
    var helperAvailable: Bool {
        session?.ready == true && session?.channel.negotiatedCapabilities.contains(HelperWire.capability) == true
    }
    var doppPhoneRoute: DoppPhoneRoute? {
        guard let session, session.ready, session.channel.negotiatedCapabilities.contains(DoppPhoneContract.capability),
            let device = mainDeviceID
        else { return nil }
        return DoppPhoneRoute(key: session.owner, version: status?.appVersionCode) { [weak self] message in
            let reply = try await session.request(
                ProductRequest(
                    action: DoppPhoneContract.action,
                    parameters: ["payload": try message.payload()], target: device), timeout: 8)
            guard self?.mainDeviceID == device else { throw ProductError.changedDevice }
            return try reply.decode(DoppPhoneContract.Reply.self)
        }
    }
    var helperMinor: Int {
        session?.channel.negotiatedCapabilities.contains(HelperWire.judgeCapability) == true
            ? 3
            : (session?.channel.negotiatedCapabilities.contains(HelperWire.authorityCapability) == true
                ? 2 : (session?.channel.negotiatedCapabilities.contains(HelperWire.minorCapability) == true ? 1 : 0))
    }
    func helperRequest(_ request: HelperWireRequest) async throws -> HelperWireReply {
        guard helperAvailable, let session, let device = mainDeviceID else { throw HelperError.unavailable }
        let result = try await session.request(
            ProductRequest(
                action: HelperWire.action(request.value["kind"].string ?? ""),
                parameters: ["payload": try request.value.text()], target: device),
            timeout: HelperWire.productRequestTimeout)
        guard mainDeviceID == device else { throw HelperError.wrongPeer }
        return try result.decode(HelperWireReply.self)
    }
    func helperKeyOffer(_ payload: String, target: String) async throws -> ProductReply {
        guard helperAvailable, let session, session.ready, mainDeviceID == target,
            session.channel.negotiatedCapabilities.contains("helperSyncV1")
        else { throw HelperError.unavailable }
        let reply = try await session.request(
            ProductRequest(action: "helperKeyOffer", parameters: ["payload": payload], target: target), timeout: 5)
        guard session.ready, mainDeviceID == target else { throw HelperError.wrongPeer }
        return reply
    }
    func helperTelemetryChanged() async {
        guard let session, session.ready, let device = mainDeviceID else { return }
        if let reply = try? await session.request(
            ProductRequest(
                action: "status", parameters: MacPeerStatus.parameters(authenticatedV2: true), target: device),
            timeout: 5),
            session.ready, let status = try? reply.decode(ProductStatus.self)
        {
            observeHelperStatus(status)
        }
    }
    var supportsFullDebuggingControl: Bool {
        session?.channel.negotiatedCapabilities.contains(PhoneConnectionDebugging.capability) == true
    }
    var supportsUSBDebuggingControl: Bool? { supportsFullDebuggingControl ? debuggingState?.usbAlone : false }
    private var debuggingADBRoute: ADBConnectionSnapshot? {
        guard isConnected,
            let device = connection.devices.filter({ $0.isReady && connection.isMainLocalDevice($0) })
                .sorted(by: { ($0.transport == .usb ? 0 : 1) < ($1.transport == .usb ? 0 : 1) }).first
        else { return nil }
        return connection.pairingSnapshot(serial: device.serial)
    }
    var canControlWirelessDebugging: Bool {
        sessionRole == .owner && isConnected && status?.isPrimaryMac != false
            && (supportsFullDebuggingControl || debuggingADBRoute != nil
                || (status?.phoneAdbCanUserEnable == true && status?.phoneAdbPaired == true && allows(.screen)))
    }
    private func readPhoneDebugging(device: String) async throws -> PhoneConnectionDebugging.State {
        guard isConnected, mainDeviceID == device else { throw ProductError.notConnected }
        if supportsFullDebuggingControl, let context = session {
            return try await context.request(
                ProductRequest(action: PhoneConnectionDebugging.stateAction, target: device), timeout: 2
            )
            .decode(PhoneConnectionDebugging.State.self)
        }
        if let route = debuggingADBRoute {
            let result = try await runner.run(
                executableURL: route.executableURL,
                arguments: [
                    "-s", route.device.serial, "shell",
                    "settings get global adb_enabled; settings get global adb_wifi_enabled",
                ])
            guard result.exitCode == 0 else { throw ProductError.notConnected }
            return try PhoneConnectionDebugging.State.adbOutput(result.standardOutput)
        }
        return .init(
            usbEnabled: nil, wirelessEnabled: status?.wirelessDebuggingEnabled,
            settingsPermission: status?.phoneAdbCanUserEnable, blocked: status?.debuggingBlocked)
    }
    private var debuggingRevision = UUID()
    @discardableResult func refreshPhoneDebugging() async -> Bool {
        guard !debuggingBusy, let device = mainDeviceID, isConnected, status?.isPrimaryMac != false else {
            return false
        }
        let epoch = identityEpoch
        let revision = debuggingRevision
        guard let value = try? await readPhoneDebugging(device: device), identityEpoch == epoch,
            mainDeviceID == device, revision == debuggingRevision
        else { return false }
        debuggingState = value
        debuggingFailure = nil
        return true
    }
    func setPhoneDebugging(_ enabled: Bool, scope: PhoneConnectionDebugging.Scope) async {
        guard sessionRole == .owner, !debuggingBusy, let device = mainDeviceID, isConnected,
            status?.isPrimaryMac != false
        else { return }
        debuggingRevision = UUID()
        debuggingBusy = true
        debuggingFailure = nil
        let intent = connectionIntentToken
        let epoch = identityEpoch
        let endsItsOwnRoute =
            !enabled
            && paths?.current.map {
                $0.kind == .wirelessADB && scope != .usb || $0.kind == .usb && scope != .wireless
            } == true
        defer { debuggingBusy = false }
        func current() throws {
            guard !Task.isCancelled, mainDeviceID == device, identityEpoch == epoch, connectionIntentToken == intent,
                !stopped, preferences.policy.connectionPermitted
            else { throw CancellationError() }
        }
        do {
            try current()
            var accepted = true
            if supportsFullDebuggingControl, let context = session {
                guard scope != .usb || supportsUSBDebuggingControl == true else {
                    throw ConnectionEngineError.phoneUpdateRequired
                }
                do {
                    accepted = try await context.request(
                        ProductRequest(
                            action: PhoneConnectionDebugging.action,
                            parameters: PhoneConnectionDebugging.parameters(enabled: enabled, scope: scope),
                            target: device), timeout: 2
                    ).ok
                } catch {
                    guard endsItsOwnRoute, ConnectionFailure.classify(error) == .transport else { throw error }
                    accepted = false
                }
            } else {
                guard scope == .wireless else { throw ConnectionEngineError.phoneUpdateRequired }
                if let route = debuggingADBRoute {
                    let result = try await runner.run(
                        executableURL: route.executableURL,
                        arguments: [
                            "-s", route.device.serial, "shell", "settings", "put", "global", "adb_wifi_enabled",
                            enabled ? "1" : "0",
                        ])
                    let failure = CommandRunnerError.commandFailed(
                        executable: "adb", exitCode: result.exitCode, message: result.combinedOutput)
                    guard result.exitCode == 0 || endsItsOwnRoute && !SensitiveCodesAccess.isRefusal(failure) else {
                        throw ProductError.notConnected
                    }
                } else if enabled {
                    let reply: PhoneADBUserEnable.Reply = try await request(
                        PhoneADBUserEnable.action,
                        parameters: PhoneADBUserEnable.parameters(for: .mirroring), feature: .screen, target: device)
                    guard reply.wirelessEnabled else {
                        throw PhoneADBUserEnable.Failure.blocked(reply.reason ?? "unavailable")
                    }
                    try current()
                    debuggingState = .init(
                        usbEnabled: nil, wirelessEnabled: true, settingsPermission: status?.phoneAdbCanUserEnable)
                    connection.wirelessServicesChanged()
                    await refresh(force: true)
                    return
                } else {
                    throw ConnectionEngineError.phoneUpdateRequired
                }
            }
            try current()
            let deadline = ContinuousClock.now + .seconds(6)
            while true {
                try current()
                if endsItsOwnRoute, !isConnected {
                    debuggingState = nil
                    return
                }
                guard ContinuousClock.now < deadline else { throw ProductError.remote("unavailable") }
                if let value = try? await readPhoneDebugging(device: device) {
                    try current()
                    debuggingState = value
                    if value.matches(enabled, scope: scope) {
                        connection.wirelessServicesChanged()
                        return
                    }
                    if supportsFullDebuggingControl, let refusal = value.refusal {
                        debuggingFailure = refusal
                        return
                    }
                    guard accepted else { throw ProductError.remote("unavailable") }
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        } catch is CancellationError {} catch {
            if identityEpoch == epoch, connectionIntentToken == intent {
                if endsItsOwnRoute, !isConnected, case CommandRunnerError.timeout = error {
                    debuggingState = nil
                    return
                }
                debuggingFailure =
                    error as? ConnectionEngineError == .phoneUpdateRequired
                    ? L10n.render("폰 앱 업데이트가 필요해요") : L10n.render("디버깅 변경을 확인하지 못했어요. 다시 시도해 주세요.")
            }
        }
    }

    func wirelessAdbRestoreConsent(deviceID: String) async throws -> PhoneWirelessAdbRestoreConsent.State {
        try await wirelessAdbRestoreConsent(deviceID: deviceID, allowed: nil)
    }
    func setWirelessAdbRestoreConsent(_ allowed: Bool, deviceID: String) async throws
        -> PhoneWirelessAdbRestoreConsent.State
    {
        try await wirelessAdbRestoreConsent(deviceID: deviceID, allowed: allowed)
    }
    private func wirelessAdbRestoreConsent(deviceID: String, allowed: Bool?) async throws
        -> PhoneWirelessAdbRestoreConsent.State
    {
        guard mainDeviceID == deviceID, isConnected, sessionRole == .owner, let currentSession = session else {
            throw ProductError.changedDevice
        }
        let token = generation
        let pairing = currentSession.credentials.pairingID
        let reply: PhoneWirelessAdbRestoreConsent.State = try await request(
            allowed == nil ? PhoneWirelessAdbRestoreConsent.stateAction : PhoneWirelessAdbRestoreConsent.setAction,
            parameters: allowed.map { PhoneWirelessAdbRestoreConsent.parameters(allowed: $0) } ?? [:], target: deviceID)
        guard generation == token, mainDeviceID == deviceID, isConnected, session === currentSession else {
            throw ProductError.changedDevice
        }
        guard reply.pairingID == pairing, allowed == nil || reply.allowed == allowed else {
            throw ProductError.invalidFile
        }
        return reply
    }

    func requestADBForScreenCover(deviceID: String) async throws {
        try await requestADB(for: .screenCover, deviceID: deviceID)
    }
    func requestADBForMirroring(deviceID: String) async throws {
        let epoch = generation
        mirrorADBEnableFailure = nil
        let enabling = mirrorADBAvailability == .unavailable(.wirelessDebuggingOff, .requestEnable)
        do {
            try await requestADB(for: .mirroring, deviceID: deviceID)
            if enabling {
                _ = await ADBRouteReadinessWaiter.wait(
                    $adbFeatureStates.map { $0[.legacyMirroring] == .available }.eraseToAnyPublisher())
                try Task.checkCancellation()
                guard generation == epoch, mainDeviceID == deviceID, isConnected else {
                    throw ProductError.changedDevice
                }
            }
        } catch {
            if !(error is CancellationError), generation == epoch, mainDeviceID == deviceID {
                mirrorADBEnableFailure = (error as? PhoneADBUserEnable.Failure)?.knownReason ?? .unavailable
            }
            throw error
        }
    }
    var canPreparePhoneScreenNow: Bool {
        status?.wirelessDebuggingEnabled == true && status?.phoneAdbReady == false
            && status?.phoneAdbCanUserEnable == true
    }
    func preparePhoneScreenNow(deviceID: String) async {
        guard mainDeviceID == deviceID, status?.deviceID == deviceID, isConnected, sessionRole == .owner,
            allows(.screen),
            canPreparePhoneScreenNow
        else { return }
        let _: PhoneADBUserEnable.Reply? = try? await request(
            PhoneADBUserEnable.action,
            parameters: PhoneADBUserEnable.parameters(for: .mirroring), feature: .screen, target: deviceID)
    }
    private func requestADB(for feature: PhoneADBUserEnable.Feature, deviceID: String) async throws {
        guard mainDeviceID == deviceID, status?.deviceID == deviceID, isConnected,
            sessionRole == .owner, allows(.screen)
        else { throw ProductError.changedDevice }
        guard
            adbAvailability(for: feature == .mirroring ? .legacyMirroring : .screenCover)
                == .unavailable(.wirelessDebuggingOff, .requestEnable)
        else { return }
        let token = generation
        let reply: PhoneADBUserEnable.Reply = try await request(
            PhoneADBUserEnable.action,
            parameters: PhoneADBUserEnable.parameters(for: feature), feature: .screen, target: deviceID)
        guard generation == token, mainDeviceID == deviceID, isConnected else { throw ProductError.changedDevice }
        guard reply.wirelessEnabled else { throw PhoneADBUserEnable.Failure.blocked(reply.reason ?? "unavailable") }
        connection.wirelessServicesChanged()
        await refresh(force: true)
    }

    func openPhonePermissionSettings(_ permission: PhonePermission) async -> PermissionRepairResult {
        let token = generation
        let snapshot = await requestPhonePermission(permission.requestCategory)
        guard token == generation else { return .changedDevice }
        return snapshot?.status == .pending
            ? .requested(permission, noticed: phoneShowsRequestNotice) : .phoneSteps(permission)
    }
    func permissionRequestSelectionLease(_ owner: PermissionRequestOwner) -> PermissionRequestInbox.LocalLease? {
        guard owner.deviceID == mainDeviceID, isConnected, sessionRole == .owner else { return nil }
        let epoch = generation
        return { [weak self] in
            guard let self else { return false }
            return self.generation == epoch && self.mainDeviceID == owner.deviceID && self.isConnected
                && !self.stopped && self.preferences.policy.connectionPermitted
        }
    }
    @discardableResult func requestPhonePermission(_ category: PermissionRequestCategory) async
        -> PermissionRequestSnapshot?
    {
        guard category.isPhone else { return nil }
        let intent = phonePermissionRequests.intent
        let token = generation
        let target = mainDeviceID ?? ""
        do {
            guard sessionRole == .owner, isConnected, status?.deviceID == target, !target.isEmpty,
                preferences.policy.connectionPermitted, !stopped
            else { throw ProductError.notConnected }
            guard let context = session else { throw ProductError.notConnected }
            let transport = try context.permissionRequestTransport()
            guard intent == phonePermissionRequests.intent, token == generation, target == mainDeviceID,
                transport.owner.deviceID == target,
                !Task.isCancelled
            else { throw ProductError.changedDevice }
            return await phonePermissionRequests.request(category, transport: transport) { [weak self] in
                guard let self else { return false }
                return self.generation == token && self.mainDeviceID == target
                    && self.isConnected && !self.stopped && self.preferences.policy.connectionPermitted
            }
        } catch {
            guard intent == phonePermissionRequests.intent, token == generation else { return nil }
            let result: PermissionRequestStatus =
                switch error {
                case V2Error.capabilityRequired, V2Error.updatePhone: .unsupported
                default: .cancelled
                }
            phonePermissionRequests.unavailable(category, deviceID: target, status: result)
            return phonePermissionRequests.current(for: category)?.snapshot
        }
    }

    func report(_ error: Error) {
        if !(error is CancellationError) {
            if let issue = error as? ConnectionEngineError { connectionIssue = issue }
            publishProblem(human(error))
            diagnostics.recordFailure(error, connectionStage: .request)
        }
    }
    func complete(action: String) {
        guard problemAction == action else { return }
        problemAction = nil
        publishProblem(nil)
    }
    func acknowledgeProblem() {
        guard isConnected else { return }
        problemAction = nil
        publishProblem(nil)
    }
    func report(_ error: Error, action: String) {
        if !(error is CancellationError) {
            if let issue = error as? ConnectionEngineError { connectionIssue = issue }
            if action != "status" {
                problemAction = action
                problem = human(error)
            } else {
                publishProblem(human(error))
            }
            diagnostics.recordFailure(error, connectionStage: .request)
        }
    }
    func applyMobileStatus(_ next: ProductStatus?) {
        guard
            next == nil
                || (!stopped && preferences.policy.connectionPermitted && !phoneHeld && next?.deviceID == mainDeviceID)
        else { return }
        if let next {
            publishStatus(next)
            if next.connected {
                connectionIssue = nil
                publishProblem(nil)
            }
        }
        publishCurrentPath()
    }
    func prepareLocalScreen(options: ScrcpyOptions, failure: @escaping @MainActor () -> Void) async throws
        -> (ScreenStreamSession, ScreenStreamSession.Launch)
    {
        guard allows(.screen), let device = mainDeviceID else { throw GatewayError.closed }
        guard let context = session else { throw GatewayError.closed }
        let gateway = try context.gatewayConnection()
        let session = ScreenStreamSession(
            gateway: gateway, phoneVersion: status?.appVersionCode,
            initialDisplayState: { [weak self] in
                if let interactive = self?.status?.isInteractive {
                    return interactive ? .on : .off
                }
                let result: GatewayUtilityResult? = try await self?.request(
                    GatewayUtility.displayState.rawValue, feature: .screen, target: device)
                return result?.state
            }, onFailure: failure)
        session.restoreHelper = { [weak self] in
            try await self?.mobileData?.restoreScreenHelper(deviceID: device) ?? false
        }
        let clipboardEpoch = identityEpoch
        session.writeLargeClipboard = { [weak self] clipboard in
            guard let self, self.mainDeviceID == device, self.identityEpoch == clipboardEpoch else {
                throw ProductError.changedDevice
            }
            let result = try await ClipboardTextDelivery.send(
                clipboard.text, revision: Int64(max(0, NSPasteboard.relay.changeCount)),
                observedAt: Date(), service: self, device: device, feature: clipboard.paste ? .screen : .clipboard)
            guard result.confirmedApplied else {
                throw GatewayError.rejected(result.phoneRejectionReason ?? .unavailable)
            }
        }
        session.onControlFailure = { [weak self] error in self?.report(error, action: "clipboardSet") }

        do {
            let launch = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await session.startGateway(
                    options: options, localOnly: context.credentials.device.configuration.localOnly)
            } onCancel: {
                Task { @MainActor in session.stop() }
            }
            return (session, launch)
        } catch {
            session.stop()
            throw error
        }
    }
    private func nativeChanged(_ endpoint: NativeLANController.Endpoint?) {
        nativePhoneResumeAllowed = nativeLAN.heldResumeAllowed
        if let device = mainDeviceID, let allowed = nativePhoneResumeAllowed {
            resumePermissionByDevice[device] = allowed
        }
        if let endpoint, endpoint.deviceID == mainDeviceID {
            if endpoint.session.context.ready {
                endpoint.session.context.gateway.guardReleaseReason = endpoint.status.screenGuard?.lastReleaseReason
                observeHelperStatus(endpoint.status)
            }
            publishStatus(endpoint.status)
        }
        publishCurrentPath()
        resumePhoneForPendingUserRequest()
        sendPendingConnectionDebugEnable()
    }
    private func publishStatus(_ value: ProductStatus?) {
        AutomaticReadExecution.publish { publishStatusOutsideRequest(value) }
    }
    private func publishStatusOutsideRequest(_ value: ProductStatus?) {
        guard !stopped || value == nil else { return }
        if value?.connected != true || value?.deviceID != status?.deviceID {
            readPermissions = ProductReadPermissions()
        } else if value?.subscriptionsSourceEpoch != status?.subscriptionsSourceEpoch
            || value?.subscriptionsRevision != status?.subscriptionsRevision
        {
            readPermissions.subscriptions = nil
        }
        if let value, value.deviceID == mainDeviceID {
            lastPhoneResponseAt = now()
            hotspotRoute.observe(value.phoneHotspotAddresses, gateways: hotspotGateways, inspect: hotspotLink)
            onPhoneHotspot = hotspotRoute.onPhoneHotspot
            applyCarrierPolicy(preferences.policy)
            resumePermissionByDevice[value.deviceID] = value.allowMacResume
            debuggingState = .init(
                usbEnabled: value.usbDebuggingEnabled ?? debuggingState?.usbEnabled,
                wirelessEnabled: value.wirelessDebuggingEnabled, settingsPermission: value.phoneAdbCanUserEnable,
                blocked: value.debuggingBlocked, usbAlone: debuggingState?.usbAlone)
            connection.observePhoneAuthorization(value.phoneAdbPaired, deviceID: value.deviceID)
            connection.observeLocalEndpoint(value.localADBEndpoint, deviceID: value.deviceID)
            nativeLAN.observePhoneAddresses(value.localAppEndpoints, deviceID: value.deviceID)
            if let version = value.appVersionCode, version != status?.appVersionCode {
                unsupportedLocalSerials.removeAll()
            }
            nativeLAN.observePhoneVersion(value.appVersionCode, deviceID: value.deviceID)
        }
        if let value, let revision = value.presentationRevision {
            let previous = lastPhonePresentation
            lastPhonePresentation = (value.deviceID, revision)
            if let previous, previous.deviceID == value.deviceID, previous.revision != revision {
                Task { [weak self] in await self?.refreshPresentation() }
            }
        }
        if let value, let previous = status, previous != value, previous.hasSameNews(as: value) {
            _status.keep(value)
            onQuietStatus?(previous, value)
        } else if status != value {
            status = value
            updatePhoneFilePickerAvailability()
            automaticReads.readinessChanged()
        }
        updateWallpaper()
        sendPendingConnectionDebugEnable()
    }
    private func updateWallpaper() {
        guard sessionRole == .owner, !stopped, isConnected, let status, status.macWallpaper != nil,
            let context = session
        else {
            wallpaper.reset()
            return
        }
        wallpaper.update(status, sessionID: context.channel.authenticatedSessionID) {
            [weak self, weak context] request in
            guard let self, let context, self.session === context, self.isConnected, !self.stopped else {
                throw ProductError.notConnected
            }
            struct Receipt: Decodable { let accepted: Bool }
            let reply = try await context.request(request, timeout: 5)
            guard try reply.decode(Receipt.self).accepted else { throw ProductError.remote("unavailable") }
        }
    }
    private func publishPhase(_ value: ConnectionPhase) {
        if phase != value {
            if value != .connected { readPermissions = ProductReadPermissions() }
            phase = value
            updateWallpaper()
            automaticReads.readinessChanged()
            updatePhoneFilePickerAvailability()
        }
    }
    private func publishTransport(_ value: ProductConnectionMode) {
        if activeTransport != value {
            activeTransport = value
            automaticReads.readinessChanged()
            updatePhoneFilePickerAvailability()
        }
    }
    private func publishScreenRoute(_ value: ProductScreenRoute?) { if screenRoute != value { screenRoute = value } }
    private func publishProblem(_ value: String?) {
        guard problemAction == nil else { return }
        if problem != value { problem = value }
    }
    private func human(_ error: Error) -> String {
        if let known = error as? ConnectionEngineError { return known.localizedDescription }
        if let known = error as? ProductError { return known.localizedDescription }
        return L10n.render("폰에 연결하지 못했어요. 연결이나 권한이 바뀌었어요. 폰에서 앱을 연 뒤 다시 연결해 주세요.")
    }
}

@MainActor protocol ProductObservable: ObservableObject where ObjectWillChangePublisher == ObservableObjectPublisher {
    var uiPublication: ProductUIPublication { get }
}

@MainActor final class ProductUIPublication {
    let changes = PassthroughSubject<Void, Never>()
    private var pending: Task<Void, Never>?
    func schedule(_ publisher: ObservableObjectPublisher) {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self else { return }
            pending = nil
            changes.send()
            WindowSight.shared.publish(publisher)
        }
    }
}

@propertyWrapper @MainActor struct ProductPublished<Value: Equatable> {
    private var value: Value
    private let subject: CurrentValueSubject<Value, Never>
    init(wrappedValue: Value) {
        value = wrappedValue
        subject = .init(wrappedValue)
    }
    mutating func keep(_ next: Value) { value = next }
    var wrappedValue: Value {
        get { value }
        set { value = newValue }
    }
    var projectedValue: AnyPublisher<Value, Never> { subject.eraseToAnyPublisher() }
    static subscript<Owner: ProductObservable>(
        _enclosingInstance owner: Owner,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<Owner, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<Owner, Self>
    ) -> Value {
        get { owner[keyPath: storageKeyPath].value }
        set {
            guard owner[keyPath: storageKeyPath].value != newValue else { return }
            owner.uiPublication.schedule(owner.objectWillChange)
            owner[keyPath: storageKeyPath].subject.send(newValue)
            owner[keyPath: storageKeyPath].value = newValue
        }
    }
}
