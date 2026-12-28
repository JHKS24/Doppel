import AndroidRelayCore
import AppKit
import Combine
import Foundation

struct ADBEndpointFailure {
    let count: Int
    let retryAt: Date
    let attemptedAt: Date
    let unreachable: Bool
    let bridgeFirst: Bool

    init(
        previous: Self?, now: Date, initial: TimeInterval, limit: TimeInterval,
        unreachable: Bool = false, bridgeFirst: Bool = false
    ) {
        let prior = previous?.unreachable == unreachable ? previous?.count ?? 0 : 0
        count = min(prior + 1, ConnectionEnginePolicy.Discovery.maximumFailureCount)
        attemptedAt = now
        self.unreachable = unreachable
        self.bridgeFirst = bridgeFirst
        let delay = min(unreachable ? 180 : limit, (unreachable ? 6 : initial) * pow(2, Double(count - 1)))
        retryAt = now.addingTimeInterval(delay)
    }
}

struct ADBConnectionSnapshot {
    let device: AndroidDevice
    let executableURL: URL
}

struct HelperADBDeviceSnapshot: Sendable {
    let executableURL: URL?
    let device: AndroidDevice?
    let devicesAreStale: Bool
    let targetVerification: String
    let connectionGeneration: String
    let mainDeviceID: String?
    init(
        executableURL: URL?, device: AndroidDevice?, devicesAreStale: Bool,
        targetVerification: String, connectionGeneration: String = "fixture",
        mainDeviceID: String? = nil
    ) {
        self.executableURL = executableURL
        self.device = device
        self.devicesAreStale = devicesAreStale
        self.targetVerification = targetVerification
        self.connectionGeneration = connectionGeneration
        self.mainDeviceID = mainDeviceID
    }
}

@MainActor
final class ConnectionController: ObservableObject {
    @Published private(set) var tools = ToolDiscovery.snapshot()
    @Published private(set) var devices: [AndroidDevice] = []
    @Published private(set) var devicesAreStale = false
    @Published private(set) var adbServerFailure: ADBServerStartupGate.Failure?
    @Published private(set) var usesForeignADB = false
    var waitingForUSBApproval: Bool {
        devices.contains { $0.transport != .network && $0.authorization == .unauthorized }
    }
    @Published private(set) var unsupportedADBNetwork = false
    @Published private(set) var localNetworkProblem: String?
    let adbRecovery: ADBRecoveryStore
    private let adbWatcher = ADBServiceWatcher()
    var usbUnavailableToADB: Bool {
        let known = (mainSerials ?? []).union(
            mainDeviceID.flatMap { adbRecovery.record(deviceID: $0)?.serial }.map { [$0] } ?? [])
        let listed = Set(devices.filter { $0.transport == .usb }.map(\.serial))
        return !usbMonitor.adbSerials.intersection(known).subtracting(listed).isEmpty
    }
    private var missingDevices: [String: Date] = [:]
    private var deviceLossTask: Task<Void, Never>?
    private var savedEndpointCursor = 0
    private var endpointFailures: [String: ADBEndpointFailure] = [:]
    private var wirelessGeneration = UUID()
    private var announcedServices = Set<String>()
    private var retryCandidates = Set<String>()
    private var deviceLoadTask: Task<Void, Never>?
    @Published var selectedDeviceID: String?
    @Published var endpointInput: String {
        didSet { defaults.set(endpointInput, forKey: Self.endpointKey) }
    }
    @Published var autoReconnectEnabled: Bool {
        didSet {
            defaults.set(autoReconnectEnabled, forKey: Self.autoReconnectKey)
            if autoReconnectEnabled { requestConnectionCheck() }
        }
    }
    var helperPolicyTransitionPending: Bool {
        reconnectTask != nil || reconnecting || connectionCheckPending || deviceRefreshTask != nil
            || deviceRefreshPending || !usbRecoveryTasks.isEmpty
    }
    func helperAwaitPolicyResources() async {
        let retirement = localBridgeRetirement
        let usb = usbRecoveryTasks.values.map(\.task)
        await retirement?.value
        for task in usb { await task.value }
    }

    private let activity: ActivityCenter
    private let runner: any CommandRunning
    private let defaults: UserDefaults
    private var deviceFallbackTask: Task<Void, Never>?
    private var wirelessProofTask: Task<Void, Never>?
    private var listFailure: String?
    private var deviceFallbackAttempts = 0
    private var deviceRefreshTask: Task<Void, Never>?
    private var usbRecoveryTasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var usbRetryTask: Task<Void, Never>?
    private let verificationNow: @MainActor () -> TimeInterval
    private var rejectedUSB = Set<String>()
    private var usbProbes: [String: (next: TimeInterval, failures: Int)] = [:]
    private var usbRetryDeadline: TimeInterval?
    var onLocalRoutesChanged: (() -> Void)?
    var hasUsableUSBRoute: () -> Bool = { false }
    private var reconnectTask: Task<Void, Never>?
    private var reconnectTaskID = UUID()
    private var endpointRetryTask: Task<Void, Never>?
    private var connectionCheckPending = false
    private var deviceRefreshPending = false
    private var monitoring = false
    private let usbMonitor: any USBDeviceObserving
    private let deviceTrackerFactory: ((URL) -> ADBDeviceTracker)?
    private var deviceWatchTask: Task<Void, Never>?
    private var deviceTracker: ADBDeviceTracker?
    private var terminationObservation: AnyCancellable?
    private var stopped = false
    private var localBridgeRetirement: Task<Void, Never>?
    private var mainSerials: Set<String>?
    private var verifiedUSBSerials = Set<String>()
    private var verifiedBonjourRoutes: [String: String] = [:]
    private var verifiedBonjourEndpoints: [String: NetworkEndpoint] = [:]
    private func verifiedNetworkEndpoint(_ serial: String) -> NetworkEndpoint? {
        if let bridge = localBridges[serial] { return bridge.upstream }
        if serial.hasSuffix("._adb-tls-connect._tcp") { return verifiedBonjourEndpoints[serial] }
        return NetworkEndpoint.parse(serial)
    }
    private func rememberBonjourRoute(_ serial: String, service: String, endpoint: NetworkEndpoint?) {
        verifiedBonjourRoutes[serial] = service
        if let endpoint {
            verifiedBonjourRoutes[service] = service
            verifiedBonjourEndpoints[service] = endpoint
        }
    }
    private func authenticatedBonjourService(
        _ serial: String, service: String,
        discovery: [ADBDiscoveredService]?
    ) -> ADBDiscoveredService? {
        let matches = discovery?.filter { $0.name == service && $0.type == "_adb-tls-connect._tcp" } ?? []
        if serial == service { return matches.count == 1 ? matches[0] : nil }
        return matches.first { $0.endpoint.description == serial }
    }
    private var verifiedPairedEndpoints = Set<String>()
    private var temporarySerial: String?
    private let temporaryEndpoints = TemporaryADBEndpointOwner()
    private var temporaryEndpointLease: TemporaryADBEndpointLease?
    var onVerifiedWirelessRoute: ((String, String) async throws -> Void)?
    var onVerifiedUSBRoute: ((String, String) async throws -> Void)?
    var onVerifiedUSBRouteLost: ((String) -> Void)?
    var onWirelessSetupCompleted: ((String) async throws -> Void)?
    private var mainDeviceID: String?
    private(set) var phoneAuthorizationRequired = false
    var currentMainDeviceID: String? { mainDeviceID }
    func helperBonjourServices() async throws -> [ADBDiscoveredService] {
        guard let discovery = runner.adbServiceDiscovery else { throw HelperError.unavailable }
        return await discovery.services()
    }
    private var wirelessPort: UInt16 = ConnectionEnginePolicy.Discovery.wirelessPort
    private var wirelessBootstrapEnabled = false
    @Published private(set) var legacyTCPIPAllowed = false
    var localTransportWarning: String? {
        guard selectedDevice?.transport == .network,
            selectedDevice?.serial.hasSuffix("._adb-tls-connect._tcp") != true,
            selectedDevice.map({ !isVerifiedTLSRoute($0.serial) }) == true
        else { return nil }
        return L10n.render("기존 Wi-Fi ADB는 화면 영상을 암호화하지 않아요. 폰 데이터는 보안 세션으로 보호돼요.")
    }
    func setLegacyTCPIPAllowed(_ allowed: Bool) {
        guard allowed != legacyTCPIPAllowed else { return }
        legacyTCPIPAllowed = allowed
        defaults.set(allowed, forKey: "connection.allowLegacyTCPIP.v2")
        if !allowed { clearLocalBridges(legacyOnly: true) }
        normalizeSelection()
    }
    private var mainGeneration = UUID()
    private var advertisedEndpoint: NetworkEndpoint?
    private var reconnecting = false
    private var reconnectPending = false
    private var automaticRouting = false
    private var localRoutingPermitted = true
    private var connectionPermitted = true
    private var heldPhones = Set<String>()
    private var phoneHeld: Bool { mainDeviceID.map(heldPhones.contains) ?? false }
    func setPhoneHeld(_ held: Bool) {
        guard let device = mainDeviceID, held != phoneHeld else { return }
        if held { heldPhones.insert(device) } else { heldPhones.remove(device) }
        mainGeneration = UUID()
        usbRecoveryTasks.values.forEach { $0.task.cancel() }
        usbRecoveryTasks.removeAll()
        usbRetryTask?.cancel()
        usbRetryTask = nil
        endpointRetryTask?.cancel()
        endpointRetryTask = nil
        deviceFallbackTask?.cancel()
        deviceFallbackTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        connectionCheckPending = false
        if !held {
            usbProbes.removeAll()
            requestConnectionCheck()
        }
    }
    private let isOnAttachedLAN: (NetworkEndpoint) -> Bool
    private let isOnAttachedWiFi: (NetworkEndpoint) -> Bool
    private let screenRequested: () -> Bool
    private let monitorSleep: @Sendable (Duration) async throws -> Void
    private struct LocalBridge {
        let upstream: NetworkEndpoint
        let deviceID: String
        let tlsService: String?
        var knownWireless = false
        let bridge: any LocalADBBridging
    }
    private var localBridges: [String: LocalBridge] = [:]
    var localBridgeFactory: (NetworkEndpoint, @escaping @Sendable (UUID) async -> Void) -> any LocalADBBridging = {
        LocalADBTunnel(upstream: $0, onStopped: $1)
    }
    func isLocalBridge(_ serial: String) -> Bool {
        localBridges[serial]?.deviceID == mainDeviceID && mainDeviceID != nil
    }
    private func isKnownWirelessBridge(_ serial: String) -> Bool {
        isLocalBridge(serial) && localBridges[serial]?.knownWireless == true
    }
    func isVerifiedTLSRoute(_ serial: String) -> Bool {
        if let local = localBridges[serial] {
            return local.deviceID == mainDeviceID && local.tlsService != nil
                && verifiedBonjourRoutes[serial] == local.tlsService
        }
        return verifiedBonjourRoutes[serial] != nil
    }
    private func clearLocalBridges(legacyOnly: Bool = false) {
        let retired = localBridges.filter { !legacyOnly || ($0.value.tlsService == nil && !$0.value.knownWireless) }
        guard !retired.isEmpty else { return }
        let aliases = Set(retired.keys)
        let previous = retired.values.map(\.bridge)
        for alias in aliases {
            localBridges[alias] = nil
            verifiedBonjourRoutes[alias] = nil
        }
        devices.removeAll { aliases.contains($0.serial) }
        normalizeSelection()
        let earlier = localBridgeRetirement
        let adb = tool(.adb).executableURL
        let runner = runner
        localBridgeRetirement = Task {
            await earlier?.value
            for bridge in previous { await bridge.stop() }
            if let adb {
                for alias in aliases {
                    _ = try? await runner.run(executableURL: adb, arguments: ["disconnect", alias])
                }
            }
        }
    }

    func setMainDevice(
        serials: [String], deviceID: String? = nil, adbPort: UInt16 = ConnectionEnginePolicy.Discovery.wirelessPort,
        wirelessBootstrapEnabled: Bool = false
    ) {
        mainGeneration = UUID()
        reconnectTask?.cancel()
        reconnectTask = nil
        connectionCheckPending = false
        usbRecoveryTasks.values.forEach { $0.task.cancel() }
        usbRecoveryTasks.removeAll()
        usbRetryTask?.cancel()
        usbRetryTask = nil
        endpointRetryTask?.cancel()
        endpointRetryTask = nil
        endpointFailures.removeAll()
        announcedServices.removeAll()
        retryCandidates.removeAll()
        unsupportedADBNetwork = false
        savedEndpointCursor = 0
        clearLocalBridges()
        verifiedUSBSerials.removeAll()
        rejectedUSB.removeAll()
        usbProbes.removeAll()
        verifiedBonjourRoutes.removeAll()
        verifiedBonjourEndpoints.removeAll()
        verifiedPairedEndpoints.removeAll()
        mainDeviceID = deviceID
        phoneAuthorizationRequired = deviceID.map { defaults.bool(forKey: "androidRelay.phoneAdb." + $0) } ?? false
        wirelessPort = adbPort
        self.wirelessBootstrapEnabled = wirelessBootstrapEnabled
        advertisedEndpoint = nil
        mainSerials = Set(serials.filter(PairedDevice.isPersistentADBRoute))
        temporarySerial = nil
        temporaryEndpointLease = nil
        endpointInput = serials.first(where: PairedDevice.isPersistentNetworkADBRoute) ?? ""
        selectedDeviceID = nil
        normalizeSelection()
        ProductDiagnostics.shared.recordStartup(
            .localRoute,
            deviceID == nil && mainSerials?.isEmpty != false ? .mainMissing : .ready)
        requestConnectionCheck()
    }

    func updateMainRoutes(serials: [String], deviceID: String?, wirelessBootstrapEnabled: Bool = false) {
        guard deviceID == mainDeviceID else { return }
        let next = Set(serials.filter(PairedDevice.isPersistentADBRoute))
        let changed = mainSerials != next
        mainSerials = next
        verifiedUSBSerials.formIntersection(mainSerials ?? [])
        self.wirelessBootstrapEnabled = wirelessBootstrapEnabled
        normalizeSelection()
        if changed {
            endpointInput = serials.first(where: PairedDevice.isPersistentNetworkADBRoute) ?? ""
            retryCandidates.removeAll()
            onLocalRoutesChanged?()
            requestConnectionCheck()
        }
    }

    func applyTransportPolicy(_ policy: ProductPolicy) {
        let permitsLocal = policy.connectionPermitted && (policy.automaticTransport || policy.connectionMode == .local)
        guard
            automaticRouting != policy.automaticTransport || connectionPermitted != policy.connectionPermitted
                || localRoutingPermitted != permitsLocal
        else { return }
        automaticRouting = policy.automaticTransport
        localRoutingPermitted = permitsLocal
        connectionPermitted = policy.connectionPermitted
        if !connectionPermitted || !localRoutingPermitted { clearLocalBridges() }
        requestConnectionCheck()
    }

    func observeLocalEndpoint(_ serial: String?, deviceID: String) {
        guard deviceID == mainDeviceID else { return }
        let next = serial.flatMap { NetworkEndpoint.parse($0) }
            .flatMap { PairedDevice.isPersistentNetworkADBRoute($0.description) ? $0 : nil }
        let changed = next != advertisedEndpoint
        advertisedEndpoint = next
        if changed, let next, isOnAttachedLAN(next) {
            retryCandidates.removeAll()
            endpointFailures[next.description] = nil
            requestConnectionCheck()
        }
    }

    func observePhoneAuthorization(_ paired: Bool?, deviceID: String) {
        guard deviceID == mainDeviceID, paired == true, !phoneAuthorizationRequired else { return }
        phoneAuthorizationRequired = true
        usbProbes.removeAll()
        verifiedUSBSerials.removeAll()
        verifiedBonjourRoutes.removeAll()
        verifiedBonjourEndpoints.removeAll()
        verifiedPairedEndpoints.removeAll()
        defaults.set(true, forKey: "androidRelay.phoneAdb." + deviceID)
        advertisedEndpoint = nil
        clearLocalBridges()
        normalizeSelection()
        requestConnectionCheck()
    }

    func retireUnresponsiveLocalBridge(_ serial: String) {
        guard let old = localBridges.removeValue(forKey: serial) else { return }
        let route = old.upstream.description
        endpointFailures[route] = .init(previous: endpointFailures[route], now: Date(), initial: 2, limit: 30)
        verifiedBonjourRoutes[serial] = nil
        devices.removeAll { $0.serial == serial }
        normalizeSelection()
        let adbURL = tool(.adb).executableURL
        Task {
            await old.bridge.stop()
            if let adbURL { _ = try? await runner.run(executableURL: adbURL, arguments: ["disconnect", serial]) }
        }
    }

    func dropsUnresponsiveWirelessRoute(_ route: ADBConnectionSnapshot, within limit: Duration = .seconds(2)) async
        -> Bool
    {
        guard route.device.transport == .network else { return false }
        let serial = route.device.serial
        let runner = runner
        let answered = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                (try? await runner.run(executableURL: route.executableURL, arguments: ["-s", serial, "shell", "true"]))?
                    .exitCode == 0
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        guard !answered, !Task.isCancelled else { return false }
        if localBridges[serial] != nil {
            retireUnresponsiveLocalBridge(serial)
            requestConnectionCheck()
            return true
        }
        devices.removeAll { $0.serial == serial }
        normalizeSelection()
        Task {
            _ = try? await runner.run(executableURL: route.executableURL, arguments: ["disconnect", serial])
            requestConnectionCheck()
        }
        return true
    }

    func dropSilentWirelessRoutes(within limit: Duration = .seconds(5)) {
        guard !stopped, !usesForeignADB, wirelessProofTask == nil, let adbURL = tool(.adb).executableURL else { return }
        let routes = devices.filter { $0.isReady && $0.transport == .network && isMainLocalDevice($0) }
            .map { ADBConnectionSnapshot(device: $0, executableURL: adbURL) }
        guard !routes.isEmpty else { return }
        wirelessProofTask = Task { [weak self] in
            for route in routes { _ = await self?.dropsUnresponsiveWirelessRoute(route, within: limit) }
            self?.wirelessProofTask = nil
        }
    }

    private func belongsToMain(_ device: AndroidDevice) -> Bool {
        guard permitsTransport(device) else { return false }
        if phoneAuthorizationRequired, RelayIdentity.current.allowsSetupTransport(device.transport) {
            return verifiedUSBSerials.contains(device.serial)
        }
        return verifiedUSBSerials.contains(device.serial) || mainSerials == nil || mainSerials!.contains(device.serial)
            || temporarySerial == device.serial || verifiedBonjourRoutes[device.serial] != nil
            || isLocalBridge(device.serial)
    }

    private func permitsTransport(_ device: AndroidDevice) -> Bool {
        guard localRoutingPermitted else { return false }
        if device.transport == .network, !device.serial.hasSuffix("._adb-tls-connect._tcp"),
            NetworkEndpoint.parse(device.serial)?.port == 5555,
            phoneAuthorizationRequired || !legacyTCPIPAllowed
        {
            return false
        }
        return device.transport == .usb || !device.serial.contains(":")
            || device.serial.hasSuffix("._adb-tls-connect._tcp")
            || temporaryEndpoints.permits(device.serial, generation: mainGeneration)
            || verifiedBonjourRoutes[device.serial] != nil || verifiedPairedEndpoints.contains(device.serial)
            || isKnownWirelessBridge(device.serial) || legacyTCPIPAllowed
    }

    func isMainLocalDevice(_ device: AndroidDevice) -> Bool {
        device.isReady && belongsToMain(device)
            && (PairedDevice.isPersistentADBRoute(device.serial) || isLocalBridge(device.serial))
    }

    func pairingSnapshot(serial: String) -> ADBConnectionSnapshot? {
        guard let device = devices.first(where: { $0.serial == serial && $0.isReady }),
            PairedDevice.isPersistentADBRoute(serial), let url = tool(.adb).executableURL
        else { return nil }
        return ADBConnectionSnapshot(device: device, executableURL: url)
    }

    func useTemporaryEndpoint(_ endpoint: NetworkEndpoint) {
        guard endpoint.host == "127.0.0.1" else { return }
        let current = temporaryEndpoints.current(endpoint)
        temporaryEndpointLease =
            current?.mainGeneration == mainGeneration ? current : acquireTemporaryEndpoint(endpoint)
        temporarySerial = endpoint.description
    }

    func clearTemporaryEndpoint() {
        temporarySerial = nil
        temporaryEndpointLease = nil
        normalizeSelection()
    }

    func connectTemporaryEndpoint(_ endpoint: NetworkEndpoint) async throws {
        guard endpoint.host == "127.0.0.1", temporarySerial == endpoint.description,
            let lease = temporaryEndpointLease, temporaryEndpoints.owns(lease), lease.mainGeneration == mainGeneration,
            let adbURL = tool(.adb).executableURL
        else {
            throw ConnectionInputError.invalidEndpoint
        }
        let client = ADBClient(executableURL: adbURL, runner: runner)
        try await temporaryEndpoints.connect(
            lease, currentGeneration: { [weak self] in self?.mainGeneration == lease.mainGeneration }
        ) {
            _ = try await client.connect(to: endpoint)
        }
        await loadTemporaryDevices(adbURL: adbURL) { [self] in
            temporaryEndpointLease == lease && temporaryEndpoints.owns(lease) && mainGeneration == lease.mainGeneration
        }
        guard temporaryEndpointLease == lease, temporaryEndpoints.owns(lease), lease.mainGeneration == mainGeneration
        else { throw CancellationError() }
        guard let device = devices.first(where: { $0.serial == endpoint.description && $0.isReady }) else {
            throw ProductError.notConnected
        }
        selectedDeviceID = device.id
    }

    func disconnectTemporaryEndpoint(_ endpoint: NetworkEndpoint) async {
        guard let lease = temporaryEndpoints.current(endpoint) else { return }
        await disconnectTemporaryEndpoint(lease)
    }

    func acquireTemporaryEndpoint(_ endpoint: NetworkEndpoint) -> TemporaryADBEndpointLease {
        temporaryEndpoints.acquire(endpoint, generation: mainGeneration)
    }

    func revokeTemporaryEndpoint(_ lease: TemporaryADBEndpointLease) { temporaryEndpoints.revoke(lease) }

    func disconnectTemporaryEndpoint(_ lease: TemporaryADBEndpointLease) async {
        guard lease.endpoint.host == "127.0.0.1", let adbURL = tool(.adb).executableURL else { return }
        await temporaryEndpoints.disconnect(lease) { [self] exactOwner in
            _ = try? await runner.run(executableURL: adbURL, arguments: ["disconnect", lease.endpoint.description])
            guard exactOwner() else { return }
            if temporaryEndpointLease == lease { clearTemporaryEndpoint() }
            await loadTemporaryDevices(adbURL: adbURL) { [self] in
                exactOwner() && mainGeneration == lease.mainGeneration && temporaryEndpointLease == nil
            }
        }
    }

    func connectAuxiliaryEndpoint(_ endpoint: NetworkEndpoint) async throws {
        let current = temporaryEndpoints.current(endpoint)
        let lease = current?.mainGeneration == mainGeneration ? current! : acquireTemporaryEndpoint(endpoint)
        try await connectAuxiliaryEndpoint(lease)
    }

    func connectAuxiliaryEndpoint(_ lease: TemporaryADBEndpointLease) async throws {
        guard lease.endpoint.host == "127.0.0.1", let adbURL = tool(.adb).executableURL else {
            throw ConnectionInputError.invalidEndpoint
        }
        let bootstrapRunner: any CommandRunning =
            phoneAuthorizationRequired && runner is LiveCommandRunner
            ? LiveCommandRunner(timeout: ConnectionEnginePolicy.Discovery.bootstrapTimeout) : runner
        try await temporaryEndpoints.connect(
            lease, currentGeneration: { [weak self] in self?.mainGeneration == lease.mainGeneration }
        ) {
            let client = ADBClient(executableURL: adbURL, runner: bootstrapRunner)
            _ = try await client.connect(to: lease.endpoint)
            guard try await client.devices().contains(where: { $0.serial == lease.endpoint.description && $0.isReady })
            else {
                throw ProductError.notConnected
            }
        }
    }

    private func loadTemporaryDevices(adbURL: URL, current: @escaping @MainActor () -> Bool) async {
        guard current() else { return }
        do {
            let next = try await ADBClient(executableURL: adbURL, runner: runner).devices()
            guard current() else { return }
            applyDeviceList(next)
        } catch { if current() { deviceListFailed(error, reported: false) } }
    }

    private static let endpointKey = "androidRelay.wifiEndpoint"
    private static let autoReconnectKey = "androidRelay.autoReconnect"

    init(
        activity: ActivityCenter,
        runner: any CommandRunning = LiveCommandRunner(timeout: ConnectionEnginePolicy.Discovery.commandTimeout),
        restrictToMain: Bool = false, startImmediately: Bool = true, defaults: UserDefaults = .standard,
        monitorSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        usbMonitor: any USBDeviceObserving = USBDeviceMonitor(),
        deviceTrackerFactory: ((URL) -> ADBDeviceTracker)? = nil,
        isOnAttachedLAN: @escaping (NetworkEndpoint) -> Bool = LocalADBRoute.isOnAttachedLAN,
        isOnAttachedWiFi: @escaping (NetworkEndpoint) -> Bool = LocalADBRoute.isOnAttachedWiFi,
        screenRequested: @escaping () -> Bool = { RelayResourceContext.shared.activity.mirrorOpen },
        notificationCenter: NotificationCenter = .default,
        verificationNow: @escaping @MainActor () -> TimeInterval = V2MonotonicClock.now
    ) {
        self.verificationNow = verificationNow
        self.activity = activity
        self.runner = runner
        self.defaults = defaults
        adbRecovery = ADBRecoveryStore(defaults: defaults)
        legacyTCPIPAllowed = defaults.bool(forKey: "connection.allowLegacyTCPIP.v2")
        self.isOnAttachedLAN = isOnAttachedLAN
        self.isOnAttachedWiFi = isOnAttachedWiFi
        self.screenRequested = screenRequested
        self.monitorSleep = monitorSleep
        self.usbMonitor = usbMonitor
        self.deviceTrackerFactory = deviceTrackerFactory
        mainSerials = restrictToMain ? [] : nil
        endpointInput = defaults.string(forKey: Self.endpointKey) ?? ""
        autoReconnectEnabled = defaults.object(forKey: Self.autoReconnectKey) as? Bool ?? true
        terminationObservation = notificationCenter.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.stop() }
        if startImmediately { start() }
    }

    func replaceDeviceTracker(_ tracker: ADBDeviceTracker?) {
        guard !stopped else {
            tracker?.stop()
            return
        }
        guard deviceTracker !== tracker else { return }
        deviceTracker?.stop()
        deviceTracker = tracker
    }

    func stop() {
        stopped = true
        monitoring = false
        connectionCheckPending = false
        deviceRefreshPending = false
        usbMonitor.stop()
        adbWatcher.stop()
        mainGeneration = UUID()
        clearLocalBridges()
        deviceLossTask?.cancel()
        deviceLossTask = nil
        deviceWatchTask?.cancel()
        deviceWatchTask = nil
        deviceFallbackTask?.cancel()
        deviceRefreshTask?.cancel()
        usbRecoveryTasks.values.forEach { $0.task.cancel() }
        usbRetryTask?.cancel()
        wirelessProofTask?.cancel()
        wirelessProofTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        endpointRetryTask?.cancel()
        endpointRetryTask = nil
        deviceTracker?.stop()
        deviceTracker = nil
    }

    deinit {
        usbMonitor.stop()
        deviceLossTask?.cancel()
        deviceWatchTask?.cancel()
        deviceFallbackTask?.cancel()
        deviceRefreshTask?.cancel()
        usbRecoveryTasks.values.forEach { $0.task.cancel() }
        usbRetryTask?.cancel()
        reconnectTask?.cancel()
        endpointRetryTask?.cancel()
        deviceTracker?.stop()
    }

    var selectedDevice: AndroidDevice? {
        devices.first { $0.id == selectedDeviceID && belongsToMain($0) }
    }

    var screenEnginesReady: Bool {
        tool(.scrcpy).isAvailable
    }

    var adbSnapshot: ADBConnectionSnapshot? {
        guard let device = selectedDevice, device.isReady, permitsTransport(device),
            let executableURL = tool(.adb).executableURL
        else { return nil }
        return ADBConnectionSnapshot(device: device, executableURL: executableURL)
    }

    func clipboardADB(for deviceID: String) -> ADBConnectionSnapshot? {
        guard deviceID == mainDeviceID, !devicesAreStale, let snapshot = adbSnapshot,
            isMainLocalDevice(snapshot.device)
        else { return nil }
        let serial = snapshot.device.serial
        switch snapshot.device.transport {
        case .usb: return snapshot
        case .network:
            guard
                isVerifiedTLSRoute(serial) || isKnownWirelessBridge(serial)
                    || serial.hasSuffix("._adb-tls-connect._tcp")
                    || (verifiedPairedEndpoints.contains(serial) && NetworkEndpoint.parse(serial)?.port != 5555)
            else { return nil }
            return snapshot
        case .emulator, .unknown: return nil
        }
    }

    func isMainWiFiRoute(_ serial: String) -> Bool {
        if let local = localBridges[serial], local.deviceID == mainDeviceID {
            return devices.contains { $0.serial == serial && $0.isReady } && isOnAttachedWiFi(local.upstream)
        }
        guard PairedDevice.isPersistentNetworkADBRoute(serial),
            let endpoint = verifiedNetworkEndpoint(serial),
            devices.contains(where: { $0.serial == serial && $0.transport == .network && isMainLocalDevice($0) })
        else { return false }
        return isOnAttachedWiFi(endpoint)
    }

    func protectionSnapshot(fallbackSerial: String) async -> ADBConnectionSnapshot? {
        guard let adbURL = tool(.adb).executableURL else { return nil }
        if let device = devices.first(where: {
            $0.serial == fallbackSerial && $0.transport != .usb && $0.isReady && belongsToMain($0)
        }) {
            return ADBConnectionSnapshot(device: device, executableURL: adbURL)
        }
        let token = mainGeneration
        if let identity = mainDeviceID {
            for device in devices where isMainLocalDevice(device) && device.transport == .network {
                guard let endpoint = verifiedNetworkEndpoint(device.serial),
                    isOnAttachedLAN(endpoint)
                else { continue }
                let status =
                    try? await ADBClient(executableURL: adbURL, runner: runner)
                    .product(ProductRequest(action: "status", target: identity), serial: device.serial) as ProductStatus
                guard token == mainGeneration else { return nil }
                if status?.deviceID == identity {
                    return ADBConnectionSnapshot(device: device, executableURL: adbURL)
                }
            }
        }
        guard token == mainGeneration,
            let device = devices.first(where: { $0.serial == fallbackSerial && $0.isReady && belongsToMain($0) })
        else { return nil }
        return ADBConnectionSnapshot(device: device, executableURL: adbURL)
    }

    var localRecoverySnapshot: ADBConnectionSnapshot? {
        guard let url = tool(.adb).executableURL,
            let device = devices.filter(isMainLocalDevice)
                .first
        else { return nil }
        return ADBConnectionSnapshot(device: device, executableURL: url)
    }

    var companionUpdateSnapshot: ADBConnectionSnapshot? {
        guard let url = tool(.adb).executableURL,
            let device = devices.first(where: {
                $0.isReady && $0.transport == .usb && mainSerials?.contains($0.serial) == true
            }) ?? devices.first(where: isMainLocalDevice)
        else { return nil }
        return ADBConnectionSnapshot(device: device, executableURL: url)
    }

    func rememberProvisionedRoute(_ serial: String, service: ADBDiscoveredService, deviceID: String) {
        guard deviceID == mainDeviceID, service.type == "_adb-tls-connect._tcp", service.endpoint.description == serial
        else { return }
        rememberBonjourRoute(serial, service: service.name, endpoint: service.endpoint)
        normalizeSelection()
        onLocalRoutesChanged?()
    }

    func selectProvenLocalRoute(serial: String) {
        guard let device = devices.first(where: { $0.serial == serial && isMainLocalDevice($0) }) else { return }
        if selectedDeviceID != device.id { selectedDeviceID = device.id }
    }

    func tool(_ kind: ExternalTool) -> ToolState {
        tools.first { $0.kind == kind } ?? ToolState(kind: kind, executableURL: nil)
    }

    func helperADBDeviceSnapshot() -> HelperADBDeviceSnapshot {
        let device = selectedDevice
        let verification: String
        if mainDeviceID == nil || device == nil {
            verification = "noTarget"
        } else if let device,
            verifiedUSBSerials.contains(device.serial)
                || verifiedBonjourRoutes[device.serial] != nil || verifiedPairedEndpoints.contains(device.serial)
                || isLocalBridge(device.serial)
        {
            verification = "verifiedCached"
        } else {
            verification = "notVerified"
        }
        return .init(
            executableURL: tool(.adb).executableURL, device: device,
            devicesAreStale: devicesAreStale, targetVerification: verification,
            connectionGeneration: mainGeneration.uuidString.lowercased(),
            mainDeviceID: mainDeviceID)
    }

    func refresh(reported: Bool = true) async {
        guard let adbURL = await refreshTools() else { return }
        if monitoring, tracksDevices, deviceWatchTask == nil { startDeviceWatch() }
        await loadDevices(adbURL: adbURL, reported: reported)
    }

    private var tracksDevices: Bool { runner is LiveCommandRunner || deviceTrackerFactory != nil }

    private func refreshTools() async -> URL? {
        let nextTools: [ToolState]
        do { nextTools = try await BackgroundWork.run { ToolDiscovery.snapshot() } } catch { return nil }
        guard !Task.isCancelled, !stopped else { return nil }
        if tools != nextTools { tools = nextTools }
        guard let adbURL = tool(.adb).executableURL else {
            if !devices.isEmpty { devices = [] }
            activity.note(L10n.render("ADB 설치가 필요해요"))
            return nil
        }
        return adbURL
    }

    func connectPairedEndpoint(_ endpoint: NetworkEndpoint, connectRunner: (any CommandRunning)? = nil) async throws
        -> String
    {
        guard !stopped, !phoneHeld, localRoutingPermitted,
            let identity = mainDeviceID, let adb = tool(.adb).executableURL
        else { throw ProductError.notConnected }
        guard endpoint.port != 5555 || legacyListenerAllowed else {
            if !legacyTCPIPAllowed { throw ConnectionInputError.legacyPortOff }
            throw ConnectionEngineError.insecureProvisioning
        }
        let generation = mainGeneration
        let client = ADBClient(executableURL: adb, runner: connectRunner ?? runner)
        let serial: String
        do {
            serial = try await client.connectKnownWireless(endpoint: endpoint, deviceID: identity)
        } catch {
            guard error.localizedDescription.localizedCaseInsensitiveContains("No route to host"),
                await connectThroughLocalBridge(
                    endpoint, client: client, generation: generation, knownWireless: true, manual: true)
            else { throw error }
            return endpoint.description
        }
        try Task.checkCancellation()
        guard generation == mainGeneration else { throw ProductError.changedDevice }
        try await rememberVerifiedEndpoint(endpoint, deviceID: identity)
        guard generation == mainGeneration else { throw ProductError.changedDevice }
        await loadDevices(adbURL: adb, afterPendingRead: true)
        guard generation == mainGeneration, pairingSnapshot(serial: serial) != nil else {
            throw ProductError.notConnected
        }
        return serial
    }

    func connectEndpoint() async {
        guard !usesForeignADB else { return }
        guard let endpoint = NetworkEndpoint.parse(endpointInput) else {
            activity.report(ConnectionInputError.invalidEndpoint)
            return
        }
        guard let adbURL = tool(.adb).executableURL else {
            activity.report(ConnectionInputError.adbUnavailable)
            return
        }
        let generation = mainGeneration
        await activity.perform(L10n.render("ADB로 \(endpoint.description)에 연결 중")) {
            let client = ADBClient(executableURL: adbURL, runner: self.runner)
            if self.mainDeviceID != nil {
                _ = try await self.connectPairedEndpoint(endpoint)
                self.activity.update(L10n.render("ADB 연결 완료"))
                return
            }
            if let service = try await client.wirelessTLSService(endpoint: endpoint) {
                _ = try await client.connectWirelessTLS(service)
                guard generation == self.mainGeneration else { throw ProductError.changedDevice }
                self.activity.update(L10n.render("ADB 연결 완료"))
                await self.loadDevices(adbURL: adbURL)
                return
            }
            guard self.legacyTCPIPAllowed else {
                throw endpoint.port == 5555
                    ? ConnectionInputError.legacyPortOff : ConnectionEngineError.insecureProvisioning as Error
            }
            _ = try await client.connect(to: endpoint)
            guard generation == self.mainGeneration else { throw ProductError.changedDevice }
            self.activity.update(L10n.render("ADB 연결 완료"))
            await self.loadDevices(adbURL: adbURL)
        }
    }

    func enableWirelessMode() async {
        guard !usesForeignADB else { return }
        guard let device = selectedDevice, device.transport == .usb else {
            activity.report(ConnectionInputError.usbDeviceRequired)
            return
        }
        guard let adbURL = tool(.adb).executableURL else {
            activity.report(ConnectionInputError.adbUnavailable)
            return
        }
        await activity.perform(L10n.render("\(device.displayName)의 Wi-Fi 자동 연결을 준비하는 중")) {
            try await self.configureWireless(device: device, adbURL: adbURL)
        }
    }

    private func start() {
        monitoring = true
        startServiceWatch()
        do {
            try usbMonitor.start { [weak self] in
                Task { @MainActor [weak self] in self?.physicalUSBChanged() }
            }
        } catch { activity.report(error) }
        scheduleDeviceFallback()
        ProductDiagnostics.shared.recordStartup(.localRoute, .scheduled)
        startDeviceWatch()
    }

    private func startServiceWatch() {
        guard runner is LiveCommandRunner else { return }
        adbWatcher.start(
            accessDenied: { [weak self] in self?.localNetworkAccessChanged(denied: $0) },
            changed: { [weak self] names in self?.wirelessServicesChanged(announced: names) })
    }

    func localNetworkAccessChanged(denied: Bool) {
        let problem =
            denied
            ? L10n.render("로컬 네트워크 접근이 막혀 있어요. 시스템 설정 > 개인정보 보호 및 보안 > 로컬 네트워크에서 \(ProductName.app)을 켜 주세요.") : nil
        if localNetworkProblem != problem { localNetworkProblem = problem }
    }

    private func startDeviceWatch() {
        let sleep = monitorSleep
        deviceWatchTask = Task { [weak self] in
            ProductDiagnostics.shared.recordStartup(.localRoute, .began)
            defer { self?.deviceWatchTask = nil }
            guard self?.tracksDevices == true else {
                await self?.refresh(reported: false)
                self?.requestConnectionCheck()
                return
            }
            var retry = ConnectionEnginePolicy.Discovery.initialRetrySeconds
            while !Task.isCancelled, let adbURL = await self?.refreshTools() {
                let tracker = self?.deviceTrackerFactory?(adbURL) ?? ADBDeviceTracker(executableURL: adbURL)
                self?.replaceDeviceTracker(tracker)
                do {
                    var receivedSnapshot = false
                    for try await next in tracker.updates {
                        if Task.isCancelled || self == nil { break }
                        let changed = self?.applyDeviceList(next) == true
                        if changed || !receivedSnapshot { self?.requestConnectionCheck() }
                        receivedSnapshot = true
                        retry = ConnectionEnginePolicy.Discovery.initialRetrySeconds
                    }
                } catch { if !Task.isCancelled { self?.deviceListFailed(error, reported: false) } }
                tracker.stop()
                if self?.deviceTracker === tracker { self?.replaceDeviceTracker(nil) }
                guard !Task.isCancelled, self != nil else { return }
                do { try await sleep(.seconds(retry)) } catch { return }
                retry = min(
                    ConnectionEnginePolicy.Discovery.maximumRetrySeconds,
                    retry * ConnectionEnginePolicy.Discovery.retryMultiplier)
            }
        }
    }

    private func physicalUSBChanged() {
        deviceFallbackTask?.cancel()
        deviceFallbackTask = nil
        deviceFallbackAttempts = 0
        requestConnectionCheck(refreshDevices: true)
    }
    private func scheduleDeviceFallback() {
        guard monitoring, !stopped, !phoneHeld, connectionPermitted, localRoutingPermitted, !hasUsableUSBRoute(),
            usbMonitor.adbInterfaceCount > devices.filter({ $0.transport == .usb && $0.isReady }).count
        else {
            deviceFallbackTask?.cancel()
            deviceFallbackTask = nil
            deviceFallbackAttempts = 0
            return
        }
        guard deviceFallbackTask == nil else { return }
        let delay = TransportProbeSchedule.delay(afterFailure: deviceFallbackAttempts)
        let sleep = monitorSleep
        deviceFallbackAttempts += 1
        deviceFallbackTask = Task { [weak self] in
            do { try await sleep(.seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.deviceFallbackTask = nil
            guard self?.hasUsableUSBRoute() == false else { return }
            self?.requestConnectionCheck(refreshDevices: true)
        }
    }

    private func requestConnectionCheck(refreshDevices: Bool = false) {
        guard monitoring, !stopped else { return }
        if refreshDevices {
            deviceRefreshPending = true
            guard deviceRefreshTask == nil else { return }
            deviceRefreshTask = Task { [weak self] in
                while !Task.isCancelled, self?.deviceRefreshPending == true {
                    self?.deviceRefreshPending = false
                    await self?.refresh(reported: false)
                    self?.requestConnectionCheck()
                }
                self?.deviceRefreshTask = nil
            }
            return
        }
        guard !phoneHeld else { return }
        startServiceWatch()
        requestUSBRecovery()
        connectionCheckPending = true
        guard reconnectTask == nil else { return }
        let id = UUID()
        reconnectTaskID = id
        reconnectTask = Task { [weak self] in
            while !Task.isCancelled, self?.connectionCheckPending == true {
                self?.connectionCheckPending = false
                await self?.reconnectSavedEndpointIfNeeded()
            }
            if self?.reconnectTaskID == id { self?.reconnectTask = nil }
        }
    }

    private func isUnverifiedUSB(_ device: AndroidDevice) -> Bool {
        device.isReady && RelayIdentity.current.allowsSetupTransport(device.transport)
            && PairedDevice.isPersistentADBRoute(device.serial) && !belongsToMain(device)
            && !rejectedUSB.contains(device.serial)
    }
    private var unverifiedUSB: Set<String> { Set(devices.filter { isUnverifiedUSB($0) }.map(\.serial)) }
    private func requestUSBRecovery() {
        let ready = unverifiedUSB
        for serial in Array(usbRecoveryTasks.keys) where !ready.contains(serial) {
            usbRecoveryTasks.removeValue(forKey: serial)?.task.cancel()
        }
        guard monitoring, !stopped, !phoneHeld, connectionPermitted, localRoutingPermitted, mainDeviceID != nil,
            !hasUsableUSBRoute(),
            let url = tool(.adb).executableURL
        else { return }
        let now = verificationNow()
        for serial in ready
        where usbRecoveryTasks[serial] == nil
            && (usbProbes[serial]?.next ?? 0) <= now
        {
            let id = UUID()
            let generation = mainGeneration
            let task = Task { [weak self] in
                guard let self else { return }
                let verified = await self.recoverUnregisteredUSB(
                    client: ADBClient(executableURL: url, runner: self.runner),
                    generation: generation, serial: serial)
                guard self.usbRecoveryTasks[serial]?.id == id else { return }
                self.usbRecoveryTasks[serial] = nil
                let now = self.verificationNow()
                if !verified, !self.rejectedUSB.contains(serial), (self.usbProbes[serial]?.next ?? 0) <= now {
                    let failures = self.usbProbes[serial]?.failures ?? 0
                    self.usbProbes[serial] = (now + TransportProbeSchedule.delay(afterFailure: failures), failures + 1)
                }
                self.scheduleUSBRetry()
            }
            usbRecoveryTasks[serial] = (id, task)
        }
        scheduleUSBRetry()
    }
    private func scheduleUSBRetry() {
        guard monitoring, !stopped, !phoneHeld, connectionPermitted, localRoutingPermitted, mainDeviceID != nil,
            !hasUsableUSBRoute()
        else {
            usbRetryTask?.cancel()
            usbRetryTask = nil
            return
        }
        let next = unverifiedUSB.compactMap { serial in
            usbRecoveryTasks[serial] == nil ? usbProbes[serial]?.next : nil
        }.min()
        if usbRetryTask != nil && next == usbRetryDeadline { return }
        usbRetryTask?.cancel()
        usbRetryTask = nil
        guard let next else { return }
        usbRetryDeadline = next
        let sleep = monitorSleep
        let delay = max(0, next - verificationNow())
        usbRetryTask = Task { [weak self] in
            do { try await sleep(.seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.usbRetryTask = nil
            self?.requestUSBRecovery()
        }
    }

    private func loadDevices(adbURL: URL, afterPendingRead: Bool = false, reported: Bool = true) async {
        if let pending = deviceLoadTask {
            await pending.value
            if afterPendingRead { await loadDevices(adbURL: adbURL, reported: reported) }
            return
        }
        let task = Task {
            defer { deviceLoadTask = nil }
            do {
                let next = try await ADBClient(executableURL: adbURL, runner: runner).devices()
                applyDeviceList(next)
            } catch { deviceListFailed(error, reported: reported) }
        }
        deviceLoadTask = task
        await task.value
    }

    private func unauthorizedMainDevice(in snapshot: [AndroidDevice], over transport: DeviceTransport? = nil) -> String?
    {
        guard let id = mainDeviceID,
            snapshot.contains(where: {
                $0.authorization == .unauthorized && (transport == nil || $0.transport == transport)
                    && ((mainSerials ?? []).contains($0.serial)
                        || verifiedUSBSerials.contains($0.serial) || verifiedBonjourRoutes[$0.serial] != nil
                        || adbRecovery.record(deviceID: id)?.routes.contains($0.serial) == true)
            })
        else { return nil }
        return id
    }

    @discardableResult
    private func applyDeviceList(_ entries: [AndroidDevice], verified: Bool = false) -> Bool {
        let foreign = ADBServerStartupGate.usesForeignServer
        let serverChanged = usesForeignADB != foreign
        if serverChanged {
            usesForeignADB = foreign
            wirelessGeneration = UUID()
            if foreign { unsupportedADBNetwork = false }
        }
        let snapshot = foreign ? entries.filter { $0.transport != .network } : entries
        let wasStale = devicesAreStale
        if adbServerFailure != nil { adbServerFailure = nil }
        deviceLossTask?.cancel()
        deviceLossTask = nil
        let next = snapshot
        if !foreign, let id = unauthorizedMainDevice(in: snapshot) { adbRecovery.authorizationLost(deviceID: id) }
        let now = Date()
        let bySerial = Dictionary(snapshot.map { ($0.serial, $0) }, uniquingKeysWith: { first, _ in first })
        for old in devices where old.isReady && old.transport == .network {
            let observed = bySerial[old.serial]
            if observed == nil || observed?.authorization == .offline {
                missingDevices[old.serial] = missingDevices[old.serial] ?? now
            } else {
                missingDevices[old.serial] = nil
            }
        }
        missingDevices = missingDevices.filter { serial, _ in
            let observed = bySerial[serial]
            return observed == nil || observed?.authorization == .offline
        }
        let routeGeneration = mainGeneration
        let routeDeviceID = mainDeviceID
        let previousUSB = Set(
            devices.filter {
                $0.isReady && RelayIdentity.current.allowsSetupTransport($0.transport) && belongsToMain($0)
            }.map(\.serial))
        let remainingUSB = Set(
            next.filter { $0.isReady && RelayIdentity.current.allowsSetupTransport($0.transport) }.map(\.serial))
        let lostVerifiedUSB = !previousUSB.subtracting(remainingUSB).isEmpty
        if devicesAreStale { devicesAreStale = false }
        verifiedUSBSerials.formIntersection(remainingUSB)
        usbProbes = usbProbes.filter { remainingUSB.contains($0.key) }
        let listChanged = serverChanged || devices != next
        if listChanged { devices = next }
        let retired = retireMissingRoutes()
        let changed = verified || wasStale || listChanged || retired
        normalizeSelection()
        if changed { onLocalRoutesChanged?() }
        if let listFailure {
            self.listFailure = nil
            if activity.errorMessage == listFailure { activity.acknowledgeError() }
        }
        if lostVerifiedUSB, !stopped, connectionPermitted, localRoutingPermitted,
            routeGeneration == mainGeneration, let routeDeviceID, routeDeviceID == mainDeviceID
        {
            onVerifiedUSBRouteLost?(routeDeviceID)
        }
        scheduleDeviceFallback()
        return changed
    }

    private func retireMissingRoutes() -> Bool {
        let now = Date()
        missingDevices = missingDevices.filter { now.timeIntervalSince($0.value) < 3 }
        if let since = missingDevices.values.min() {
            deviceLossTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3 - now.timeIntervalSince(since))) } catch { return }
                guard let self else { return }
                if retireMissingRoutes() {
                    normalizeSelection()
                    onLocalRoutesChanged?()
                    requestConnectionCheck()
                }
            }
        }
        let ready = Set(devices.filter(\.isReady).map(\.serial)).union(missingDevices.keys)
        let before = (
            localBridges.count, verifiedBonjourRoutes.count, verifiedBonjourEndpoints.count,
            verifiedPairedEndpoints.count
        )
        rejectedUSB.formIntersection(ready)
        for alias in localBridges.keys.filter({ !ready.contains($0) }) { retireUnresponsiveLocalBridge(alias) }
        let liveServices = Set(verifiedBonjourRoutes.filter { ready.contains($0.key) }.values)
        verifiedBonjourRoutes = verifiedBonjourRoutes.filter {
            ready.contains($0.key) || ($0.key == $0.value && liveServices.contains($0.value))
        }
        verifiedBonjourEndpoints = verifiedBonjourEndpoints.filter { liveServices.contains($0.key) }
        verifiedPairedEndpoints.formIntersection(ready)
        return before != (
            localBridges.count, verifiedBonjourRoutes.count, verifiedBonjourEndpoints.count,
            verifiedPairedEndpoints.count
        )
    }

    private func deviceListFailed(_ error: Error, reported: Bool) {
        let failure = error as? ADBServerStartupGate.Failure
        if adbServerFailure != failure, failure != nil || adbServerFailure != .verificationTimeout {
            adbServerFailure = failure
            if let failure, failure == .verificationTimeout {
                let code = ProductDiagnostics.shared.recordFailure(failure, connectionStage: .usbRecovery)
                ProductDiagnostics.shared.recordRing(code: code, .mac)
            }
        }
        if !devicesAreStale { devicesAreStale = true }
        scheduleDeviceFallback()
        guard reported, activity.errorMessage == nil || activity.errorMessage == listFailure else { return }
        activity.report(
            error, message: adbServerFailure == .verificationTimeout ? PhoneControlNeed.verificationTimeout.reason : nil
        )
        listFailure = activity.errorMessage
    }

    private func normalizeSelection() {
        if mainDeviceID != nil, selectedDevice?.transport != .usb,
            let usb = devices.first(where: { $0.transport == .usb && isMainLocalDevice($0) })
        {
            if selectedDeviceID != usb.id { selectedDeviceID = usb.id }
            return
        }
        if selectedDeviceID == nil
            || !devices.contains(where: { $0.id == selectedDeviceID && $0.isReady && belongsToMain($0) })
        {
            let next =
                devices
                .filter { $0.isReady && belongsToMain($0) }
                .first?.id
            if selectedDeviceID != next { selectedDeviceID = next }
        }
    }

    private var legacyListenerAllowed: Bool { legacyTCPIPAllowed && !phoneAuthorizationRequired }

    private func configureWireless(device: AndroidDevice, adbURL: URL) async throws {
        let generation = mainGeneration
        let client = ADBClient(executableURL: adbURL, runner: runner)
        let identity: ProductStatus = try await client.product(
            ProductRequest(action: "status", target: mainDeviceID ?? ""), serial: device.serial)
        guard generation == mainGeneration, mainDeviceID == nil || identity.deviceID == mainDeviceID else {
            throw ProductError.changedDevice
        }
        if let tls = try await client.wirelessTLSService(serial: device.serial) {
            let discovery = await client.discoveredWirelessServices()
            let actual: String
            do {
                actual = try await client.connectKnownWireless(
                    service: tls, deviceID: identity.deviceID, discovered: discovery)
            } catch {
                guard generation == mainGeneration,
                    error.localizedDescription.localizedCaseInsensitiveContains("No route to host")
                else { throw error }
                for record in discovery
                where record.name == tls && record.type == "_adb-tls-connect._tcp" && record.supportsConnection {
                    guard
                        await connectThroughLocalBridge(
                            record.endpoint, client: client, generation: generation,
                            tlsService: tls, discoveredService: record, manual: true),
                        let bridged = localBridges.first(where: { $0.value.upstream == record.endpoint })?.key
                    else { continue }
                    selectedDeviceID =
                        devices.first(where: { $0.serial == bridged && $0.isReady })?.id ?? selectedDeviceID
                    activity.update(L10n.render("Wi-Fi 자동 연결 완료, \(record.endpoint.description)"))
                    return
                }
                throw error
            }
            guard generation == mainGeneration else { throw ProductError.changedDevice }
            try await onVerifiedWirelessRoute?(identity.deviceID, tls)
            guard generation == mainGeneration else { throw ProductError.changedDevice }
            let announcement = authenticatedBonjourService(actual, service: tls, discovery: discovery)
            rememberBonjourRoute(actual, service: tls, endpoint: announcement?.endpoint)
            let listed = try await client.devices()
            guard generation == mainGeneration else { throw ProductError.changedDevice }
            applyDeviceList(listed, verified: true)
            selectedDeviceID =
                (devices.first(where: { $0.serial == actual && $0.isReady })
                ?? announcement.flatMap { _ in devices.first(where: { $0.serial == tls && $0.isReady }) })?.id
            activity.update(L10n.render("Wi-Fi 자동 연결 완료, \(actual)"))
            return
        }
        guard legacyListenerAllowed else { throw ConnectionEngineError.insecureProvisioning }
        let endpoint = try await client.wirelessEndpoint(serial: device.serial, port: wirelessPort)
        guard generation == mainGeneration else { throw ProductError.changedDevice }
        _ = try await client.enableTCPIP(
            serial: device.serial, port: endpoint.port, allowUnencrypted: legacyListenerAllowed)
        try await Task.sleep(for: .milliseconds(ConnectionEnginePolicy.Discovery.listenerSettleMilliseconds))
        _ = try await client.connect(to: endpoint)
        let verified: ProductStatus = try await client.product(
            ProductRequest(action: "status", target: identity.deviceID), serial: endpoint.description)
        guard generation == mainGeneration, legacyListenerAllowed, verified.deviceID == identity.deviceID else {
            throw ProductError.changedDevice
        }
        try await rememberVerifiedEndpoint(endpoint, deviceID: identity.deviceID)
        try await onWirelessSetupCompleted?(identity.deviceID)
        wirelessBootstrapEnabled = true
        autoReconnectEnabled = true
        let listed = try await client.devices()
        guard generation == mainGeneration else { throw ProductError.changedDevice }
        applyDeviceList(listed, verified: true)
        selectedDeviceID = devices.first(where: { $0.serial == endpoint.description && $0.isReady })?.id ?? device.id
        activity.update(L10n.render("Wi-Fi 자동 연결 완료, \(endpoint.description)"))
    }

    func wirelessNetworkChanged() {
        wirelessGeneration = UUID()
        endpointFailures.removeAll()
        announcedServices.removeAll()
        retryCandidates.removeAll()
        endpointRetryTask?.cancel()
        endpointRetryTask = nil
        requestConnectionCheck()
    }

    func wirelessServicesChanged(announced: Set<String>? = nil) {
        guard mainDeviceID != nil else { return }
        guard let announced else {
            wirelessNetworkChanged()
            return
        }
        announcedServices.formUnion(announced)
        retryCandidates.removeAll()
        requestConnectionCheck()
    }

    func authenticatedPathChanged(_ kind: PathManager.Kind? = nil) {
        if kind == .lan || kind == .usb { wirelessNetworkChanged() } else { requestConnectionCheck() }
    }

    func observeAuthenticatedADBRoute(serial: String?, deviceID: String) {
        guard !usesForeignADB, deviceID == mainDeviceID, let serial,
            let device = devices.first(where: { $0.serial == serial && $0.isReady }),
            PairedDevice.isPersistentADBRoute(serial), !isLocalBridge(serial)
        else { return }
        adbRecovery.verified(deviceID: deviceID, serial: serial, transport: device.transport)
    }

    private func hasVerifiedWirelessRoute(matching endpoint: NetworkEndpoint? = nil) -> Bool {
        devices.contains { device in
            guard device.isReady, device.transport == .network,
                verifiedPairedEndpoints.contains(device.serial) || verifiedBonjourRoutes[device.serial] != nil
                    || isKnownWirelessBridge(device.serial),
                let remote = verifiedNetworkEndpoint(device.serial)
            else { return false }
            return endpoint.map { $0 == remote } ?? isOnAttachedLAN(remote)
        }
    }

    private var mainRouteSettled: Bool {
        hasVerifiedWirelessRoute()
            || !devicesAreStale
                && devices.contains {
                    isMainLocalDevice($0) && $0.transport == .network
                        && verifiedNetworkEndpoint($0.serial).map(isOnAttachedLAN) == true
                }
    }

    private func rememberFailure(_ route: String, error: Error, initial: TimeInterval, limit: TimeInterval) {
        let now = Date()
        if let recorded = endpointFailures[route], recorded.unreachable, recorded.retryAt > now { return }
        let down = [
            "Host is down", "No route to host", "Network is unreachable", "Operation timed out", "Connection refused",
        ]
        .contains { error.localizedDescription.localizedCaseInsensitiveContains($0) }
        endpointFailures[route] = .init(
            previous: endpointFailures[route], now: now, initial: initial, limit: limit,
            unreachable: down)
    }

    private func reconnectWireless(
        _ endpoint: NetworkEndpoint, identity: String, client: ADBClient,
        generation: UUID
    ) async -> Bool {
        guard reconnectStillAllowed(generation) else { return true }
        let serial = endpoint.description
        if Date() < (endpointFailures[serial]?.retryAt ?? .distantPast) { return false }
        let attempt = wirelessGeneration
        if endpointFailures[serial]?.bridgeFirst == true {
            if await connectThroughLocalBridge(endpoint, client: client, generation: generation, knownWireless: true) {
                return true
            }
            if attempt != wirelessGeneration || !reconnectStillAllowed(generation) { return true }
            if let failure = endpointFailures[serial], failure.retryAt > Date() { return false }
        }
        do {
            _ = try await client.connectKnownWireless(endpoint: endpoint, deviceID: identity)
            guard reconnectStillAllowed(generation) else { return true }
            try await rememberVerifiedEndpoint(endpoint, deviceID: identity)
            let refreshed = try await client.devices()
            guard reconnectStillAllowed(generation) else { return true }
            guard refreshed.contains(where: { $0.serial == serial && $0.isReady }) else {
                throw ProductError.notConnected
            }
            applyDeviceList(refreshed, verified: true)
            if selectedDevice?.transport != .usb { selectProvenLocalRoute(serial: serial) }
            endpointFailures[serial] = nil
            return true
        } catch {
            guard reconnectStillAllowed(generation), attempt == wirelessGeneration else { return true }
            if error.localizedDescription.localizedCaseInsensitiveContains("No route to host"),
                await connectThroughLocalBridge(endpoint, client: client, generation: generation, knownWireless: true)
            {
                return true
            }
            guard reconnectStillAllowed(generation) else { return true }
            guard attempt == wirelessGeneration else { return true }
            rememberFailure(serial, error: error, initial: 1, limit: 30)
            return false
        }
    }

    func reconnectSavedEndpointIfNeeded() async {
        guard !stopped, !phoneHeld, connectionPermitted, localRoutingPermitted,
            let adbURL = tool(.adb).executableURL
        else { return }
        if reconnecting {
            reconnectPending = true
            return
        }
        reconnecting = true
        defer {
            reconnecting = false
            if reconnectPending {
                reconnectPending = false
                Task { [weak self] in await self?.reconnectSavedEndpointIfNeeded() }
            } else {
                scheduleFailedEndpointRetry()
            }
        }
        let generation = mainGeneration
        let client = ADBClient(executableURL: adbURL, runner: runner)
        if !monitoring, await recoverUnregisteredUSB(client: client, generation: generation) { return }
        guard !usesForeignADB, autoReconnectEnabled || automaticRouting else { return }
        if mainDeviceID == nil, (!legacyTCPIPAllowed || phoneAuthorizationRequired),
            hasUsableUSBRoute() || devices.contains(where: { $0.transport == .usb && isMainLocalDevice($0) })
        {
            return
        }
        let savedRoutes = (mainSerials ?? []).union(
            mainDeviceID.flatMap { adbRecovery.record(deviceID: $0) }?.routes ?? [])
        let attempt = wirelessGeneration
        if announcedServices.isEmpty, !retryCandidates.isEmpty,
            retryCandidates.allSatisfy({ route in
                guard let failure = endpointFailures[route] else { return false }
                return failure.unreachable && failure.retryAt > Date()
            }), !legacyListenerAllowed
        {
            return
        }
        retryCandidates.removeAll()
        let reported = advertisedEndpoint.flatMap { $0.port != 5555 && isOnAttachedLAN($0) ? $0 : nil }
        if let reported, let identity = mainDeviceID {
            if hasVerifiedWirelessRoute(matching: reported) { return }
            retryCandidates.insert(reported.description)
            if await reconnectWireless(reported, identity: identity, client: client, generation: generation) { return }
        }
        var tlsRoutes = savedRoutes.filter { $0.hasSuffix("._adb-tls-connect._tcp") }.sorted()
        let announcements = announcedServices
        announcedServices.removeAll()
        let discovered = runner.adbServiceDiscovery == nil ? nil : await client.discoveredWirelessServices()
        guard reconnectStillAllowed(generation), attempt == wirelessGeneration else { return }
        let savedHosts = Set(savedRoutes.compactMap { NetworkEndpoint.parse($0)?.host })
        var matchedEndpointLAN: [String: Bool] = [:]
        func isSavedCandidate(_ record: ADBDiscoveredService) -> Bool {
            if savedRoutes.contains(where: { record.matches(serial: $0) }) { return true }
            guard mainDeviceID != nil, record.type == "_adb-tls-connect._tcp",
                savedHosts.contains(record.endpoint.host)
            else { return false }
            if let attached = matchedEndpointLAN[record.endpoint.description] { return attached }
            let attached = isOnAttachedLAN(record.endpoint)
            matchedEndpointLAN[record.endpoint.description] = attached
            return attached
        }
        let matched = discovered?.filter(isSavedCandidate) ?? []
        for record in matched where announcements.contains(record.instance) {
            endpointFailures[record.name] = nil
            endpointFailures[record.endpoint.description] = nil
        }
        let ipv6Only = matched.contains { !$0.supportsConnection } && !matched.contains { $0.supportsConnection }
        if unsupportedADBNetwork != ipv6Only { unsupportedADBNetwork = ipv6Only }
        let discovery = discovered?.filter(\.supportsConnection)
        if let discovery {
            verifiedBonjourEndpoints = verifiedBonjourEndpoints.filter { service, endpoint in
                let matches = discovery.filter { $0.name == service && $0.type == "_adb-tls-connect._tcp" }
                return matches.contains { $0.endpoint == endpoint }
            }
            let fresh = matched.filter(\.supportsConnection).map(\.name)
            tlsRoutes = Array(Set(fresh)).sorted()
            endpointFailures = endpointFailures.filter { route, _ in
                !route.hasSuffix("._adb-tls-connect._tcp") || tlsRoutes.contains(route)
            }
        }
        for service in tlsRoutes.prefix(3) {
            let announcedEndpoints = discovery?.filter { $0.name == service && $0.type == "_adb-tls-connect._tcp" }.map(
                \.endpoint)
            if devices.contains(where: {
                guard $0.isReady && ($0.serial == service || verifiedBonjourRoutes[$0.serial] == service) else {
                    return false
                }
                guard let announcedEndpoints else { return true }
                return verifiedNetworkEndpoint($0.serial).map(announcedEndpoints.contains) == true
            }) {
                return
            }
            guard reconnectStillAllowed(generation) else { return }
            let matches = (discovery ?? []).filter { $0.name == service && $0.type == "_adb-tls-connect._tcp" }
            let record = matches.count == 1 ? matches.first : nil
            let route = record?.endpoint.description ?? service
            retryCandidates.insert(route)
            if Date() < (endpointFailures[route]?.retryAt ?? .distantPast) { continue }
            if let record, endpointFailures[route]?.bridgeFirst == true, matched.contains(record) {
                if await connectThroughLocalBridge(
                    record.endpoint, client: client, generation: generation,
                    tlsService: service, discoveredService: record)
                {
                    return
                }
                guard reconnectStillAllowed(generation), attempt == wirelessGeneration else { return }
                if let failure = endpointFailures[route], failure.retryAt > Date() { continue }
            }
            do {
                let actual: String
                if let identity = mainDeviceID {
                    actual = try await client.connectKnownWireless(
                        service: service, deviceID: identity, discovered: discovery)
                    guard reconnectStillAllowed(generation) else { throw ProductError.changedDevice }
                    if !savedRoutes.contains(service) { try await onVerifiedWirelessRoute?(identity, service) }
                    guard reconnectStillAllowed(generation) else { throw ProductError.changedDevice }
                } else {
                    guard let record else { throw ConnectionEngineError.addressNotFound }
                    actual = try await client.connectWirelessTLS(record)
                }
                let refreshed = try await client.devices()
                guard reconnectStillAllowed(generation) else { return }
                let announcement = authenticatedBonjourService(actual, service: service, discovery: discovery)
                guard
                    let listed = refreshed.first(where: { $0.serial == actual && $0.isReady })
                        ?? announcement.flatMap({ _ in refreshed.first(where: { $0.serial == service && $0.isReady }) })
                else { throw ProductError.notConnected }
                rememberBonjourRoute(actual, service: service, endpoint: announcement?.endpoint)
                applyDeviceList(refreshed, verified: true)
                if selectedDevice?.transport != .usb { selectProvenLocalRoute(serial: listed.serial) }
                if let identity = mainDeviceID {
                    adbRecovery.verified(
                        deviceID: identity, serial: actual, transport: .network,
                        service: announcement)
                }
                endpointFailures[route] = nil
                return
            } catch {
                guard reconnectStillAllowed(generation), attempt == wirelessGeneration else { return }
                if error.localizedDescription.localizedCaseInsensitiveContains("No route to host") {
                    for candidate in matches where matched.contains(candidate) && isOnAttachedLAN(candidate.endpoint) {
                        if await connectThroughLocalBridge(
                            candidate.endpoint, client: client, generation: generation, tlsService: service,
                            discoveredService: candidate)
                        {
                            return
                        }
                    }
                }
                guard reconnectStillAllowed(generation) else { return }
                guard attempt == wirelessGeneration else { return }
                rememberFailure(route, error: error, initial: 0.5, limit: 5)
            }
        }
        if let identity = mainDeviceID {
            if hasVerifiedWirelessRoute() { return }
            let endpoints = savedRoutes.sorted().compactMap { NetworkEndpoint.parse($0) }
                .filter { $0.port != 5555 && $0 != reported && isOnAttachedLAN($0) }
            retryCandidates.formUnion(endpoints.map(\.description))
            let start = endpoints.isEmpty ? 0 : savedEndpointCursor % endpoints.count
            let candidates = (0..<min(3, endpoints.count)).map { endpoints[(start + $0) % endpoints.count] }
            savedEndpointCursor = endpoints.isEmpty ? 0 : (start + candidates.count) % endpoints.count
            for endpoint in candidates {
                if await reconnectWireless(endpoint, identity: identity, client: client, generation: generation) {
                    return
                }
            }
        }
        guard localRoutingPermitted, legacyListenerAllowed else { return }
        if mainRouteSettled { return }
        if let usb = devices.first(where: { $0.isReady && $0.transport == .usb && belongsToMain($0) }),
            let endpoint = try? await client.wirelessEndpoint(serial: usb.serial, port: wirelessPort),
            generation == mainGeneration
        {
            advertisedEndpoint = endpoint
            if automaticRouting, wirelessBootstrapEnabled, legacyListenerAllowed, let mainDeviceID {
                do {
                    let port = try await runner.run(
                        executableURL: adbURL,
                        arguments: ["-s", usb.serial, "shell", "getprop", "service.adb.tcp.port"])
                    guard generation == mainGeneration else { return }
                    if port.exitCode == 0,
                        port.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) != String(wirelessPort)
                    {
                        let identity: ProductStatus = try await client.product(
                            ProductRequest(action: "status", target: mainDeviceID), serial: usb.serial)
                        guard generation == mainGeneration, identity.deviceID == mainDeviceID else { return }
                        _ = try await client.enableTCPIP(
                            serial: usb.serial, port: wirelessPort, allowUnencrypted: legacyListenerAllowed)
                        try await Task.sleep(
                            for: .milliseconds(ConnectionEnginePolicy.Discovery.listenerSettleMilliseconds))
                    }
                } catch { return }
            }
        }
        guard reconnectStillAllowed(generation), legacyListenerAllowed else { return }
        let saved = (mainSerials ?? []).filter(PairedDevice.isPersistentNetworkADBRoute)
            .sorted().compactMap { NetworkEndpoint.parse($0) }
        var seen = Set<String>()
        let candidates = ([advertisedEndpoint, NetworkEndpoint.parse(endpointInput)].compactMap { $0 } + saved)
            .filter { candidate in
                guard seen.insert(candidate.description).inserted,
                    PairedDevice.isPersistentNetworkADBRoute(candidate.description)
                else { return false }
                return isOnAttachedLAN(candidate)
                    && (Date() >= (endpointFailures[candidate.description]?.retryAt ?? .distantPast)
                        || (endpointFailures[candidate.description]?.unreachable != true && screenRequested()
                            && Date().timeIntervalSince(
                                endpointFailures[candidate.description]?.attemptedAt ?? .distantPast)
                                >= ConnectionEnginePolicy.Discovery.screenRetrySeconds))
                    && !devices.contains { $0.serial == candidate.description && $0.isReady && belongsToMain($0) }
            }
        for endpoint in candidates {
            guard reconnectStillAllowed(generation), legacyListenerAllowed, attempt == wirelessGeneration else {
                return
            }
            if endpointFailures[endpoint.description]?.bridgeFirst == true {
                if await connectThroughLocalBridge(endpoint, client: client, generation: generation) { return }
                guard reconnectStillAllowed(generation), legacyListenerAllowed, attempt == wirelessGeneration else {
                    return
                }
                if let failure = endpointFailures[endpoint.description], failure.retryAt > Date() { continue }
            }
            do {
                _ = try await client.connect(to: endpoint)
                guard reconnectStillAllowed(generation), legacyListenerAllowed else { return }
                if let mainDeviceID {
                    let status: ProductStatus = try await client.product(
                        ProductRequest(action: "status", target: mainDeviceID), serial: endpoint.description)
                    guard reconnectStillAllowed(generation), legacyListenerAllowed else { return }
                    guard status.deviceID == mainDeviceID else { throw ProductError.changedDevice }
                    try await rememberVerifiedEndpoint(endpoint, deviceID: mainDeviceID)
                } else if let mainSerials, !mainSerials.contains(endpoint.description) {
                    continue
                }
                let refreshed = try await client.devices()
                guard reconnectStillAllowed(generation), legacyListenerAllowed else { return }
                applyDeviceList(refreshed, verified: true)
                endpointFailures[endpoint.description] = nil
                selectReconnectedDevice(endpoint)
                return
            } catch {
                guard reconnectStillAllowed(generation), legacyListenerAllowed else { return }
                if error.localizedDescription.localizedCaseInsensitiveContains("No route to host"),
                    await connectThroughLocalBridge(endpoint, client: client, generation: generation)
                {
                    return
                }
                guard attempt == wirelessGeneration else { return }
                rememberFailure(
                    endpoint.description, error: error, initial: 1,
                    limit: ConnectionEnginePolicy.Discovery.maximumEndpointRetrySeconds)
            }
        }
        if !candidates.isEmpty, devices.allSatisfy({ !$0.isReady }) {
            activity.note(L10n.render("Wi-Fi 자동 재연결 대기 중"))
        }
    }

    private func scheduleFailedEndpointRetry() {
        endpointRetryTask?.cancel()
        endpointRetryTask = nil
        guard !usesForeignADB, monitoring, !stopped, !phoneHeld, connectionPermitted,
            unauthorizedMainDevice(in: devices, over: .network) == nil,
            autoReconnectEnabled || automaticRouting,
            !hasUsableUSBRoute(),
            !devices.contains(where: {
                $0.transport == .usb && $0.authorization != .unauthorized && isMainLocalDevice($0)
            })
        else { return }
        if hasVerifiedWirelessRoute(matching: advertisedEndpoint) { return }
        let routes =
            mainRouteSettled
            ? retryCandidates
            : (mainSerials ?? [])
                .union([endpointInput, advertisedEndpoint?.description ?? ""])
                .union(mainDeviceID.flatMap { adbRecovery.record(deviceID: $0) }?.routes ?? [])
                .union(retryCandidates)
        let retryAt = endpointFailures.filter { route, _ in
            guard routes.contains(route) else { return false }
            if route.hasSuffix("._adb-tls-connect._tcp") { return true }
            guard localRoutingPermitted, let endpoint = NetworkEndpoint.parse(route), isOnAttachedLAN(endpoint) else {
                return false
            }
            return
                (mainDeviceID != nil && (mainSerials?.contains(route) == true || retryCandidates.contains(route))
                && endpoint.port != 5555)
                || (legacyTCPIPAllowed && !phoneAuthorizationRequired)
        }.values.map(\.retryAt).min()
        if retryAt == nil, devices.contains(where: { $0.transport == .network && isMainLocalDevice($0) }) { return }
        let hasHints = mainDeviceID.flatMap { adbRecovery.record(deviceID: $0) } != nil
        guard let retryAt = retryAt ?? (hasHints && localRoutingPermitted ? Date().addingTimeInterval(30) : nil) else {
            return
        }
        let generation = mainGeneration
        let sleep = monitorSleep
        endpointRetryTask = Task { [weak self] in
            do { try await sleep(.seconds(max(0, retryAt.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled, self?.mainGeneration == generation else { return }
            self?.endpointRetryTask = nil
            self?.requestConnectionCheck()
        }
    }

    private func reconnectStillAllowed(_ generation: UUID, manual: Bool = false) -> Bool {
        !usesForeignADB && !stopped && !phoneHeld && generation == mainGeneration && connectionPermitted
            && localRoutingPermitted
            && (manual || autoReconnectEnabled || automaticRouting)
    }

    private func connectThroughLocalBridge(
        _ upstream: NetworkEndpoint, client: ADBClient, generation: UUID,
        tlsService: String? = nil, discoveredService: ADBDiscoveredService? = nil,
        knownWireless: Bool = false, manual: Bool = false
    ) async -> Bool {
        let known =
            knownWireless && upstream.port != 5555 && PairedDevice.isPersistentNetworkADBRoute(upstream.description)
        func allowed() -> Bool {
            reconnectStillAllowed(generation, manual: manual) && (tlsService != nil || known || legacyListenerAllowed)
        }
        guard allowed(), let identity = mainDeviceID,
            isOnAttachedLAN(upstream)
        else { return false }
        let attempt = wirelessGeneration
        let bridge = localBridgeFactory(upstream) { [weak self] id in await self?.localBridgeStopped(id) }
        var endpoint: NetworkEndpoint?
        do {
            let local = try await bridge.start()
            endpoint = local
            guard allowed(), !Task.isCancelled, attempt == wirelessGeneration else { throw CancellationError() }
            _ = try await client.connect(to: local)
            let status: ProductStatus = try await client.product(
                ProductRequest(action: "status", target: identity),
                serial: local.description, timeout: ConnectionEnginePolicy.Discovery.bootstrapTimeout)
            guard allowed(), status.deviceID == identity else { throw ProductError.changedDevice }
            let refreshed = try await client.devices()
            guard await bridge.isAlive, allowed(),
                refreshed.contains(where: { $0.serial == local.description && $0.isReady })
            else { throw ProductError.notConnected }
            if let tlsService {
                try await onVerifiedWirelessRoute?(identity, tlsService)
            } else {
                try await onVerifiedWirelessRoute?(identity, upstream.description)
            }
            guard await bridge.isAlive, allowed() else { throw ProductError.changedDevice }
            if let tlsService {
                rememberBonjourRoute(local.description, service: tlsService, endpoint: upstream)
            } else {
                mainSerials?.insert(upstream.description)
                endpointInput = upstream.description
            }
            localBridges[local.description] = LocalBridge(
                upstream: upstream, deviceID: identity, tlsService: tlsService,
                knownWireless: tlsService == nil && known, bridge: bridge)
            adbRecovery.verified(
                deviceID: identity, serial: upstream.description,
                transport: .network, service: discoveredService)
            endpointFailures[upstream.description] = nil
            if let tlsService { endpointFailures[tlsService] = nil }
            applyDeviceList(refreshed, verified: true)
            if selectedDevice?.transport != .usb { selectProvenLocalRoute(serial: local.description) }
            Task { await ProductDiagnostics.shared.record("connection.localLANBridge") }
            return true
        } catch {
            if case LocalADBTunnel.Failure.unreachable = error, allowed(), !manual, attempt == wirelessGeneration {
                let route = upstream.description
                endpointFailures[route] = .init(
                    previous: endpointFailures[route], now: Date(), initial: 1, limit: 30,
                    unreachable: true, bridgeFirst: true)
            }
            await bridge.stop()
            if let endpoint, let adbURL = tool(.adb).executableURL {
                _ = try? await runner.run(executableURL: adbURL, arguments: ["disconnect", endpoint.description])
            }
            return false
        }
    }

    private func localBridgeStopped(_ id: UUID) {
        guard let entry = localBridges.first(where: { $0.value.bridge.id == id }) else { return }
        retireUnresponsiveLocalBridge(entry.key)
        onLocalRoutesChanged?()
        requestConnectionCheck()
    }

    private func rememberVerifiedEndpoint(_ endpoint: NetworkEndpoint, deviceID: String) async throws {
        let generation = mainGeneration
        guard mainDeviceID == deviceID else { throw ProductError.changedDevice }
        guard endpoint.port != 5555 || legacyListenerAllowed else { throw ConnectionEngineError.insecureProvisioning }
        try await onVerifiedWirelessRoute?(deviceID, endpoint.description)
        guard mainGeneration == generation, mainDeviceID == deviceID, endpoint.port != 5555 || legacyListenerAllowed
        else { throw ProductError.changedDevice }
        verifiedPairedEndpoints.insert(endpoint.description)
        mainSerials?.insert(endpoint.description)
        endpointInput = endpoint.description
        adbRecovery.verified(deviceID: deviceID, serial: endpoint.description, transport: .network)
    }

    private func recoverUnregisteredUSB(client: ADBClient, generation: UUID, serial: String? = nil) async -> Bool {
        guard !phoneHeld, !devicesAreStale, let identity = mainDeviceID, let persist = onVerifiedUSBRoute else {
            return false
        }
        let candidates = devices.filter {
            isUnverifiedUSB($0) && (serial == nil || serial == $0.serial)
                && (usbProbes[$0.serial]?.next ?? 0) <= verificationNow()
        }.sorted { $0.serial < $1.serial }
        return await withTaskGroup(of: (AndroidDevice, Result<ProductStatus, Error>).self) { group in
            defer { group.cancelAll() }
            for candidate in candidates {
                group.addTask {
                    do {
                        let status: ProductStatus = try await client.product(
                            ProductRequest(action: "status", target: identity), serial: candidate.serial)
                        return (candidate, .success(status))
                    } catch { return (candidate, .failure(error)) }
                }
            }
            for await (candidate, result) in group {
                let status: ProductStatus
                switch result {
                case .success(let value): status = value
                case .failure(let error):
                    guard !Task.isCancelled, !stopped, generation == mainGeneration, connectionPermitted,
                        localRoutingPermitted, !phoneHeld
                    else { return false }
                    ProductDiagnostics.shared.recordFailure(error, connectionStage: .usbRecovery)
                    switch ConnectionFailure.classify(error) {
                    case .unsupported, .authentication: usbProbes[candidate.serial] = (verificationNow() + 30, 0)
                    default: break
                    }
                    continue
                }
                guard !stopped, !Task.isCancelled, !devicesAreStale, generation == mainGeneration, connectionPermitted,
                    localRoutingPermitted,
                    mainDeviceID == identity
                else { return false }
                guard status.deviceID == identity else {
                    rejectedUSB.insert(candidate.serial)
                    continue
                }
                guard
                    devices.contains(where: {
                        $0.serial == candidate.serial && $0.isReady
                            && RelayIdentity.current.allowsSetupTransport($0.transport)
                            && PairedDevice.isPersistentADBRoute($0.serial) && !belongsToMain($0)
                    })
                else { return false }
                usbProbes[candidate.serial] = nil
                verifiedUSBSerials.insert(candidate.serial)
                do {
                    try await persist(identity, candidate.serial)
                } catch {
                    if generation == mainGeneration { verifiedUSBSerials.remove(candidate.serial) }
                    return false
                }
                guard !stopped, !Task.isCancelled, !devicesAreStale, generation == mainGeneration, connectionPermitted,
                    localRoutingPermitted,
                    mainDeviceID == identity,
                    devices.contains(where: {
                        $0.serial == candidate.serial && $0.isReady
                            && RelayIdentity.current.allowsSetupTransport($0.transport)
                    })
                else { return false }
                mainSerials?.insert(candidate.serial)
                verifiedUSBSerials.insert(candidate.serial)
                normalizeSelection()
                if !usesForeignADB {
                    adbRecovery.verified(deviceID: identity, serial: candidate.serial, transport: .usb)
                }
                onLocalRoutesChanged?()
                activity.note(L10n.render("USB 연결 확인됨, \(candidate.displayName)"))
                return true
            }
            return false
        }
    }

    private func selectReconnectedDevice(_ endpoint: NetworkEndpoint) {
        guard let device = devices.first(where: { $0.serial == endpoint.description && $0.isReady }) else { return }
        if selectedDevice?.isReady != true { selectedDeviceID = device.id }
        activity.note(L10n.render("Wi-Fi 자동 재연결됨, \(endpoint.description)"))
    }
}

private enum ConnectionInputError: LocalizedError {
    case invalidEndpoint
    case legacyPortOff
    case adbUnavailable
    case usbDeviceRequired

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: L10n.render("주소 형식이 올바르지 않아요. 예: 192.168.0.12:37123")
        case .legacyPortOff: L10n.render("5555번 포트는 고급 설정의 ‘기존 Wi-Fi ADB 허용’을 켜야 쓸 수 있어요.")
        case .adbUnavailable: L10n.render("ADB를 찾지 못했어요.")
        case .usbDeviceRequired: L10n.render("USB로 연결된 장치를 먼저 선택하세요.")
        }
    }
}
