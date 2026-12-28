import Foundation

public struct PairedDevice: Codable, Equatable, Identifiable, Sendable {
    public static let nameLimit = 80
    public struct Identity: Codable, Equatable, Sendable {
        public let deviceID: String
        public let pairingID: String
        public init(deviceID: String, pairingID: String) {
            self.deviceID = deviceID
            self.pairingID = pairingID
        }
    }
    public let id: String
    public var deviceID: String?
    public var name: String
    public var adbSerials: [String]
    public var bluetoothID: String?
    public var wirelessBootstrapEnabled: Bool?
    public var configuration: RelayConnectionConfiguration
    public var pairingID: String?
    public var minimumPeerProtocol: Int?
    public var cleanupPending: Bool?
    public var macRelayURL: URL?
    public var relayProtocolVersion: Int?
    public var relayEnrollmentGeneration: Int64?
    public private(set) var replacedIdentities: [Identity]?

    fileprivate mutating func replace(_ previous: PairedDevice) {
        var replaced = previous.replacedIdentities ?? []
        if let old = previous.deviceID,
            let pairing = try? RelayPairingCredentials(device: previous, commitFloor: { _ in }).pairingID
        {
            replaced.removeAll { $0.deviceID == old }
            replaced.append(Identity(deviceID: old, pairingID: pairing))
        }
        replaced.removeAll { $0.deviceID == deviceID }
        replacedIdentities = replaced.isEmpty ? nil : replaced
    }

    public init(
        id: String = UUID().uuidString, deviceID: String?, name: String,
        adbSerials: [String] = [], bluetoothID: String? = nil,
        configuration: RelayConnectionConfiguration, wirelessBootstrapEnabled: Bool = false,
        pairingID: String? = nil, minimumPeerProtocol: Int? = nil
    ) {
        self.id = id
        self.deviceID = deviceID
        self.name = name
        self.adbSerials = adbSerials.filter(Self.isPersistentADBRoute)
        self.bluetoothID = bluetoothID
        self.configuration = configuration
        self.wirelessBootstrapEnabled = wirelessBootstrapEnabled
        self.pairingID = pairingID
        self.minimumPeerProtocol = minimumPeerProtocol
    }

    public static func isPersistentADBRoute(_ serial: String) -> Bool {
        if RelayIdentity.current.permitsEmulator(serial: serial) { return true }
        return !serial.isEmpty && !serial.hasPrefix("127.0.0.1:") && !serial.hasPrefix("localhost:")
            && !serial.hasPrefix("[::1]:") && !serial.hasPrefix("emulator-")
    }

    public func matches(serial: String) -> Bool {
        adbSerials.contains { $0 == serial || ADBDiscoveredService.hardwareSerial(from: $0) == serial }
    }

    public static func isPersistentNetworkADBRoute(_ serial: String) -> Bool {
        isPersistentADBRoute(serial)
            && ((serial.contains(":") && NetworkEndpoint.parse(serial) != nil)
                || serial.hasSuffix("._adb-tls-connect._tcp"))
    }
}

public enum PairedDeviceMode: String, Codable, CaseIterable, Sendable {
    case normal, test
    public var title: String { self == .normal ? L10n.render("일반") : L10n.render("테스트") }
}

public struct PairedDevices: Codable, Equatable, Sendable {
    public private(set) var devices: [PairedDevice] = []
    public private(set) var mainID: String?
    public private(set) var testDeviceID: String?
    private var testModeEnabled: Bool?
    public private(set) var pendingProvisioning: [PairedDevice]?
    public init() {}
    public var mode: PairedDeviceMode { testModeEnabled == true ? .test : .normal }
    public var normal: PairedDevice? { devices.first { $0.id == mainID } }
    public var test: PairedDevice? { devices.first { $0.id == testDeviceID && $0.id != mainID } }
    public var main: PairedDevice? {
        let selected = mode == .test ? test : normal
        return selected?.cleanupPending == true ? nil : selected
    }

    public mutating func setMode(_ mode: PairedDeviceMode) {
        testModeEnabled = mode == .test
    }

    public mutating func assign(_ id: String?, to role: PairedDeviceMode) throws {
        guard id == nil || devices.contains(where: { $0.id == id }) else { throw ProductError.changedDevice }
        let other = role == .normal ? testDeviceID : mainID
        guard id == nil || id != other else { throw ProductError.changedDevice }
        if role == .normal { mainID = id } else { testDeviceID = id }
    }

    public init(legacy: RelayConnectionConfiguration) {
        let device = PairedDevice(deviceID: nil, name: L10n.render("기존 폰"), configuration: legacy)
        devices = [device]
        mainID = device.id
    }

    @discardableResult public mutating func register(_ device: PairedDevice, makeMain: Bool) -> String {
        if let index = devices.firstIndex(where: {
            $0.id == device.id || (device.deviceID != nil && $0.deviceID == device.deviceID)
        }) {
            let previous = devices[index]
            devices[index] = PairedDevice(
                id: previous.id, deviceID: device.deviceID, name: device.name,
                adbSerials: Array(Set(previous.adbSerials + device.adbSerials)).sorted(),
                bluetoothID: device.bluetoothID ?? previous.bluetoothID, configuration: device.configuration,
                wirelessBootstrapEnabled: previous.wirelessBootstrapEnabled == true
                    || device.wirelessBootstrapEnabled == true,
                pairingID: device.pairingID
                    ?? (previous.configuration == device.configuration ? previous.pairingID : nil),
                minimumPeerProtocol: previous.configuration == device.configuration
                    ? max(previous.minimumPeerProtocol ?? 1, device.minimumPeerProtocol ?? 1)
                    : device.minimumPeerProtocol)
            devices[index].macRelayURL =
                device.macRelayURL ?? (previous.configuration == device.configuration ? previous.macRelayURL : nil)
            devices[index].relayProtocolVersion =
                device.relayProtocolVersion
                ?? (previous.configuration == device.configuration ? previous.relayProtocolVersion : nil)
            devices[index].relayEnrollmentGeneration =
                device.relayEnrollmentGeneration
                ?? (previous.configuration == device.configuration ? previous.relayEnrollmentGeneration : nil)
            devices[index].replace(previous)
            if makeMain { activateRegistered(previous.id) }
            return previous.id
        }
        devices.append(device)
        if makeMain { activateRegistered(device.id) }
        return device.id
    }

    public func replacedIdentities(of id: String) -> [PairedDevice.Identity] {
        let active = Set(devices.compactMap(\.deviceID))
        return devices.first { $0.id == id }?.replacedIdentities?.filter { !active.contains($0.deviceID) } ?? []
    }

    public mutating func select(_ id: String?) throws {
        try assign(id, to: mode)
    }

    private mutating func activateRegistered(_ id: String) {
        if mode == .test {
            if id != mainID { testDeviceID = id }
        } else if id != testDeviceID {
            mainID = id
        }
    }

    public mutating func remove(_ id: String) {
        devices.removeAll { $0.id == id }
        pendingProvisioning?.removeAll { $0.id == id }
        if mainID == id { mainID = nil }
        if testDeviceID == id { testDeviceID = nil }
    }

    public mutating func stageProvisioning(_ device: PairedDevice) {
        var pending = pendingProvisioning ?? []
        pending.removeAll { $0.id == device.id }
        pending.append(device)
        pendingProvisioning = pending
    }

    public mutating func activateProvisioning(_ id: String, pairingID: String, deviceID: String) throws {
        guard
            let proposed = pendingProvisioning?.first(where: {
                $0.id == id && $0.pairingID == pairingID && $0.deviceID == deviceID
            })
        else { throw ProductError.changedDevice }
        register(proposed, makeMain: true)
        pendingProvisioning?.removeAll { $0.id == id }
    }

    public mutating func markCleanup(_ id: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].cleanupPending = true
        pendingProvisioning?.removeAll { $0.id == id }
    }

    public mutating func raiseProtocolFloor(
        _ id: String, configuration: RelayConnectionConfiguration,
        pairingID: String, minimum: Int
    ) throws {
        guard let index = devices.firstIndex(where: { $0.id == id }),
            devices[index].configuration == configuration, devices[index].cleanupPending != true,
            devices[index].pairingID == nil || devices[index].pairingID == pairingID,
            minimum == 2
        else { throw ProductError.changedDevice }
        devices[index].pairingID = pairingID
        devices[index].minimumPeerProtocol = max(devices[index].minimumPeerProtocol ?? 1, minimum)
    }

    public mutating func removeServers() throws {
        for index in devices.indices where !devices[index].configuration.localOnly {
            devices[index].configuration = try devices[index].configuration.withoutServer()
            devices[index].macRelayURL = nil
        }
    }

    public mutating func setMacRelayOrigin(_ origin: URL?, relayVersion: Int, for id: String) throws {
        guard let index = devices.firstIndex(where: { $0.id == id }), [1, 2].contains(relayVersion),
            origin == nil || RelayMacEndpoint.isLoopbackOrigin(origin!)
        else { throw ProductError.changedDevice }
        devices[index].macRelayURL = origin
        devices[index].relayProtocolVersion = relayVersion
    }

    public mutating func bind(_ id: String, deviceID: String, name: String) throws {
        guard let index = devices.firstIndex(where: { $0.id == id }),
            devices[index].deviceID == nil || devices[index].deviceID == deviceID,
            !devices.contains(where: { $0.id != id && $0.deviceID == deviceID })
        else { throw ProductError.changedDevice }
        devices[index].deviceID = deviceID
        if SavedWords.has(devices[index].name, for: "기존 휴대폰") { devices[index].name = name }
    }

    public mutating func rename(_ id: String, name: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        let bounded = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(PairedDevice.nameLimit))
        if !bounded.isEmpty { devices[index].name = bounded }
    }

    public mutating func setBluetooth(_ address: String?, for id: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].bluetoothID = address
    }

    public mutating func rememberWirelessRoute(_ serial: String, deviceID: String) throws {
        guard let index = devices.firstIndex(where: { $0.id == main?.id && $0.deviceID == deviceID }),
            PairedDevice.isPersistentNetworkADBRoute(serial)
        else { throw ProductError.changedDevice }
        let usb = devices[index].adbSerials.filter { !PairedDevice.isPersistentNetworkADBRoute($0) }
        let wireless = devices[index].adbSerials.filter {
            PairedDevice.isPersistentNetworkADBRoute($0) && $0 != serial
        }
        devices[index].adbSerials = usb + [serial] + Array(wireless.prefix(3))
    }

    public mutating func rememberUSBRoute(_ serial: String, deviceID: String) throws {
        guard let index = devices.firstIndex(where: { $0.id == main?.id && $0.deviceID == deviceID }),
            PairedDevice.isPersistentADBRoute(serial),
            !PairedDevice.isPersistentNetworkADBRoute(serial)
        else { throw ProductError.changedDevice }
        if !devices[index].adbSerials.contains(serial) {
            devices[index].adbSerials.append(serial)
        }
    }

    public mutating func enableWirelessBootstrap(deviceID: String) throws {
        guard let index = devices.firstIndex(where: { $0.id == main?.id && $0.deviceID == deviceID })
        else { throw ProductError.changedDevice }
        devices[index].wirelessBootstrapEnabled = true
    }

    public func accepts(deviceID: String) -> Bool {
        main?.deviceID == deviceID
    }
}
