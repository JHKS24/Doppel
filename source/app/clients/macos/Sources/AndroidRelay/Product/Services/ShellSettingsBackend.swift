import AndroidRelayCore
import AppKit
import Foundation

struct ShellRouteSnapshot: Equatable {
    enum Path: String {
        case inactive, unknown, nativeLAN, nativeDirect, wssRelay, usb, sameWiFiTLS, sameWiFiLegacy, sameWiFiUnverified,
            publicRelay, localRelay, directUDP, relayedUDP
    }
    let control: Path
    let bulk: Path
    let screen: Path
    let productEncrypted: Bool
    let legacyMirrorUnencrypted: Bool
    let screenEncrypted: Bool
    init(
        control: Path, bulk: Path, screen: Path, productEncrypted: Bool,
        legacyMirrorUnencrypted: Bool, screenEncrypted: Bool = false
    ) {
        self.control = control
        self.bulk = bulk
        self.screen = screen
        self.productEncrypted = productEncrypted
        self.legacyMirrorUnencrypted = legacyMirrorUnencrypted
        self.screenEncrypted = screenEncrypted
    }
    static let disconnected = Self(
        control: .inactive, bulk: .inactive, screen: .inactive,
        productEncrypted: false, legacyMirrorUnencrypted: false)
    static func named(_ path: Path, onPhoneHotspot: Bool) -> String {
        let hotspot: [Path: String] = [
            .nativeLAN: "phoneHotspot", .sameWiFiTLS: "phoneHotspotTLS",
            .sameWiFiLegacy: "phoneHotspotLegacy", .sameWiFiUnverified: "phoneHotspotUnverified",
        ]
        return (onPhoneHotspot ? hotspot[path] : nil) ?? path.rawValue
    }
    static func path(_ value: String?) -> Path {
        switch value {
        case "native-lan-c2": .nativeLAN
        case "native-direct": .nativeDirect
        case "wss-relay": .wssRelay
        case "public-relay": .publicRelay
        case "loopback-relay": .localRelay
        case "webrtc-direct-udp": .directUDP
        case "webrtc-relay-udp": .relayedUDP
        case "disconnected": .inactive
        default: .unknown
        }
    }
    static func localPath(serial: String, ownedLegacyBridge: Bool, verifiedTLS: Bool = false) -> Path {
        if verifiedTLS { return .sameWiFiTLS }
        if ownedLegacyBridge { return .sameWiFiLegacy }
        if serial.hasSuffix("._adb-tls-connect._tcp") { return .sameWiFiTLS }
        if serial.contains(":"), NetworkEndpoint.parse(serial) != nil { return .sameWiFiUnverified }
        return .usb
    }
}

extension ProductRoot {
    func setLegacyWiFiAllowed(_ enabled: Bool) { connection.setLegacyTCPIPAllowed(enabled) }
    func resetInvalidSettings() { preferences.resetUnreadableSettings() }
    func setMacRelayOrigin(_ origin: URL?, relayVersion: Int, for profileID: String) async throws {
        try await pairings.update { value in
            guard value.devices.contains(where: { $0.id == profileID && $0.cleanupPending != true }) else {
                throw ProductError.changedDevice
            }
            try value.setMacRelayOrigin(origin, relayVersion: relayVersion, for: profileID)
        }
    }
    func configureRelayEnrollment(
        origin: URL, admissionKey: Data, client: RelayAdmissionClient = RelayAdmissionClient()
    ) throws {
        try mobileData.configureRelayEnrollment(origin: origin, admissionKey: admissionKey, client: client)
    }
    func routeSnapshot() async -> ShellRouteSnapshot {
        let epoch = mainEpoch
        let legacy: Bool
        if case .local(let serial) = service.screenRoute {
            legacy = connection.isLocalBridge(serial)
        } else {
            legacy = false
        }
        let snapshot = await service.shellRouteSnapshot(screenActive: mirror.state.isActive, ownedLegacyBridge: legacy)
        guard epoch == mainEpoch, service.isConnected else { return .disconnected }
        if let serial = mirror.directADBSerial {
            let path = ShellRouteSnapshot.localPath(
                serial: serial, ownedLegacyBridge: connection.isLocalBridge(serial),
                verifiedTLS: connection.isVerifiedTLSRoute(serial))
            return ShellRouteSnapshot(
                control: snapshot.control, bulk: snapshot.bulk, screen: path,
                productEncrypted: snapshot.productEncrypted, legacyMirrorUnencrypted: path == .sameWiFiLegacy,
                screenEncrypted: path == .sameWiFiTLS)
        }
        return snapshot
    }
}

@MainActor protocol GatewayScreenRouteProviding: AnyObject {
    func gatewayScreenPath() async -> GatewayPhysicalPath?
}
extension ScreenStreamSession: GatewayScreenRouteProviding {}

extension ProductService {
    func shellRouteSnapshot(
        screenActive: Bool, ownedLegacyBridge: Bool = false,
        screenProvider: (any GatewayScreenRouteProviding)? = nil
    ) async -> ShellRouteSnapshot {
        guard isConnected else { return .disconnected }
        let epoch = identityEpoch
        let transport = activeTransport
        let route = screenRoute
        if case .nativeLAN = route {
            return ShellRouteSnapshot(
                control: .nativeLAN, bulk: .nativeLAN, screen: screenActive ? .nativeLAN : .inactive,
                productEncrypted: true, legacyMirrorUnencrypted: false, screenEncrypted: screenActive)
        }
        if transport == .local, case .local(let serial) = route {
            let path = ShellRouteSnapshot.localPath(
                serial: serial, ownedLegacyBridge: ownedLegacyBridge,
                verifiedTLS: connection.isVerifiedTLSRoute(serial))
            return ShellRouteSnapshot(
                control: path, bulk: path, screen: screenActive ? path : .inactive,
                productEncrypted: true, legacyMirrorUnencrypted: false, screenEncrypted: screenActive)
        }
        let diagnostics = await transportDiagnostics()
        let physical = screenActive ? await (screenProvider ?? mobileData)?.gatewayScreenPath() : nil
        guard epoch == identityEpoch, isConnected, activeTransport == transport, screenRoute == route else {
            return .disconnected
        }
        let path: ShellRouteSnapshot.Path
        switch physical {
        case .directUDP: path = .directUDP
        case .relayedUDP: path = .relayedUDP
        case .publicRelay: path = .publicRelay
        case .localRelay: path = .localRelay
        case .localC2, .localNetworkC2, nil: path = .unknown
        }
        return ShellRouteSnapshot(
            control: ShellRouteSnapshot.path(diagnostics["controlRoute"]),
            bulk: ShellRouteSnapshot.path(diagnostics["bulkRoute"]), screen: screenActive ? path : .inactive,
            productEncrypted: true, legacyMirrorUnencrypted: false, screenEncrypted: screenActive && path != .unknown)
    }
}

extension MobileDataController {
    func invalidateRelayEnrollment(_ state: RelayEnrollmentAvailability) {
        relayEnrollmentOrigin = nil
        setRelayEnrollmentAvailability(state)
        let error: RelayAdmissionError
        switch state {
        case .relayUpdateRequired: error = .relayUpdateRequired
        case .unavailable(let reason): error = .unavailable(reason)
        default: error = .setupRequired
        }
        enrollPairing = { _ in throw error }
        revokePairing = { _, _ in throw error }
    }
    func revokeEnrolledPairing(_ configuration: RelayConnectionConfiguration, generation: Int64) async throws {
        guard !configuration.localOnly else { return }
        await refreshRelayEnrollment?()
        try Task.checkCancellation()
        let revision = relayEnrollmentRevision
        try await revokePairing(configuration, generation)
        guard revision == relayEnrollmentRevision else { throw RelayAdmissionError.unavailable(.hostChanged) }
    }
    func configureRelayEnrollment(
        origin: URL, admissionKey: Data, client: RelayAdmissionClient = RelayAdmissionClient()
    ) throws {
        guard RelayMacEndpoint.isLoopbackOrigin(origin), admissionKey.count == 32 else {
            throw RelayAdmissionError.insecureOrigin
        }
        var components = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        components.scheme = "http"
        let admissionOrigin = components.url!
        enrollPairing = { configuration in
            _ = try await client.submit(
                RelayAdmissionClient.enrollment(configuration), origin: admissionOrigin, admissionKey: admissionKey)
        }
        revokePairing = { configuration, generation in
            try await client.revoke(
                configuration, currentGeneration: generation, origin: admissionOrigin, admissionKey: admissionKey)
        }
        relayEnrollmentOrigin = origin
        setRelayEnrollmentAvailability(.ready)
    }
}

@MainActor final class ReceiveFolderSettings: ObservableObject {
    enum State: Equatable { case idle, loading, resolved(URL), failed }
    @Published private(set) var state = State.idle
    private var generation = UUID()
    private let resolve: (Bool) async throws -> URL
    init(
        resolve: @escaping (Bool) async throws -> URL = {
            try await ProductReceiveDestination.directoryAsync(creating: $0)
        }
    ) { self.resolve = resolve }
    func refresh(creating: Bool = false) async -> URL? {
        let token = UUID()
        generation = token
        state = .loading
        do {
            let url = try await resolve(creating)
            guard !Task.isCancelled, token == generation else { return nil }
            state = .resolved(url)
            return url
        } catch {
            if token == generation, !Task.isCancelled { state = .failed }
            return nil
        }
    }
    func open(_ opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }) async {
        if let url = await refresh(creating: true), !opener(url) { state = .failed }
    }
    func cancel() {
        generation = UUID()
        state = .idle
    }
}
