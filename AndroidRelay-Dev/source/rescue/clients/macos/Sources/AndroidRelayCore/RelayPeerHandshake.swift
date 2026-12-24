import Foundation

public struct RelayRemoteSessionGate: Sendable {
    private var session: String?
    public init() {}
    public mutating func reset() { session = nil }
    public mutating func observe(_ value: String?) -> Bool {
        guard let value, UUID(uuidString: value) != nil else { return false }
        defer { session = value }
        return session != nil && session != value
    }
}

public enum RelayPeerHandshakeMode: Equatable, Sendable {
    case legacy
    case sessionConfirmed
}

public enum RelayPeerHandshakeConfirmation: Equatable, Sendable {
    case rejected
    case unavailable
    case available
}

public struct RelayPeerHandshakeGate: Sendable {
    public static let format = "session-confirmed-v1"
    public static let peerTransportFormat = "native-rtc-e2e-v1"

    private struct Pending: Sendable {
        let replyTo: String
        let generation: UUID
        let clientSession: String
        let deviceID: String
        let peerRequested: Bool
    }

    private var pending: Pending?

    public init() {}

    public static func mode(for advertisedFormat: String?) -> RelayPeerHandshakeMode {
        advertisedFormat == format ? .sessionConfirmed : .legacy
    }

    public mutating func begin(
        replyTo: String,
        generation: UUID,
        clientSession: String,
        deviceID: String,
        peerRequested: Bool
    ) {
        pending = Pending(
            replyTo: replyTo, generation: generation, clientSession: clientSession,
            deviceID: deviceID, peerRequested: peerRequested)
    }

    public mutating func consume(
        replyTo: String?,
        payload: [String: String],
        generation: UUID,
        clientSession: String,
        deviceID: String,
        arrivedViaWebSocket: Bool
    ) -> RelayPeerHandshakeConfirmation {
        guard arrivedViaWebSocket, let expected = pending, replyTo == expected.replyTo else {
            return .rejected
        }
        guard generation == expected.generation,
            clientSession == expected.clientSession,
            deviceID == expected.deviceID,
            payload["peerHandshakeFormat"] == Self.format,
            payload["clientSession"] == expected.clientSession,
            payload["deviceID"] == expected.deviceID
        else {
            return .rejected
        }
        pending = nil
        guard expected.peerRequested,
            payload["peerTransport"] == Self.peerTransportFormat
        else {
            return .unavailable
        }
        return .available
    }

    public mutating func reset() { pending = nil }
}

public enum RelayTransportFailureSource: String, Sendable {
    case nativeInitialization
    case nativeStart
    case nativeSend
    case nativeState
    case nativeChannelClosed
    case nativeChannelError
    case setupTimeout
    case remoteDisabled
    case descriptionRejected
    case candidateRejected
}

public struct RelayTransportFailureDiagnostic: Equatable, Sendable {
    public let source: RelayTransportFailureSource
    public let code: Int
    public let lane: Int
    public let frameBytes: Int
    public let bufferedBytes: Int

    public init(
        source: RelayTransportFailureSource, code: Int = 0, lane: Int = -1,
        frameBytes: Int = 0, bufferedBytes: Int = -1
    ) {
        self.source = source
        self.code = code
        self.lane = lane
        self.frameBytes = frameBytes
        self.bufferedBytes = bufferedBytes
    }

    public var eventName: String? {
        guard (-1_000_000...1_000_000).contains(code),
            (-1...3).contains(lane),
            (0...2_097_152).contains(frameBytes),
            (-1...(16 * 1_024 * 1_024)).contains(bufferedBytes)
        else { return nil }
        let value =
            "direct.peer.\(source.rawValue).code.\(code).lane.\(lane).bytes.\(frameBytes).buffered.\(bufferedBytes)"
        guard value.utf8.count <= 100,
            value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        return value
    }
}

struct RelayPeerCandidateSuperseded: Error, Sendable {
    let hello: Data
    let previousSessionID: Data
    let previousNonce: String
}

public enum RelaySecureChannelState: Sendable {
    case unclassified, handshaking, legacyLimited, established, draining, closed
}

struct RelayHandshakeFailureDiagnostic: Sendable {
    enum Step: String, Sendable {
        case deadline, state, frame, helloDecode, identity, localHello, negotiation, keySchedule,
            peerFinished, changedNonce, candidateSession, finishedDecode, finishedProof, persistFloor, reply
    }
    let state: RelaySecureChannelState
    let peerHelloPresent: Bool
    let peerVerified: Bool
    let rebootstrapNegotiated: Bool
    var step: Step = .deadline
    var fields: [String: String] {
        let stateName: String
        switch state {
        case .unclassified: stateName = "unclassified"
        case .handshaking: stateName = "handshaking"
        case .legacyLimited: stateName = "legacyLimited"
        case .established: stateName = "established"
        case .draining: stateName = "draining"
        case .closed: stateName = "closed"
        }
        return [
            "receiveChannelState": stateName, "receiveHandshakeStep": step.rawValue,
            "receiveHadPeerHello": String(peerHelloPresent), "receivePeerVerified": String(peerVerified),
            "receiveRebootstrapNegotiated": String(rebootstrapNegotiated),
        ]
    }
}

public struct RelaySecureReceive: Sendable {
    public var outbound: [Data] = []
    public var record: V2OpenedRecord? = nil
    public var legacyEnvelope: RelayEnvelope? = nil
    public var tunnelRecord: RelayTunnelRecord? = nil
    public var discarded = false
}

public final class RelaySecureChannel: @unchecked Sendable {
    private let lock = NSLock()
    private let role: V2Role
    private var psk: Data
    private let pairingID: String, sourceEpoch: String, capabilities: [String]
    private let capabilityOffer: V2CapabilityOffer
    private var minimumPeerProtocol: Int
    private let requiresV2ApplicationTraffic: Bool
    private let route: V2Transport
    private let persistMinimumPeerProtocol: @Sendable (Int) throws -> Void
    private let legacyNowEpochMilliseconds: @Sendable () -> Int64
    private let monotonicNow: @Sendable () -> TimeInterval
    private var currentState: RelaySecureChannelState = .unclassified
    private var localHello: V2Hello?, peerHello: V2Hello?
    private var initiatedLocal = false
    private var selected: [String] = []
    private var session: V2SecureSession?
    private var cipher: RelayFrameCipher?
    private var started: TimeInterval?
    private var drainingSince: TimeInterval?
    private var peerVerified = false
    private var initiatedRelay = false
    private var legacyReplay = RelayReplayWindow()
    private var legacyTunnelEnabled = false

    public init(
        role: V2Role, psk: Data, pairingID: String, sourceEpoch: String,
        capabilities: [String] = [V2Capabilities.secure], minimumPeerProtocol: Int,
        route: V2Transport, persistMinimumPeerProtocol: @escaping @Sendable (Int) throws -> Void,
        monotonicNow: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now,
        legacyNowEpochMilliseconds: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        requiresV2ApplicationTraffic: Bool = false
    ) throws {
        guard psk.count == 32, (1...2).contains(minimumPeerProtocol) else { throw V2Error.invalid }
        let offer = try V2CapabilityOffer(capabilities)
        _ = try V2Hello(
            role: role, pairingID: pairingID, versions: V2VersionRange(min: 2, max: 2),
            capabilities: offer.base, nonce: String(repeating: "0", count: 64), sourceEpoch: sourceEpoch,
            extendedCapabilities: offer.extended)
        guard capabilities.contains(V2Capabilities.secure) else { throw V2Error.capabilityRequired }
        self.role = role
        self.psk = psk
        self.pairingID = pairingID
        self.sourceEpoch = sourceEpoch
        self.capabilities = capabilities
        self.minimumPeerProtocol = minimumPeerProtocol
        self.route = route
        self.capabilityOffer = offer
        self.persistMinimumPeerProtocol = persistMinimumPeerProtocol
        self.monotonicNow = monotonicNow
        self.legacyNowEpochMilliseconds = legacyNowEpochMilliseconds
        self.requiresV2ApplicationTraffic = requiresV2ApplicationTraffic
    }
    public var state: RelaySecureChannelState { lock.withLock { currentState } }
    public var negotiatedCapabilities: [String] { lock.withLock { peerVerified ? selected : [] } }
    public var authenticatedPeerHello: V2Hello? { lock.withLock { currentState == .established ? peerHello : nil } }
    public var authenticatedSessionID: String? {
        lock.withLock { currentState == .established ? session?.sessionID : nil }
    }
    public var initiatedRelayBootstrap: Bool { lock.withLock { initiatedRelay } }
    public var needsRekey: Bool { lock.withLock { currentState == .draining || (session?.needsRekey ?? false) } }

    public func start(initiatingRelay: Bool = false, initiatingLocal: Bool = false) throws -> [Data] {
        try lock.withLock {
            guard currentState == .unclassified else { throw V2Error.handshakeRequired }
            guard !(initiatingRelay && initiatingLocal) else { throw V2Error.handshakeRequired }
            guard role == .phone || initiatingRelay || initiatingLocal else { return [] }
            if initiatingLocal {
                guard role == .mac, route == .local, minimumPeerProtocol == 2 else {
                    throw V2Error.handshakeRequired
                }
                initiatedLocal = true
            }
            if initiatingRelay {
                guard role == .mac, route == .relay, minimumPeerProtocol == 2,
                    capabilities.contains(V2Capabilities.relayRebootstrap)
                else { throw V2Error.handshakeRequired }
                initiatedRelay = true
            }
            started = monotonicNow()
            currentState = .handshaking
            let hello = try makeHello()
            localHello = hello
            return [try V2HandshakeFrame.encode(hello)]
        }
    }
    public func retryInitialHello() throws -> Data? {
        try lock.withLock {
            try checkDeadline()
            guard currentState == .handshaking, peerHello == nil, let localHello else { return nil }
            return try V2HandshakeFrame.encode(localHello)
        }
    }
    func discardsPreviousRecord(_ frame: Data) -> Bool {
        lock.withLock {
            guard route == .relay || initiatedLocal, currentState == .handshaking,
                frame.count >= 56, frame.starts(with: [65, 82, 86, 50, 2])
            else { return false }
            return session?.sessionID != V2Bytes.hex(Data(frame.dropFirst(8).prefix(16)))
        }
    }
    private func makeHello() throws -> V2Hello {
        try V2Hello(
            role: role, pairingID: pairingID, versions: V2VersionRange(min: 2, max: 2),
            capabilities: capabilityOffer.base, nonce: V2Bytes.hex(V2KeySchedule.freshNonce()),
            sourceEpoch: sourceEpoch,
            extendedCapabilities: capabilityOffer.extended)
    }
    public var handshakeRemaining: TimeInterval? {
        lock.withLock {
            guard currentState == .handshaking, let started else { return nil }
            return max(0, started + V2SecureSession.handshakeTimeout - monotonicNow())
        }
    }
    private func checkDeadline() throws {
        guard currentState != .closed else { throw V2Error.closed }
        if currentState == .draining, let drainingSince, monotonicNow() - drainingSince >= 2 {
            closeLocked()
            throw V2Error.rekeyRequired
        }
        if currentState == .handshaking, let started, monotonicNow() - started >= V2SecureSession.handshakeTimeout {
            closeLocked()
            throw V2Error.handshakeTimeout
        }
    }
    public func receive(_ frame: Data) throws -> RelaySecureReceive {
        var diagnostic: RelayHandshakeFailureDiagnostic?
        return try receive(frame, failureDiagnostic: &diagnostic)
    }
    func receive(_ frame: Data, failureDiagnostic: inout RelayHandshakeFailureDiagnostic?) throws -> RelaySecureReceive
    {
        try lock.withLock {
            failureDiagnostic = nil
            let handshake = frame.starts(with: [65, 82, 72, 50])
            var diagnostic: RelayHandshakeFailureDiagnostic? =
                handshake
                ? .init(
                    state: currentState,
                    peerHelloPresent: peerHello != nil, peerVerified: peerVerified,
                    rebootstrapNegotiated: selected.contains(V2Capabilities.relayRebootstrap)) : nil
            var step = RelayHandshakeFailureDiagnostic.Step.deadline
            do { try checkDeadline() } catch {
                if handshake { failureDiagnostic = diagnostic }
                throw error
            }
            do { return try receiveLocked(frame, step: &step) } catch {
                if handshake {
                    diagnostic?.step = step
                    failureDiagnostic = diagnostic
                }
                if currentState == .handshaking { closeLocked() }
                throw error
            }
        }
    }
    private func receiveLocked(_ frame: Data, step: inout RelayHandshakeFailureDiagnostic.Step) throws
        -> RelaySecureReceive
    {
        if frame.starts(with: [65, 82, 72, 50]) {
            step = .state
            guard currentState == .unclassified || currentState == .handshaking else { throw V2Error.invalid }
            if currentState == .unclassified {
                started = monotonicNow()
                currentState = .handshaking
            }
            step = .frame
            let payload = try V2HandshakeFrame.payload(frame)
            if route == .relay, let peerHello, let localHello, selected.contains(V2Capabilities.relayRebootstrap),
                let repeated = try? V2JSON.decode(V2Hello.self, from: payload), repeated == peerHello
            {
                return RelaySecureReceive(
                    outbound: initiatedRelay && !peerVerified ? [try V2HandshakeFrame.encode(localHello)] : [])
            }
            if peerHello == nil {
                step = .helloDecode
                let hello = try V2JSON.decode(V2Hello.self, from: payload)
                step = .identity
                guard hello.role != role, hello.pairingID == pairingID else { throw V2Error.authentication }
                step = .localHello
                if role == .mac, localHello == nil {
                    localHello = try makeHello()
                }
                if role == .phone, localHello == nil {
                    guard route == .relay, minimumPeerProtocol == 2,
                        capabilities.contains(V2Capabilities.relayRebootstrap),
                        hello.capabilities.contains(V2Capabilities.relayRebootstrap)
                    else { throw V2Error.handshakeRequired }
                    localHello = try makeHello()
                }
                guard let localHello else { throw V2Error.handshakeRequired }
                let mac = role == .mac ? localHello : hello
                let phone = role == .phone ? localHello : hello
                step = .negotiation
                selected = try V2Capabilities.negotiate(mac: mac, phone: phone)
                step = .keySchedule
                let next = try V2SecureSession(
                    psk: psk, mac: mac, phone: phone, role: role, monotonicNow: monotonicNow,
                    handshakeDeadline: started! + V2SecureSession.handshakeTimeout)
                session = next
                cipher = RelayFrameCipher(secureSession: next)
                peerHello = hello
                psk.resetBytes(in: psk.startIndex..<psk.endIndex)
                psk.removeAll()
                let symmetric = route == .relay && selected.contains(V2Capabilities.relayRebootstrap)
                step = .reply
                if role == .mac {
                    return RelaySecureReceive(
                        outbound: initiatedRelay || initiatedLocal ? [] : [try V2HandshakeFrame.encode(localHello)])
                }
                var outbound = symmetric ? [try V2HandshakeFrame.encode(localHello)] : []
                outbound.append(try V2HandshakeFrame.encode(next.finished()))
                return RelaySecureReceive(outbound: outbound)
            }
            step = .peerFinished
            guard let session else { throw V2Error.invalid }
            if role == .mac, route == .relay, selected.contains(V2Capabilities.relayRebootstrap),
                let previous = peerHello, let localHello,
                let hello = try? V2JSON.decode(V2Hello.self, from: payload)
            {
                step = .changedNonce
                guard hello.nonce != previous.nonce else { throw V2Error.invalid }
                step = .identity
                guard hello.role == .phone, hello.pairingID == pairingID else { throw V2Error.authentication }
                step = .negotiation
                let nextCapabilities = try V2Capabilities.negotiate(mac: localHello, phone: hello)
                guard nextCapabilities.contains(V2Capabilities.relayRebootstrap) else {
                    throw V2Error.capabilityRequired
                }
                step = .candidateSession
                guard let sessionID = session.sessionID else { throw V2Error.invalid }
                throw RelayPeerCandidateSuperseded(
                    hello: frame,
                    previousSessionID: try V2Bytes.unhex(sessionID), previousNonce: previous.nonce)
            }
            guard !peerVerified else { throw V2Error.invalid }
            step = .finishedDecode
            let finished = try V2JSON.decode(V2Finished.self, from: payload)
            step = .finishedProof
            try session.acceptFinished(finished)
            step = .persistFloor
            try persistMinimumPeerProtocol(2)
            minimumPeerProtocol = 2
            peerVerified = true
            step = .deadline
            try checkDeadline()
            step = .reply
            return RelaySecureReceive(outbound: [
                try role == .mac ? V2HandshakeFrame.encode(session.finished()) : session.readyRecord()
            ])
        }
        guard frame.count <= 2_097_152 else { throw V2Error.size }
        if frame.first == 1 { return try receiveLegacy(frame) }
        guard let cipher, let session else { throw V2Error.handshakeRequired }
        let record: V2OpenedRecord
        do { record = try cipher.openRecord(frame) } catch is V2PreviousTrafficEpoch {
            return RelaySecureReceive(discarded: true)
        }
        if record.kind == .ready {
            let ack = try session.readyAcknowledgement()
            currentState = .established
            return RelaySecureReceive(outbound: [ack])
        }
        if record.kind == .readyAck {
            currentState = .established
            return RelaySecureReceive()
        }
        try requireCapability(record.kind)
        if record.kind == .screenSignal {
            _ = try RealtimeScreenSignal.envelope(record.plaintext, sender: role == .mac ? .phone : .mac)
        }
        if record.kind == .macControlRequest || record.kind == .macControlReply {
            guard role == (record.kind == .macControlRequest ? .mac : .phone) else { throw V2Error.invalid }
        }
        if record.kind == .close {
            closeLocked()
            return RelaySecureReceive(record: record)
        }
        if record.kind == .rekey {
            currentState = .draining
            drainingSince = drainingSince ?? monotonicNow()
        }
        if (currentState == .draining || needsRekeyLocked)
            && [.productRequest, .macControlRequest].contains(record.kind)
        {
            throw V2Error.rekeyRequired
        }
        if let ping = record.message as? V2Ping {
            let leaseID = ping.leaseForMs == nil ? nil : V2Bytes.hex(try V2KeySchedule.freshNonce().prefix(16))
            let pong = try V2Pong(
                sequence: ping.sequence, leaseID: leaseID,
                leaseForMs: leaseID == nil ? nil : ping.leaseForMs)
            return RelaySecureReceive(outbound: [try cipher.seal(V2JSON.encode(pong), kind: .pong)], record: record)
        }
        return RelaySecureReceive(record: record)
    }
    private func receiveLegacy(_ frame: Data) throws -> RelaySecureReceive {
        if requiresV2ApplicationTraffic {
            throw minimumPeerProtocol >= 2 ? V2Error.downgradeRefused : V2Error.updatePhone
        }
        guard minimumPeerProtocol == 1 else { throw V2Error.downgradeRefused }
        guard role == .mac, currentState == .unclassified || currentState == .legacyLimited else {
            throw V2Error.handshakeRequired
        }
        guard V2Compatibility.legacyDisposition(hasSpokenV2: false, route: route) == .allowWithUpdatePrompt else {
            throw V2Error.updatePhone
        }
        let legacy = try cipher ?? RelayFrameCipher(keyData: psk)
        let bytes = try legacy.open(frame)
        if currentState == .legacyLimited, legacyTunnelEnabled, let tunnel = try RelayTunnelWire.decodeRecord(bytes) {
            guard
                legacyReplay.accept(
                    id: tunnel.id, sentAtEpochMilliseconds: tunnel.sentAtEpochMilliseconds,
                    nowEpochMilliseconds: legacyNowEpochMilliseconds())
            else { throw V2Error.replay }
            return RelaySecureReceive(tunnelRecord: tunnel)
        }
        let envelope = try JSONDecoder().decode(RelayEnvelope.self, from: bytes)
        guard envelope.isValid else { throw V2Error.invalid }
        if currentState == .unclassified {
            guard envelope.kind == .hello else { throw V2Error.handshakeRequired }
            let hello = try envelope.decodedPayload(as: RelayHello.self)
            guard hello.platform == "android", !hello.deviceID.isEmpty else { throw V2Error.invalid }
            legacyTunnelEnabled = hello.tunnelFormat == RelayTunnelWire.format
        }
        guard
            legacyReplay.accept(
                id: envelope.id, sentAtEpochMilliseconds: envelope.sentAtEpochMilliseconds,
                nowEpochMilliseconds: legacyNowEpochMilliseconds())
        else { throw V2Error.replay }
        cipher = legacy
        currentState = .legacyLimited
        return RelaySecureReceive(legacyEnvelope: envelope)
    }
    public func seal(_ plaintext: Data, kind: V2RecordKind) throws -> Data {
        try lock.withLock {
            try checkDeadline()
            guard currentState == .established || currentState == .draining else { throw V2Error.handshakeRequired }
            try requireCapability(kind)
        }
        if kind == .screenSignal {
            _ = try RealtimeScreenSignal.envelope(plaintext, sender: role)
        } else {
            _ = try V2RecordPayload.decode(plaintext, kind: kind)
        }
        return try lock.withLock {
            try checkDeadline()
            guard (currentState == .established || currentState == .draining), let session else {
                throw V2Error.handshakeRequired
            }
            try requireCapability(kind)
            if kind == .macControlRequest || kind == .macControlReply {
                guard role == (kind == .macControlRequest ? .phone : .mac) else { throw V2Error.invalid }
            }
            if (currentState == .draining || needsRekeyLocked) && Self.startsWork(kind) {
                throw V2Error.rekeyRequired
            }
            let frame = try session.seal(plaintext, kind: kind)
            if kind == .rekey {
                currentState = .draining
                drainingSince = drainingSince ?? monotonicNow()
            }
            if kind == .close { closeLocked() }
            return frame
        }
    }
    private static func startsWork(_ kind: V2RecordKind) -> Bool {
        ![V2RecordKind.rekey, .close, .error, .pong, .productReply, .transferControl, .macControlReply].contains(kind)
    }
    private var needsRekeyLocked: Bool { session?.needsRekey ?? false }
    private func requireCapability(_ kind: V2RecordKind) throws {
        let required: String?
        switch kind {
        case .snapshot, .event: required = "sequencedSnapshots"
        case .bulk, .transferControl: required = "bulkV2"
        case .diagnostic: required = "typedDiagnostics"
        case .macControlRequest, .macControlReply: required = MacControlV2Adapter.capability
        case .screenSignal: required = RealtimeScreenSignal.capability
        default: required = nil
        }
        if let required, !selected.contains(required) { throw V2Error.capabilityRequired }
    }
    public func sealLegacy(_ envelope: RelayEnvelope) throws -> Data {
        try lock.withLock {
            guard currentState == .legacyLimited, envelope.isValid, let cipher else { throw V2Error.handshakeRequired }
            if envelope.kind == .productRequest,
                try envelope.decodedPayload(as: RelayProductRequestPayload.self).request.parameters["oneTimeSensitive"]
                    != nil
            {
                throw V2Error.capabilityRequired
            }
            return try cipher.seal(JSONEncoder().encode(envelope))
        }
    }
    public func sealLegacyTunnel(_ record: RelayTunnelRecord) throws -> Data {
        try lock.withLock {
            guard currentState == .legacyLimited, legacyTunnelEnabled, let cipher else {
                throw V2Error.handshakeRequired
            }
            return try cipher.seal(RelayTunnelWire.encodeRecord(record))
        }
    }
    public func close() { lock.withLock { closeLocked() } }
    private func closeLocked() {
        session?.close()
        session = nil
        cipher = nil
        selected.removeAll()
        peerVerified = false
        peerHello = nil
        localHello = nil
        initiatedRelay = false
        initiatedLocal = false
        psk.resetBytes(in: psk.startIndex..<psk.endIndex)
        psk.removeAll()
        currentState = .closed
    }
}
