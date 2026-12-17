import AndroidRelayCore
import Foundation

struct DeveloperADBScreenTarget: Equatable, Sendable {
    let device: AndroidDevice
    let adbURL: URL
    let deviceID: String
    let generation: UUID
    let tlsService: ADBDiscoveredService
    let verifiedAt: ContinuousClock.Instant
}

struct DeveloperADBScreenWaiting: Error {}

@MainActor final class DeveloperADBScreenResolver {
    private let discover: (URL) async -> [ADBDiscoveredService]
    private let devices: (URL) async throws -> [AndroidDevice]
    private let connect: (URL, ADBDiscoveredService) async throws -> Void
    private let identity: (URL, String, ADBDiscoveredService) async throws -> String
    private let onLAN: (NetworkEndpoint) -> Bool
    private let now: () -> ContinuousClock.Instant

    init(
        discover: @escaping (URL) async -> [ADBDiscoveredService] = {
            await ADBClient(executableURL: $0, runner: LiveCommandRunner(timeout: 5)).discoveredWirelessServices()
        },
        devices: @escaping (URL) async throws -> [AndroidDevice] = {
            try await ADBClient(executableURL: $0, runner: LiveCommandRunner(timeout: 5)).devices()
        },
        connect: @escaping (URL, ADBDiscoveredService) async throws -> Void = { url, service in
            _ = try await ADBClient(executableURL: url, runner: LiveCommandRunner(timeout: 5)).connect(
                to: service.endpoint)
        },
        identity: @escaping (URL, String, ADBDiscoveredService) async throws -> String = { url, serial, record in
            let client = ADBClient(executableURL: url, runner: LiveCommandRunner(timeout: 5))
            if serial == record.name { return try await client.provisioningIdentity(serial: serial) }
            return try await client.provisioningIdentity(serial: serial, verifiedTLSService: record)
        }, onLAN: @escaping (NetworkEndpoint) -> Bool = LocalADBRoute.isOnAttachedLAN,
        now: @escaping () -> ContinuousClock.Instant = { .now }
    ) {
        self.discover = discover
        self.devices = devices
        self.connect = connect
        self.identity = identity
        self.onLAN = onLAN
        self.now = now
    }

    func prepare(
        adbURL: URL, deviceID: String, savedSerials: [String], generation: UUID,
        isCurrent: () -> Bool
    ) async throws -> DeveloperADBScreenTarget {
        try check(isCurrent)
        let discovered = await discover(adbURL)
        try check(isCurrent)
        let records = ADBDiscoveredService.union([discovered]).filter {
            $0.type == "_adb-tls-connect._tcp" && Self.normalInstance($0.instance)
                && LocalADBRoute.isPrivateAddress($0.endpoint.host) && onLAN($0.endpoint)
        }
        let ready = try await devices(adbURL)
        try check(isCurrent)
        let hardware = Set(savedSerials.compactMap(ADBDiscoveredService.hardwareSerial(from:)))
        let hosts = Set(savedSerials.compactMap { NetworkEndpoint.parse($0)?.host })
        let live = Set(ready.lazy.filter { $0.isReady && $0.transport == .network }.map(\.serial))
        let candidates = records.filter { record in
            if let id = record.hardwareSerial, hardware.contains(id) { return true }
            return (savedSerials.isEmpty || hosts.contains(record.endpoint.host))
                && (live.contains(record.endpoint.description) || live.contains(record.name))
        }
        guard candidates.count == 1, let record = candidates.first, onLAN(record.endpoint) else {
            throw DeveloperADBScreenWaiting()
        }
        var device = ready.first {
            $0.isReady && $0.transport == .network
                && ($0.serial == record.endpoint.description || $0.serial == record.name)
        }
        if device == nil {
            guard !savedSerials.isEmpty else { throw DeveloperADBScreenWaiting() }
            try await connect(adbURL, record)
            try check(isCurrent)
            let connected = try await devices(adbURL)
            try check(isCurrent)
            device = connected.first {
                $0.isReady && $0.transport == .network
                    && ($0.serial == record.endpoint.description || $0.serial == record.name)
            }
        }
        guard let device else { throw DeveloperADBScreenWaiting() }
        let actual = try await identity(adbURL, device.serial, record)
        try check(isCurrent)
        guard actual == deviceID, onLAN(record.endpoint) else { throw DeveloperADBScreenWaiting() }
        return DeveloperADBScreenTarget(
            device: device, adbURL: adbURL, deviceID: deviceID,
            generation: generation, tlsService: record, verifiedAt: now())
    }

    private func check(_ current: () -> Bool) throws {
        try Task.checkCancellation()
        guard current() else { throw CancellationError() }
    }
    private static func normalInstance(_ value: String) -> Bool {
        guard value.hasPrefix("adb-"), let split = value.dropFirst(4).lastIndex(of: "-") else { return false }
        let hardware = value[value.index(value.startIndex, offsetBy: 4)..<split]
        let nonce = value[value.index(after: split)...]
        return !hardware.isEmpty && hardware.utf8.count <= 128 && !nonce.isEmpty && nonce.utf8.count <= 64
            && hardware.allSatisfy { $0.isLetter || $0.isNumber }
            && nonce.allSatisfy { $0.isLetter || $0.isNumber }
    }
}

@MainActor final class DeveloperScreenReleaseBarrier {
    private(set) var token: UUID?
    private var retiredResources = false
    @discardableResult func begin() -> UUID {
        let next = UUID()
        token = next
        retiredResources = false
        return next
    }
    func resourcesRetired(token owner: UUID) { if token == owner { retiredResources = true } }
    func resolve(token owner: UUID, release: ScreenGuardReleaseActionState) -> Bool {
        guard token == owner else { return token == nil }
        guard retiredResources else { return false }
        switch release {
        case .none, .acknowledged:
            token = nil
            return true
        default: return false
        }
    }
}
