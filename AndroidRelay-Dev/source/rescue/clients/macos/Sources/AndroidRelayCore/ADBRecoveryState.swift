import Foundation

public struct ADBPhoneRecoveryRecord: Codable, Equatable, Sendable {
    public var serial: String?
    public var mdnsInstance: String?
    public var lastAddress: String?
    public var lastPort: UInt16?
    public var lastTransport: String
    public var macKeyTrusted: Bool
    public var macTrustIdentity: String?
    public var routes: [String] {
        [
            serial, mdnsInstance.map { $0 + "._adb-tls-connect._tcp" },
            lastAddress.flatMap { host in lastPort.map { NetworkEndpoint(host: host, port: $0).description } },
        ]
        .compactMap { $0 }.filter(PairedDevice.isPersistentADBRoute)
    }
}

@MainActor public final class ADBRecoveryStore {
    private let defaults: UserDefaults
    private let key = "androidRelay.adbRecovery.v1"
    private let identity: () -> String?
    public init(defaults: UserDefaults, identity: @escaping () -> String? = { ADBServerStartupGate.trustIdentity() }) {
        self.defaults = defaults
        self.identity = identity
    }
    private var records: [String: ADBPhoneRecoveryRecord] {
        guard let data = defaults.data(forKey: key), data.count <= 131_072,
            let value = try? JSONDecoder().decode([String: ADBPhoneRecoveryRecord].self, from: data), value.count <= 64
        else { return [:] }
        return value
    }
    public func record(deviceID: String) -> ADBPhoneRecoveryRecord? {
        guard var record = records[deviceID] else { return nil }
        record.macKeyTrusted =
            record.macKeyTrusted && record.macTrustIdentity != nil
            && Self.keyIdentity(record.macTrustIdentity) == Self.keyIdentity(identity())
        return record
    }
    private static func keyIdentity(_ value: String?) -> String? {
        guard let value else { return nil }
        let fields = value.split(separator: ":", omittingEmptySubsequences: false)
        if fields.count == 5, Int32(fields[0]) != nil, UInt64(fields[1]) != nil,
            UInt64(fields[2]) != nil, UInt64(fields[3]) != nil, Double(fields[4]) != nil
        {
            return "key:" + fields.suffix(3).joined(separator: ":")
        }
        return value
    }
    public func authorizationLost(deviceID: String) {
        var values = records
        guard var record = values[deviceID], record.macKeyTrusted || record.macTrustIdentity != nil else { return }
        record.macKeyTrusted = false
        record.macTrustIdentity = nil
        values[deviceID] = record
        save(values)
    }
    public func remove(deviceID: String) {
        var values = records
        if values.removeValue(forKey: deviceID) != nil { save(values) }
    }
    public func retain(deviceIDs: Set<String>) {
        let current = records
        let keep = current.filter { deviceIDs.contains($0.key) }
        if keep.count != current.count { save(keep) }
    }
    public func verified(
        deviceID: String, serial: String, transport: DeviceTransport, service: ADBDiscoveredService? = nil
    ) {
        guard !deviceID.isEmpty, deviceID.utf8.count <= 256, PairedDevice.isPersistentADBRoute(serial) else { return }
        var values = records
        guard values[deviceID] != nil || values.count < 64 else { return }
        var value = values[deviceID] ?? ADBPhoneRecoveryRecord(lastTransport: transport.rawValue, macKeyTrusted: false)
        if transport == .usb { value.serial = serial }
        if let service, service.type == "_adb-tls-connect._tcp" {
            value.mdnsInstance = service.instance
            value.serial = service.hardwareSerial ?? value.serial
            value.lastAddress = service.endpoint.host
            value.lastPort = service.endpoint.port
        } else if let instance = ADBDeviceParser.tlsConnectInstance(serial) {
            value.mdnsInstance = instance
        } else if let endpoint = NetworkEndpoint.parse(serial), endpoint.port != 5555 {
            value.lastAddress = endpoint.host
            value.lastPort = endpoint.port
        }
        value.lastTransport = transport.rawValue
        value.macTrustIdentity = identity()
        value.macKeyTrusted = value.macTrustIdentity != nil
        guard values[deviceID] != value else { return }
        values[deviceID] = value
        save(values)
    }
    private func save(_ values: [String: ADBPhoneRecoveryRecord]) {
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
    }
}

public enum ADBDependentFeature: String, CaseIterable, Sendable {
    case legacyMirroring, screenCover, backgroundClipboard, phoneUtilities
}
public enum ADBUnavailabilityReason: String, Codable, Sendable {
    case wirelessDebuggingOff, phoneNotTrusted, serverConflict, usbHeldElsewhere
    case reconnecting, notConnected, featureDisabled, wifiOff, settingsPermissionRequired
    case debuggingPausedForApp
}
public enum ADBRecoveryAction: String, Sendable {
    case requestEnable, authorizePhone, closeConflictingApp, releaseUSB, waitForConnection, connectPhone, enableFeature,
        enableWiFi, grantOnPhone
}
public enum ADBFeatureAvailability: Equatable, Sendable {
    case available
    case unavailable(ADBUnavailabilityReason, ADBRecoveryAction)
    public static func evaluate(
        feature: ADBDependentFeature, connected: Bool, enabled: Bool,
        macRoute: Bool, phoneReady: Bool, trusted: Bool, wirelessEnabled: Bool?, serverConflict: Bool,
        usbMissing: Bool, canRequestEnable: Bool, foreignServer: Bool = false, pausedForApp: Bool = false
    ) -> Self {
        if !connected && serverConflict { return .unavailable(.serverConflict, .closeConflictingApp) }
        guard connected else { return .unavailable(.notConnected, .connectPhone) }
        guard enabled else { return .unavailable(.featureDisabled, .enableFeature) }
        if macRoute || (feature != .legacyMirroring && phoneReady) { return .available }
        if pausedForApp { return .unavailable(.debuggingPausedForApp, .waitForConnection) }
        if serverConflict { return .unavailable(.serverConflict, .closeConflictingApp) }
        if foreignServer && !trusted { return .unavailable(.phoneNotTrusted, .authorizePhone) }
        if usbMissing { return .unavailable(.usbHeldElsewhere, .releaseUSB) }
        if foreignServer { return .unavailable(.reconnecting, .connectPhone) }
        if wirelessEnabled == false {
            return .unavailable(.wirelessDebuggingOff, canRequestEnable ? .requestEnable : .grantOnPhone)
        }
        if !trusted { return .unavailable(.phoneNotTrusted, .authorizePhone) }
        return .unavailable(.reconnecting, .waitForConnection)
    }
}
