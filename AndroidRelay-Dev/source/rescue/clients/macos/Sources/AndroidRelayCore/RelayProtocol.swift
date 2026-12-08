import Foundation

public enum RelayMessageKind: String, CaseIterable, Codable, Sendable {
    case hello
    case helloAcknowledged
    case peerSignal
    case screenSignal
    case deviceState
    case notificationSnapshot
    case notificationPosted
    case notificationRemoved
    case notificationCommand
    case messageThreads
    case messages
    case sendMessage
    case callEvent
    case callCommand
    case callHistory
    case contactSearch
    case appList
    case launchApp
    case photoIndex
    case fileOffer
    case fileChunk
    case fileCompleted
    case clipboard
    case mediaState
    case mediaCommand
    case productRequest
    case productReply
    case productStatus
    case macControlRequest
    case macControlReply
    case tunnelOpen
    case tunnelData
    case tunnelClose
    case tunnelStatus
    case error
}

public enum RelayProtocolError: LocalizedError, Sendable {
    case unsupportedVersion(Int)
    case unexpectedPayload(expected: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            L10n.render("지원하지 않는 Relay 프로토콜 버전이에요: \(version)")
        case .unexpectedPayload(let expected, let message):
            L10n.render("\(expected) 페이로드를 해석하지 못했어요: \(message)")
        }
    }
}

public struct RelayEnvelope: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumPayloadBase64Characters = 1_398_104

    public let version: Int
    public let id: String
    public let sentAtEpochMilliseconds: Int64
    public let replyTo: String?
    public let kind: RelayMessageKind
    public let payload: Data

    public init<Payload: Codable & Sendable>(
        id: String = UUID().uuidString.lowercased(),
        sentAtEpochMilliseconds: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
        replyTo: String? = nil,
        kind: RelayMessageKind,
        payload: Payload
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.version = Self.currentVersion
        self.id = id
        self.sentAtEpochMilliseconds = sentAtEpochMilliseconds
        self.replyTo = replyTo
        self.kind = kind
        self.payload = try encoder.encode(payload)
    }

    public func decodedPayload<Payload: Decodable & Sendable>(as type: Payload.Type) throws -> Payload {
        guard isValid else {
            throw RelayProtocolError.unsupportedVersion(version)
        }
        do {
            return try JSONDecoder().decode(type, from: payload)
        } catch {
            throw RelayProtocolError.unexpectedPayload(
                expected: String(describing: type),
                message: error.localizedDescription
            )
        }
    }

    public var isValid: Bool {
        version == Self.currentVersion &&
            Self.validWireID(id) &&
            sentAtEpochMilliseconds >= 0 &&
            (replyTo == nil || Self.validWireID(replyTo ?? "")) &&
            payload.base64EncodedString().count <= Self.maximumPayloadBase64Characters
    }

    private static func validWireID(_ value: String) -> Bool {
        guard (1...128).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let isASCIIAlphaNumeric =
                (65...90).contains(scalar.value) ||
                (97...122).contains(scalar.value) ||
                (48...57).contains(scalar.value)
            return isASCIIAlphaNumeric || scalar == "." || scalar == "_" || scalar == "-"
        }
    }
}

public struct RelayHello: Codable, Equatable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let platform: String
    public let publicKeyFingerprint: String
    public let capabilities: [PhoneLinkCapability]
    public var tunnelFormat: String? = nil
    public var screenStreamFormat: String? = nil
    public var screenMediaFormat: String? = nil
    public var peerTransport: String? = nil
    public var peerHandshakeFormat: String? = nil
    public var macControlSession: String? = nil

    public init(
        deviceID: String,
        deviceName: String,
        platform: String,
        publicKeyFingerprint: String,
        capabilities: [PhoneLinkCapability]
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.platform = platform
        self.publicKeyFingerprint = publicKeyFingerprint
        self.capabilities = capabilities
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID, deviceName, platform, publicKeyFingerprint, capabilities, tunnelFormat, screenStreamFormat, screenMediaFormat, peerTransport, peerHandshakeFormat, macControlSession
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decode(String.self, forKey: .deviceID)
        deviceName = try container.decode(String.self, forKey: .deviceName)
        platform = try container.decode(String.self, forKey: .platform)
        tunnelFormat = try container.decodeIfPresent(String.self, forKey: .tunnelFormat)
        screenStreamFormat = try container.decodeIfPresent(String.self, forKey: .screenStreamFormat)
        screenMediaFormat = try container.decodeIfPresent(String.self, forKey: .screenMediaFormat)
        peerTransport = try container.decodeIfPresent(String.self, forKey: .peerTransport)
        peerHandshakeFormat = try container.decodeIfPresent(String.self, forKey: .peerHandshakeFormat)
        macControlSession = try container.decodeIfPresent(String.self, forKey: .macControlSession)
        publicKeyFingerprint = try container.decode(String.self, forKey: .publicKeyFingerprint)
        capabilities = try container.decode([String].self, forKey: .capabilities).compactMap { raw in
            PhoneLinkCapability(rawValue: raw == "appList" ? "multipleApps" : raw)
        }
    }
}

public struct GoogleScreenSendStats: Codable, Equatable, Sendable {
    public let captureGeneration: Double?
    public let generationFrames: Double?
    public let realFramesCaptured: Double?
    public let lastRealFrameAgeMilliseconds: Double?
    public let displayState: String?
    public let captureState: String?
    public let framesCaptured: Double?
    public let lastCaptureAgeMilliseconds: Double?
    public let controlFramesReceived: Double?
    public let framesEncoded: Double?
    public let framesSent: Double?
    public let packetsSent: Double?
    public let bytesSent: Double?
    public let targetBitrate: Double?
    public let totalEncodeTime: Double?
    public let totalPacketSendDelay: Double?
    public let retransmittedPacketsSent: Double?
    public let pacingProfile: String?
    public let qpSum: Double?
    public let encoderImplementation: String?
    public let qualityLimitationReason: String?
    public let frameWidth: Double?
    public let frameHeight: Double?
    public let framesPerSecond: Double?
    public let requestedMaxSize: Double?
    public let adaptedMaxSize: Double?
    public let requestedMaxFPS: Double?
    public let adaptedMaxFPS: Double?
    public let intervalSendQueueMilliseconds: Double?

    public init(
        captureGeneration: Double? = nil,
        generationFrames: Double? = nil,
        realFramesCaptured: Double? = nil,
        lastRealFrameAgeMilliseconds: Double? = nil,
        displayState: String? = nil,
        captureState: String? = nil,
        framesCaptured: Double? = nil,
        lastCaptureAgeMilliseconds: Double? = nil,
        controlFramesReceived: Double? = nil,
        framesEncoded: Double? = nil,
        framesSent: Double? = nil,
        packetsSent: Double? = nil,
        bytesSent: Double? = nil,
        targetBitrate: Double? = nil,
        totalEncodeTime: Double? = nil,
        totalPacketSendDelay: Double? = nil,
        retransmittedPacketsSent: Double? = nil,
        pacingProfile: String? = nil,
        qpSum: Double? = nil,
        encoderImplementation: String? = nil,
        qualityLimitationReason: String? = nil,
        frameWidth: Double? = nil,
        frameHeight: Double? = nil,
        framesPerSecond: Double? = nil,
        requestedMaxSize: Double? = nil,
        adaptedMaxSize: Double? = nil,
        requestedMaxFPS: Double? = nil,
        adaptedMaxFPS: Double? = nil,
        intervalSendQueueMilliseconds: Double? = nil
    ) {
        self.captureGeneration = captureGeneration
        self.generationFrames = generationFrames
        self.realFramesCaptured = realFramesCaptured
        self.lastRealFrameAgeMilliseconds = lastRealFrameAgeMilliseconds
        self.displayState = displayState
        self.captureState = captureState
        self.framesCaptured = framesCaptured
        self.lastCaptureAgeMilliseconds = lastCaptureAgeMilliseconds
        self.controlFramesReceived = controlFramesReceived
        self.framesEncoded = framesEncoded
        self.framesSent = framesSent
        self.packetsSent = packetsSent
        self.bytesSent = bytesSent
        self.targetBitrate = targetBitrate
        self.totalEncodeTime = totalEncodeTime
        self.totalPacketSendDelay = totalPacketSendDelay
        self.retransmittedPacketsSent = retransmittedPacketsSent
        self.pacingProfile = pacingProfile
        self.qpSum = qpSum
        self.encoderImplementation = encoderImplementation
        self.qualityLimitationReason = qualityLimitationReason
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.framesPerSecond = framesPerSecond
        self.requestedMaxSize = requestedMaxSize
        self.adaptedMaxSize = adaptedMaxSize
        self.requestedMaxFPS = requestedMaxFPS
        self.adaptedMaxFPS = adaptedMaxFPS
        self.intervalSendQueueMilliseconds = intervalSendQueueMilliseconds
    }
}

public struct GoogleScreenMediaSignal: Codable, Equatable, Sendable {
    public static let formatName = "google-video-v1"
    public static let bitrateCapability = "googleScreenBitrateV1"
    public var resourceID: String? = nil
    public let requestID: String?

    public enum SignalType: String, Codable, Sendable {
        case offer, answer, candidate, stop, refresh, stats, failed, bitrate, bitrateApplied
    }

    public let captureProgressVersion: Int?
    public let format: String
    public let session: String
    public let type: SignalType
    public let token: String?
    public let maxSize: Int?
    public let fps: Int?
    public let bitrate: Int?
    public let codec: String?
    public let sdp: String?
    public let candidate: String?
    public let mid: String?
    public let mline: Int?
    public let physicalWidth: Int?
    public let physicalHeight: Int?
    public let stats: GoogleScreenSendStats?
    public let reason: String?

    public init(
        session: String,
        type: SignalType,
        token: String? = nil,
        maxSize: Int? = nil,
        fps: Int? = nil,
        bitrate: Int? = nil,
        codec: String? = nil,
        sdp: String? = nil,
        candidate: String? = nil,
        mid: String? = nil,
        mline: Int? = nil,
        physicalWidth: Int? = nil,
        physicalHeight: Int? = nil,
        stats: GoogleScreenSendStats? = nil,
        reason: String? = nil,
        captureProgressVersion: Int? = nil,
        requestID: String? = nil
    ) {
        self.requestID = requestID
        self.captureProgressVersion = captureProgressVersion
        self.format = Self.formatName
        self.session = session
        self.type = type
        self.token = token
        self.maxSize = maxSize
        self.fps = fps
        self.bitrate = bitrate
        self.codec = codec
        self.sdp = sdp
        self.candidate = candidate
        self.mid = mid
        self.mline = mline
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.stats = stats
        self.reason = reason
    }

    public var isValid: Bool {
        guard format == Self.formatName,
              captureProgressVersion == nil || captureProgressVersion == 2,
              session.range(of: "^[0-9a-f-]{36}$", options: .regularExpression) != nil else { return false }
        switch type {
        case .offer:
            return token?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil &&
                (320...2_560).contains(maxSize ?? 0) && (5...60).contains(fps ?? 0) &&
                (100_000...30_000_000).contains(bitrate ?? 0) && validCodec && validSDP
        case .answer:
            return validCodec && validSDP && (stats == nil || validStats) &&
                (64...8_192).contains(physicalWidth ?? 0) && (64...8_192).contains(physicalHeight ?? 0)
        case .candidate:
            return candidate.map { !$0.isEmpty && $0.utf8.count <= 4_096 } == true &&
                (mid?.utf8.count ?? 0) <= 64 && (0...8).contains(mline ?? -1)
        case .stop, .refresh:
            return true
        case .stats:
            return validStats
        case .bitrate, .bitrateApplied:
            return requestID.flatMap(UUID.init(uuidString:)) != nil && (2_000_000...20_000_000).contains(bitrate ?? 0)
                && (reason == nil || type == .bitrateApplied && reason == "unavailable")
        case .failed:
            return reason.map { !$0.isEmpty && $0.utf8.count <= 80 } == true
        }
    }

    private var validCodec: Bool {
        guard let codec, codec.utf8.count <= 16 else { return false }
        return codec.caseInsensitiveCompare("h264") == .orderedSame ||
            codec.caseInsensitiveCompare("h265") == .orderedSame
    }

    private var validSDP: Bool { sdp.map { !$0.isEmpty && $0.utf8.count <= 65_536 } == true }

    private var validStats: Bool {
        guard let stats else { return false }
        let values = [stats.captureGeneration, stats.generationFrames, stats.realFramesCaptured, stats.lastRealFrameAgeMilliseconds,
                      stats.framesCaptured, stats.lastCaptureAgeMilliseconds, stats.controlFramesReceived, stats.framesEncoded, stats.framesSent, stats.packetsSent, stats.bytesSent,
                      stats.targetBitrate, stats.totalEncodeTime, stats.totalPacketSendDelay,
                      stats.retransmittedPacketsSent, stats.qpSum, stats.frameWidth,
                      stats.frameHeight, stats.framesPerSecond, stats.requestedMaxSize,
                      stats.adaptedMaxSize, stats.requestedMaxFPS, stats.adaptedMaxFPS,
                      stats.intervalSendQueueMilliseconds].compactMap { $0 }
        return values.allSatisfy { $0.isFinite && $0 >= 0 } &&
            (stats.displayState == nil || ["on", "off", "doze", "doze_suspend", "unknown"].contains(stats.displayState!)) &&
            (stats.captureState == nil || ["capturing", "capture_stalled"].contains(stats.captureState!)) &&
            (stats.pacingProfile?.utf8.count ?? 0) <= 64 &&
            (stats.encoderImplementation?.utf8.count ?? 0) <= 128 &&
            (stats.qualityLimitationReason?.utf8.count ?? 0) <= 64
    }
}

public struct CallHistoryPayload: Codable, Equatable, Identifiable, Sendable {
    public var phoneNumberIdentity: V2PhoneNumberIdentity? = nil
    public enum Direction: String, Codable, Sendable {
        case incoming
        case outgoing
        case missed
        case rejected
        case unknown
    }

    public let id: String
    public let number: String
    public let displayName: String?
    public let direction: Direction
    public let startedAtEpochMilliseconds: Int64
    public let durationSeconds: Int

    public init(
        id: String,
        number: String,
        displayName: String?,
        direction: Direction,
        startedAtEpochMilliseconds: Int64,
        durationSeconds: Int
    ) {
        self.id = id
        self.number = number
        self.displayName = displayName
        self.direction = direction
        self.startedAtEpochMilliseconds = startedAtEpochMilliseconds
        self.durationSeconds = max(durationSeconds, 0)
    }
}

public struct RelayProductRequestPayload: Codable, Sendable {
    public let request: ProductRequest

    public init(request: ProductRequest) { self.request = request }
}

public struct RelayProductReplyPayload: Codable, Sendable {
    public let reply: ProductReply

    public init(reply: ProductReply) { self.reply = reply }
}

public struct RelayTunnelOpenPayload: Codable, Equatable, Sendable {
    public let tunnelID: String
    public let port: UInt16
    public let streamToken: String?
    public var transportLane: Int? = nil

    public init(tunnelID: String, port: UInt16, streamToken: String? = nil) {
        self.tunnelID = tunnelID
        self.port = port
        self.streamToken = streamToken
    }

    public var isValid: Bool { Self.validID(tunnelID) && port > 0 }

    private static func validID(_ value: String) -> Bool {
        guard (1...64).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (65...90).contains(scalar.value) ||
                (97...122).contains(scalar.value) || scalar == "-" || scalar == "_"
        }
    }
}

public struct RelayTunnelDataPayload: Codable, Equatable, Sendable {
    public static let maximumChunkBytes = 32 * 1_024
    public let tunnelID: String
    public let sequence: UInt64
    public let data: Data

    public init(tunnelID: String, sequence: UInt64, data: Data) {
        self.tunnelID = tunnelID
        self.sequence = sequence
        self.data = data
    }

    public var isValid: Bool {
        RelayTunnelOpenPayload(tunnelID: tunnelID, port: 1).isValid &&
            !data.isEmpty && data.count <= Self.maximumChunkBytes
    }
}

public enum RelayTunnelState: String, Codable, Sendable {
    case ready
    case failed
    case closed
}

public struct RelayTunnelStatusPayload: Codable, Equatable, Sendable {
    public let tunnelID: String
    public let state: RelayTunnelState
    public let message: String?

    public init(tunnelID: String, state: RelayTunnelState, message: String? = nil) {
        self.tunnelID = tunnelID
        self.state = state
        self.message = message.map { String($0.prefix(160)) }
    }
}

public struct RelayTunnelClosePayload: Codable, Equatable, Sendable {
    public let tunnelID: String
    public let reason: String?

    public init(tunnelID: String, reason: String? = nil) {
        self.tunnelID = tunnelID
        self.reason = reason.map { String($0.prefix(160)) }
    }
}
