import CryptoKit
import Foundation
import Security

public enum V2Capabilities {
    public static let secure = "secureSessionV2"
    public static let readDelta = "readDeltaV1"
    public static let refusalNames = "refusalNamesV1"
    public static let trafficEpoch = "trafficKeyEpochV1"
    public static let macPermissionState = "macPermissionStateV1"
    public static let guardReasons = "remoteGuardReasonsV1"
    public static let relayControlSocket = "relayControlSocketV1"
    public static let reliableVideoLane = "reliableVideoLaneV1"
    public static let relayRebootstrap = "relayRebootstrapV1"
    public static let retainedSelfUpdate = "retainedSelfUpdateV2"
    public static let known: Set<String> = Set([
        PhoneNumberIdentityContract.capability, "phoneHoldV1", "remoteResumeV1", trafficEpoch, secure, relayRebootstrap,
        retainedSelfUpdate, "sequencedSnapshots", "pagedLists", "bulkV2", "relayPresence", "typedDiagnostics",
        "messageFieldsV2", "notificationFieldsV2", "notificationRetentionV1", "latencyProbeV1", "clipboardResultsV2",
        "bluetoothAudioV2", "callFieldsV2", "contactsRevisionV2", "mmsLimitsV2", "helperGatewayV2", "helperSyncV1",
        "helperSyncV1Minor1", "helperSyncV1Minor2", "remoteGuardV1", "screenAdaptationV1", "screenResolutionV1",
        "updateCleanupV1", "catalogFolderFailuresV1", "macControlV1", "macTrackpadV1", "macMediaV1",
        "macNotificationsV1", MacControlV2Adapter.doppCapability, MacControlV2Adapter.featureEnableCapability,
        "phoneMediaRangesV1", "contentSyncSettingsV1", PhoneControlContract.capability, PhoneADBUserEnable.capability,
        PhoneConnectionDebugging.capability, PhoneWirelessAdbRestoreConsent.capability, NativeLANPromotion.capability,
        "physicalRouteAttachmentV1", RealtimeScreenSignal.capability, GatewayRealtimeControl.capability,
        "compositedCaptureV1", InputCoordinateTrace.capability, ScreenVideoSuspension.capability,
        ScreenVideoSuspension.ownerCapability, IndependentH264.capability, ReverseScreenHost.capability,
        ReverseScreenHost.inputCapability, ReverseScreenHost.textCapability, "galaxyWebcamV1",
        RelayNativeReadySignal.capability, MacControlV2Adapter.quickControlsCapability,
    ])
    .union([
        PermissionRequestContract.capability, macPermissionState, MacFindContract.capability,
        MacControlV2Adapter.systemMediaCapability, MacControlV2Adapter.mediaArtworkCapability,
    ])
    .union([RawVideoBuffer.resumeCapability])
    .union(["helperSyncV1Minor3"])
    .union([GoogleScreenMediaSignal.bitrateCapability])
    .union([guardReasons, relayControlSocket, reliableVideoLane, readDelta, refusalNames])
    .union([DoppPhoneContract.capability, ClipboardHistoryContract.capability])
    public static func negotiate(mac: V2Hello, phone: V2Hello) throws -> [String] {
        try mac.validate()
        try phone.validate()
        guard mac.role == .mac, phone.role == .phone, mac.pairingID == phone.pairingID else { throw V2Error.invalid }
        guard max(mac.versions.min, phone.versions.min) <= 2,
            min(mac.versions.max, phone.versions.max) >= 2
        else { throw V2Error.unsupportedVersion }
        var values = Set(mac.capabilities).intersection(phone.capabilities).intersection(known)
            .subtracting(V2CapabilityOffer.extensionOnly)
        if let macExtended = mac.extendedCapabilities, let phoneExtended = phone.extendedCapabilities {
            values.formUnion(Set(macExtended).intersection(phoneExtended).intersection(known))
        }
        guard values.contains(secure) else { throw V2Error.capabilityRequired }
        guard
            !values.contains(RawVideoBuffer.resumeCapability)
                || values.isSuperset(of: ["helperGatewayV2", "screenAdaptationV1", "screenResolutionV1"])
        else { throw V2Error.capabilityRequired }
        guard !values.contains(MacControlV2Adapter.doppCapability) || values.contains("macControlV1") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(ClipboardHistoryContract.capability) || values.contains("macControlV1") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(MacControlV2Adapter.featureEnableCapability) || values.contains("macControlV1") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(MacFindContract.capability) || values.contains("macControlV1") else {
            throw V2Error.capabilityRequired
        }
        guard
            !values.contains(MacControlV2Adapter.systemMediaCapability)
                || values.isSuperset(of: [MacControlV2Adapter.capability, MacControlV2Adapter.mediaCapability])
        else { throw V2Error.capabilityRequired }
        guard
            !values.contains(MacControlV2Adapter.mediaArtworkCapability)
                || values.contains(MacControlV2Adapter.systemMediaCapability)
        else { throw V2Error.capabilityRequired }
        guard !values.contains(macPermissionState) || values.contains("macControlV1") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(PermissionRequestContract.capability) || values.contains("macControlV1") else {
            throw V2Error.capabilityRequired
        }
        let orderedDomains: Set<String> = [
            "pagedLists", "messageFieldsV2", "notificationFieldsV2", "notificationRetentionV1", "bluetoothAudioV2",
            "callFieldsV2", "contactsRevisionV2",
        ]
        guard values.isDisjoint(with: orderedDomains) || values.contains("sequencedSnapshots") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains("bluetoothAudioV2") || values.contains("callFieldsV2") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains("catalogFolderFailuresV1") || values.contains("pagedLists") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(InputCoordinateTrace.capability) || values.contains("helperGatewayV2") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(ScreenVideoSuspension.capability) || values.contains("helperGatewayV2") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(ScreenVideoSuspension.ownerCapability) || values.contains("helperGatewayV2") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(RealtimeScreenSignal.capability) || values.contains("helperGatewayV2") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains("helperSyncV1Minor1") || values.contains("helperSyncV1") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains("helperSyncV1Minor2") || values.contains("helperSyncV1Minor1") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains("helperSyncV1Minor3") || values.contains("helperSyncV1Minor2") else {
            throw V2Error.capabilityRequired
        }
        guard
            !values.contains(IndependentH264.capability)
                || values.isSuperset(of: ["helperGatewayV2", "screenAdaptationV1", "screenResolutionV1"])
        else { throw V2Error.capabilityRequired }
        guard
            !values.contains(ReverseScreenHost.capability)
                || values.isSuperset(of: ["helperGatewayV2", IndependentH264.capability])
        else { throw V2Error.capabilityRequired }
        guard !values.contains(ReverseScreenHost.inputCapability) || values.contains(ReverseScreenHost.capability)
        else { throw V2Error.capabilityRequired }
        guard !values.contains(ReverseScreenHost.textCapability) || values.contains(ReverseScreenHost.inputCapability)
        else { throw V2Error.capabilityRequired }
        guard
            !values.contains("galaxyWebcamV1")
                || values.isSuperset(of: ["helperGatewayV2", IndependentH264.capability])
        else { throw V2Error.capabilityRequired }
        guard !values.contains("compositedCaptureV1") || values.contains(RealtimeScreenSignal.capability) else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(GatewayRealtimeControl.capability) || values.contains(RealtimeScreenSignal.capability)
        else { throw V2Error.capabilityRequired }
        guard !values.contains(retainedSelfUpdate) || values.contains("helperGatewayV2") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains(RelayNativeReadySignal.capability) || values.contains("helperGatewayV2") else {
            throw V2Error.capabilityRequired
        }
        guard !values.contains("notificationRetentionV1") || values.contains("notificationFieldsV2") else {
            throw V2Error.capabilityRequired
        }
        return values.sorted()
    }
}

public struct V2KeyMaterial: Sendable {
    public let sessionID: Data
    public let transcriptHash: Data
    let macKey: SymmetricKey, phoneKey: SymmetricKey
    let macIV: Data, phoneIV: Data
    let macFinished: SymmetricKey, phoneFinished: SymmetricKey
}

public enum V2KeySchedule {
    public static func freshNonce() throws -> Data {
        var data = Data(count: 32)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw V2Error.authentication }
        return data
    }
    public static func transcript(mac: V2Hello, phone: V2Hello) throws -> Data {
        let selected = try V2Capabilities.negotiate(mac: mac, phone: phone)
        func caps(_ values: [String]) -> Data {
            var bytes = V2Bytes.be(UInt64(values.count), count: 2)
            for value in values {
                bytes += V2Bytes.be(UInt64(value.utf8.count), count: 2)
                bytes += Data(value.utf8)
            }
            return bytes
        }
        func hello(_ h: V2Hello) throws -> Data {
            var bytes = Data([h.role == .mac ? 0 : 1])
            bytes += try V2Bytes.uuid(h.pairingID)
            bytes += V2Bytes.be(UInt64(h.versions.min), count: 2)
            bytes += V2Bytes.be(UInt64(h.versions.max), count: 2)
            bytes += try V2Bytes.unhex(h.nonce)
            bytes += try V2Bytes.unhex(h.sourceEpoch)
            bytes += caps(h.capabilities)
            return bytes
        }
        let baseSelected = Set(mac.capabilities).intersection(phone.capabilities).intersection(V2Capabilities.known)
            .subtracting(V2CapabilityOffer.extensionOnly).sorted()
        var transcript =
            try Data("AndroidRelay/v2/transcript\0".utf8) + hello(mac) + hello(phone) + V2Bytes.be(2, count: 2)
            + caps(baseSelected)
        if let macExtended = mac.extendedCapabilities, let phoneExtended = phone.extendedCapabilities {
            transcript += Data("AndroidRelay/v2/capability-extensions-v1\0".utf8)
            transcript += caps(macExtended) + caps(phoneExtended) + caps(selected)
        }
        return transcript
    }
    public static func derive(psk: Data, mac: V2Hello, phone: V2Hello) throws -> V2KeyMaterial {
        guard psk.count == 32 else { throw V2Error.invalid }
        let hash = Data(SHA256.hash(data: try transcript(mac: mac, phone: phone)))
        let saltInput = try Data("AndroidRelay/v2/salt\0".utf8) + V2Bytes.unhex(mac.nonce) + V2Bytes.unhex(phone.nonce)
        let salt = Data(SHA256.hash(data: saltInput))
        func expand(_ label: String, _ count: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: psk), salt: salt,
                info: Data(("AndroidRelay/v2/" + label + "\0").utf8) + hash, outputByteCount: count)
        }
        func bytes(_ label: String, _ count: Int) -> Data { expand(label, count).withUnsafeBytes { Data($0) } }
        return V2KeyMaterial(
            sessionID: bytes("session-id", 16), transcriptHash: hash,
            macKey: expand("mac-key", 32), phoneKey: expand("phone-key", 32),
            macIV: bytes("mac-iv", 12), phoneIV: bytes("phone-iv", 12),
            macFinished: expand("mac-finished", 32), phoneFinished: expand("phone-finished", 32))
    }
    public static func finished(role: V2Role, keys: V2KeyMaterial) -> Data {
        let message = Data("AndroidRelay/v2/finished\0".utf8) + Data([role == .mac ? 0 : 1]) + keys.transcriptHash
        return Data(
            HMAC<SHA256>.authenticationCode(for: message, using: role == .mac ? keys.macFinished : keys.phoneFinished))
    }
    static func verify(_ proof: Data, role: V2Role, keys: V2KeyMaterial) -> Bool {
        let message = Data("AndroidRelay/v2/finished\0".utf8) + Data([role == .mac ? 0 : 1]) + keys.transcriptHash
        return HMAC<SHA256>.isValidAuthenticationCode(
            proof, authenticating: message, using: role == .mac ? keys.macFinished : keys.phoneFinished)
    }
}

public enum V2RecordKind: UInt8, Sendable {
    case ready = 1, readyAck = 2, ping = 3, pong = 4
    case productRequest = 16, productReply = 17, snapshot = 18, event = 19
    case bulk = 32, transferControl = 33, diagnostic = 48, rekey = 49, close = 50, error = 51
    case peerSignal = 64, screenControl = 65, screenData = 66
    case macControlRequest = 67, macControlReply = 68
    case screenSignal = 69
    public var channel: UInt8 { self == .bulk ? 1 : self == .screenData ? 2 : 0 }
}

public struct V2OpenedRecord: Sendable {
    public let kind: V2RecordKind
    public let counter: UInt64
    public let plaintext: Data
    public let message: (any V2Wire)?
    init(kind: V2RecordKind, counter: UInt64, plaintext: Data, message: (any V2Wire)? = nil) {
        self.kind = kind
        self.counter = counter
        self.plaintext = plaintext
        self.message = message
    }
}

enum V2RecordCodec {
    static let headerBytes = 40
    static func nonce(iv: Data, counter: UInt64) -> Data {
        Data(zip(iv, Data(repeating: 0, count: 4) + V2Bytes.be(counter, count: 8)).map { $0 ^ $1 })
    }
    static func header(
        keys: V2KeyMaterial, role: V2Role, kind: V2RecordKind, counter: UInt64, length: Int, epoch: UInt64 = 0
    ) -> Data {
        Data([65, 82, 86, 50, 2, role == .mac ? 0 : 1, kind.channel, kind.rawValue]) + keys.sessionID
            + V2Bytes.be(counter, count: 8) + V2Bytes.be(UInt64(length), count: 4) + V2Bytes.be(epoch, count: 4)
    }
    static func seal(
        _ plaintext: Data, keys: V2KeyMaterial, role: V2Role, kind: V2RecordKind, counter: UInt64, epoch: UInt64 = 0
    ) throws -> Data {
        let header = header(keys: keys, role: role, kind: kind, counter: counter, length: plaintext.count, epoch: epoch)
        let iv = role == .mac ? keys.macIV : keys.phoneIV
        let key = role == .mac ? keys.macKey : keys.phoneKey
        let box = try AES.GCM.seal(
            plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce(iv: iv, counter: counter)), authenticating: header)
        return header + box.ciphertext + box.tag
    }
    static func open(_ frame: Data, keys: V2KeyMaterial, receiver: V2Role, epoch: UInt64 = 0) throws -> V2OpenedRecord {
        guard frame.count >= 56, frame.count <= V2JSON.maximumBytes + 56 else { throw V2Error.invalid }
        let b = [UInt8](frame)
        guard b[0..<5].elementsEqual([65, 82, 86, 50, 2]), b[5] == (receiver == .mac ? 1 : 0),
            Data(b[8..<24]) == keys.sessionID, V2Bytes.uint(b, 36, 4) == epoch,
            let kind = V2RecordKind(rawValue: b[7]), b[6] == kind.channel,
            V2Bytes.uint(b, 32, 4) == UInt64(frame.count - 56)
        else { throw V2Error.invalid }
        let counter = V2Bytes.uint(b, 24, 8)
        guard counter < V2SecureSession.recordBudget else { throw V2Error.rekeyRequired }
        let sender: V2Role = receiver == .mac ? .phone : .mac
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce(iv: sender == .mac ? keys.macIV : keys.phoneIV, counter: counter)),
                ciphertext: b[40..<(b.count - 16)], tag: b.suffix(16))
            let plaintext = try AES.GCM.open(
                box, using: sender == .mac ? keys.macKey : keys.phoneKey, authenticating: b.prefix(40))
            return V2OpenedRecord(kind: kind, counter: counter, plaintext: plaintext)
        } catch { throw V2Error.authentication }
    }
}

public final class V2SecureSession: @unchecked Sendable {
    public static let recordBudget: UInt64 = 1_048_576
    public static let byteBudget: UInt64 = 1_073_741_824
    private let lock = NSLock()
    private let role: V2Role
    private let trafficEpochs: Bool
    private let reliableMediaDrain: Bool
    private var sendEpoch: UInt64 = 0, receiveEpoch: UInt64 = 0
    private var keys: V2KeyMaterial?
    private var sentFinished = false, receivedFinished = false, readySent = false, readyReceived = false
    private var established = false
    private var sendBudget = V2SendBudget()
    private var receivedBytes: UInt64 = 0
    private var replay = V2ReplayWindow()
    private struct PreviousReceive {
        let epoch: UInt64
        let keys: V2KeyMaterial
        var replay: V2ReplayWindow
        var bytes: UInt64
        let until: TimeInterval
        var remaining = 4096
    }
    private var previousReceive: PreviousReceive?
    private func openPrevious(_ frame: Data, epoch: UInt64) throws -> V2OpenedRecord {
        guard var previous = previousReceive, previous.epoch == epoch else { throw V2PreviousTrafficEpoch() }
        let record = try V2RecordCodec.open(frame, keys: previous.keys, receiver: role, epoch: epoch)
        guard
            [
                .productRequest, .productReply, .event, .snapshot, .bulk, .transferControl, .macControlRequest,
                .macControlReply,
                .screenControl, .screenSignal, .peerSignal, .diagnostic, .close, .error,
            ].contains(record.kind) || (reliableMediaDrain && [.screenData, .ping, .pong].contains(record.kind))
        else { throw V2PreviousTrafficEpoch() }
        guard previous.replay.permits(record.counter) else { throw V2Error.replay }
        guard record.kind != .bulk || record.plaintext.count <= 32_832 else { throw V2Error.size }
        guard UInt64(record.plaintext.count) <= Self.byteBudget - previous.bytes else { throw V2Error.rekeyRequired }
        previous.replay.commit(record.counter)
        previous.bytes += UInt64(record.plaintext.count)
        previous.remaining -= 1
        previousReceive = previous.remaining > 0 ? previous : nil
        return V2OpenedRecord(
            kind: record.kind, counter: epoch * Self.recordBudget + record.counter,
            plaintext: record.plaintext, message: record.message)
    }
    private let monotonicNow: @Sendable () -> TimeInterval
    public static let handshakeTimeout: TimeInterval = 10
    private let handshakeDeadline: TimeInterval
    public init(
        psk: Data, mac: V2Hello, phone: V2Hello, role: V2Role,
        monotonicNow: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now,
        handshakeDeadline: TimeInterval? = nil
    ) throws {
        self.monotonicNow = monotonicNow
        let capabilities = try V2Capabilities.negotiate(mac: mac, phone: phone)
        self.trafficEpochs = capabilities.contains(V2Capabilities.trafficEpoch)
        self.reliableMediaDrain = capabilities.contains(V2Capabilities.relayControlSocket)
        self.handshakeDeadline = handshakeDeadline ?? monotonicNow() + Self.handshakeTimeout
        self.keys = try V2KeySchedule.derive(psk: psk, mac: mac, phone: phone)
        self.role = role
    }
    public var isEstablished: Bool { lock.withLock { established && keys != nil } }
    public var needsRekey: Bool {
        lock.withLock {
            if trafficEpochs && established && sendEpoch < UInt32.max && receiveEpoch < UInt32.max { return false }
            return sendBudget.needsRekey || receivedBytes >= Self.byteBudget - 1_048_576
                || (replay.highest.map { $0 >= Self.recordBudget - 1025 } ?? false)
        }
    }
    public var sessionID: String? { lock.withLock { keys.map { V2Bytes.hex($0.sessionID) } } }
    private func activeKeys() throws -> V2KeyMaterial {
        if let previous = previousReceive, monotonicNow() >= previous.until { previousReceive = nil }
        guard let keys else { throw V2Error.closed }
        if !established && monotonicNow() >= handshakeDeadline { throw V2Error.handshakeTimeout }
        return keys
    }
    public func finished() throws -> V2Finished {
        try lock.withLock {
            let keys = try activeKeys()
            guard !sentFinished else { throw V2Error.handshakeRequired }
            sentFinished = true
            return try V2Finished(
                role: role, sessionID: V2Bytes.hex(keys.sessionID),
                proof: V2Bytes.hex(V2KeySchedule.finished(role: role, keys: keys)))
        }
    }
    public func acceptFinished(_ finished: V2Finished) throws {
        try lock.withLock {
            let keys = try activeKeys()
            try finished.validate()
            guard !receivedFinished, finished.role != role, finished.sessionID == V2Bytes.hex(keys.sessionID),
                V2KeySchedule.verify(try V2Bytes.unhex(finished.proof), role: finished.role, keys: keys)
            else { throw V2Error.authentication }
            receivedFinished = true
        }
    }
    public func readyRecord() throws -> Data {
        try lock.withLock {
            let keys = try activeKeys()
            guard role == .phone, sentFinished, receivedFinished, !readySent else { throw V2Error.handshakeRequired }
            let bytes = try sealLocked(
                V2JSON.encode(V2Ready(sessionID: V2Bytes.hex(keys.sessionID))), kind: .ready, keys: keys)
            readySent = true
            return bytes
        }
    }
    public func readyAcknowledgement() throws -> Data {
        try lock.withLock {
            let keys = try activeKeys()
            guard role == .mac, sentFinished, receivedFinished, readyReceived, !established else {
                throw V2Error.handshakeRequired
            }
            let bytes = try sealLocked(
                V2JSON.encode(V2ReadyAck(sessionID: V2Bytes.hex(keys.sessionID))), kind: .readyAck, keys: keys)
            established = true
            return bytes
        }
    }
    public func seal(_ plaintext: Data, kind: V2RecordKind) throws -> Data {
        try lock.withLock {
            let keys = try activeKeys()
            guard established, kind != .ready, kind != .readyAck else { throw V2Error.handshakeRequired }
            return try sealLocked(plaintext, kind: kind, keys: keys)
        }
    }
    private func sealLocked(_ plaintext: Data, kind: V2RecordKind, keys: V2KeyMaterial) throws -> Data {
        guard plaintext.count <= V2JSON.maximumBytes, kind != .bulk || plaintext.count <= 32_832 else {
            throw V2Error.size
        }
        var sending = keys
        if trafficEpochs && established && sendBudget.needsRekey {
            guard sendEpoch < UInt32.max else { throw V2Error.rekeyRequired }
            sendEpoch += 1
            sending = keys.advancingTraffic(sender: role, epoch: sendEpoch)
            self.keys = sending
            sendBudget = V2SendBudget()
        }
        let reserved = try sendBudget.reserve(plaintext.count)
        return try V2RecordCodec.seal(
            plaintext, keys: sending, role: role, kind: kind, counter: reserved, epoch: sendEpoch)
    }
    public func open(_ frame: Data) throws -> V2OpenedRecord {
        try lock.withLock {
            let active = try activeKeys()
            guard (56...(V2JSON.maximumBytes + 56)).contains(frame.count) else { throw V2Error.invalid }
            let header = [UInt8](frame.prefix(40))
            let epoch = V2Bytes.uint(header, 36, 4)
            var receiving = active
            var nextReplay = replay
            var nextBytes = receivedBytes
            if epoch != receiveEpoch {
                guard trafficEpochs && established,
                    header[0..<5].elementsEqual([65, 82, 86, 50, 2]), header[5] == (role == .mac ? 1 : 0),
                    Data(header[8..<24]) == active.sessionID,
                    V2Bytes.uint(header, 32, 4) == UInt64(frame.count - 56)
                else { throw V2Error.invalid }
                if epoch < receiveEpoch { return try openPrevious(frame, epoch: epoch) }
                guard epoch == receiveEpoch + 1 else { throw V2Error.invalid }
                receiving = active.advancingTraffic(sender: role == .mac ? .phone : .mac, epoch: epoch)
                nextReplay = V2ReplayWindow()
                nextBytes = 0
            }
            let keys = receiving
            let record = try V2RecordCodec.open(frame, keys: keys, receiver: role, epoch: epoch)
            guard nextReplay.permits(record.counter) else { throw V2Error.replay }
            guard UInt64(record.plaintext.count) <= Self.byteBudget - nextBytes else { throw V2Error.rekeyRequired }
            guard record.kind != .bulk || record.plaintext.count <= 32_832 else { throw V2Error.size }
            if !established {
                guard sentFinished, receivedFinished, record.counter == 0 else { throw V2Error.handshakeRequired }
                if role == .mac && record.kind == .ready && !readyReceived {
                    let ready = try V2JSON.decode(V2Ready.self, from: record.plaintext)
                    guard ready.sessionID == V2Bytes.hex(keys.sessionID) else { throw V2Error.authentication }
                    readyReceived = true
                } else if role == .phone && record.kind == .readyAck && readySent {
                    let ack = try V2JSON.decode(V2ReadyAck.self, from: record.plaintext)
                    guard ack.sessionID == V2Bytes.hex(keys.sessionID) else { throw V2Error.authentication }
                    established = true
                } else {
                    throw V2Error.handshakeRequired
                }
            } else if record.kind == .ready || record.kind == .readyAck {
                throw V2Error.invalid
            }
            nextReplay.commit(record.counter)
            if epoch != receiveEpoch {
                previousReceive = PreviousReceive(
                    epoch: receiveEpoch, keys: active, replay: replay,
                    bytes: receivedBytes, until: monotonicNow() + 30)
            }
            self.keys = receiving
            receiveEpoch = epoch
            replay = nextReplay
            receivedBytes = nextBytes + UInt64(record.plaintext.count)
            return V2OpenedRecord(
                kind: record.kind, counter: epoch * Self.recordBudget + record.counter,
                plaintext: record.plaintext, message: record.message)
        }
    }
    public func close() {
        lock.withLock {
            keys = nil
            previousReceive = nil
            established = false
            replay = V2ReplayWindow()
        }
    }
    deinit { keys = nil }
}

struct V2SendBudget {
    private(set) var counter: UInt64 = 0
    private(set) var bytes: UInt64 = 0
    var needsRekey: Bool {
        counter >= V2SecureSession.recordBudget - 1024 || bytes >= V2SecureSession.byteBudget - 1_048_576
    }
    mutating func reserve(_ length: Int) throws -> UInt64 {
        guard length >= 0, counter < V2SecureSession.recordBudget, bytes <= V2SecureSession.byteBudget,
            UInt64(length) <= V2SecureSession.byteBudget - bytes
        else { throw V2Error.rekeyRequired }
        let reserved = counter
        counter += 1
        bytes += UInt64(length)
        return reserved
    }
}
