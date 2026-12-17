import AndroidRelayCore
import Foundation

final class PairedDeviceRepository: @unchecked Sendable {
    struct Snapshot: Sendable {
        let value: PairedDevices
        let revision: UInt64
    }
    private let lock = NSLock()
    private let persistence: any PairedDevicePersistence
    private let revokeApplicationConsent: @Sendable (String) throws -> Void
    private var value: PairedDevices?
    private var revision: UInt64 = 0
    private var cleanupFencedDevices = Set<String>()
    init(
        _ persistence: any PairedDevicePersistence,
        revokeApplicationConsent: @escaping @Sendable (String) throws -> Void = { _ in }
    ) {
        self.persistence = persistence
        self.revokeApplicationConsent = revokeApplicationConsent
    }

    func fencePairingForCleanup(_ devices: Set<String>) {
        lock.withLock { cleanupFencedDevices = devices }
    }

    func load(allowAuthenticationUI: Bool) throws -> Snapshot {
        try lock.withLock {
            var step = PairingLoadFailure.Step.savedDevices
            do {
                var saved: PairedDevices
                if let existing = try persistence.loadDevices(allowAuthenticationUI: allowAuthenticationUI) {
                    saved = existing
                } else {
                    step = .legacyConfiguration
                    if let legacy = try persistence.load(allowAuthenticationUI: allowAuthenticationUI) {
                        saved = PairedDevices(legacy: legacy)
                        step = .legacyMigration
                        try persistence.saveDevices(saved)
                    } else {
                        saved = PairedDevices()
                    }
                }
                step = .protocolFloors
                try mergeFloors(&saved)
                step = .applicationConsent
                if let previous = value { try revokeRetiredConsent(from: previous, to: saved) }
                value = saved
                revision &+= 1
                return Snapshot(value: saved, revision: revision)
            } catch { throw PairingLoadFailure(step: step, error: error) }
        }
    }

    func update(_ transform: @Sendable (inout PairedDevices) throws -> Void) throws -> Snapshot {
        try lock.withLock { try updateLocked(transform) }
    }

    private func updateLocked(_ transform: (inout PairedDevices) throws -> Void) throws -> Snapshot {
        guard let value else { throw ProductError.notConnected }
        var next = try persistence.loadDevices(allowAuthenticationUI: false) ?? value
        try mergeFloors(&next)
        try revokeRetiredConsent(from: value, to: next)
        let previous = next
        try transform(&next)
        for device in next.devices where device.deviceID.map(cleanupFencedDevices.contains) == true {
            guard
                previous.devices.contains(where: {
                    $0.id == device.id && $0.configuration == device.configuration && device.cleanupPending == true
                })
            else { throw V2Error.busy }
        }
        guard
            !(next.pendingProvisioning ?? []).contains(where: { $0.deviceID.map(cleanupFencedDevices.contains) == true }
            )
        else { throw V2Error.busy }
        try mergeFloors(&next)
        try revokeRetiredConsent(from: previous, to: next)
        if next != value {
            try persistence.saveDevices(next)
            self.value = next
            revision &+= 1
        }
        return Snapshot(value: next, revision: revision)
    }

    private func revokeRetiredConsent(from previous: PairedDevices, to next: PairedDevices) throws {
        for old in previous.devices where old.cleanupPending != true {
            let credentials = try RelayPairingCredentials(device: old, commitFloor: { _ in })
            if let replacement = next.devices.first(where: { $0.id == old.id && $0.cleanupPending != true }) {
                let current = try RelayPairingCredentials(device: replacement, commitFloor: { _ in })
                if credentials.pairingID == current.pairingID, credentials.psk == current.psk,
                    old.configuration.channelID == replacement.configuration.channelID
                {
                    continue
                }
            }
            try revokeApplicationConsent(credentials.pairingID)
        }
    }

    private func mergeFloors(_ devices: inout PairedDevices) throws {
        guard Set(devices.devices.map(\.id)).count == devices.devices.count else { throw V2Error.invalid }
        for device in devices.devices where device.cleanupPending != true {
            let identity = try RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID
            guard device.minimumPeerProtocol == nil || [1, 2].contains(device.minimumPeerProtocol!),
                UUID(uuidString: identity) != nil, identity == identity.lowercased()
            else { throw V2Error.invalid }
            let minimum = try persistence.minimumProtocol(for: device)
            if minimum == 2 {
                try devices.raiseProtocolFloor(
                    device.id, configuration: device.configuration,
                    pairingID: identity, minimum: minimum)
            }
        }
    }

    func remove(_ id: String, expectedPairingID: String? = nil) throws -> Snapshot {
        try lock.withLock {
            let marked = try updateLocked {
                if let device = $0.devices.first(where: { $0.id == id }), let expectedPairingID {
                    guard
                        try RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID
                            == expectedPairingID
                    else { throw ProductError.changedDevice }
                }
                $0.markCleanup(id)
            }
            guard let removed = marked.value.devices.first(where: { $0.id == id }) else { return marked }
            try persistence.forgetLegacy(matching: removed.configuration)
            return try updateLocked { $0.remove(id) }
        }
    }

    func snapshot() throws -> Snapshot {
        try lock.withLock {
            guard let value else { throw ProductError.notConnected }
            return Snapshot(value: value, revision: revision)
        }
    }

    func floorCommit(for device: PairedDevice, pairingID: String) -> @Sendable (Int) throws -> Void {
        { [self] minimum in
            _ = try update {
                guard
                    $0.devices.contains(where: {
                        $0.id == device.id && $0.configuration == device.configuration && $0.cleanupPending != true
                    })
                else {
                    throw ProductError.changedDevice
                }
                try persistence.persistMinimumProtocol(minimum, for: device)
                try $0.raiseProtocolFloor(
                    device.id, configuration: device.configuration,
                    pairingID: pairingID, minimum: minimum)
            }
        }
    }
}
