import AndroidRelayCore
import Foundation
import Network
@preconcurrency import WebRTC

struct GoogleControlRegistrationBuffer {
    private var pending: [Data] = []
    mutating func offer(_ frame: Data, registered: Bool) throws -> [Data] {
        guard !frame.isEmpty, frame.count <= RelayGoogleControlContract.maximumFrameBytes else {
            throw GoogleScreenReceiverError.transportFailed
        }
        if registered { return [frame] }
        guard pending.count < 64, pending.reduce(0, { $0 + $1.count }) + frame.count <= 1_048_576 else {
            throw GoogleScreenReceiverError.transportFailed
        }
        pending.append(frame)
        return []
    }
    mutating func registered() -> [Data] {
        defer { pending = [] }
        return pending
    }
}

@MainActor final class GoogleLocalCandidateQueue {
    private var pending: [GoogleScreenMediaSignal] = []
    private var flushing = false

    func offer(_ candidate: GoogleScreenMediaSignal, mediaConnected: Bool) throws {
        if pending.count >= 64 {
            guard mediaConnected else { throw GoogleScreenReceiverError.invalidSignal }
            pending.removeFirst()
        }
        pending.append(candidate)
    }

    func flush(
        mediaConnected: () -> Bool,
        send: (GoogleScreenMediaSignal) async throws -> Void
    ) async throws {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while !pending.isEmpty {
            let candidate = pending.removeFirst()
            do {
                guard candidate.isValid else { throw GoogleScreenReceiverError.invalidSignal }
                try await send(candidate)
            } catch {
                guard mediaConnected() else { throw error }
                return
            }
        }
    }

    func removeAll() { pending.removeAll(keepingCapacity: false) }
}

enum GoogleICEDisconnectionGrace {
    static func retain(startedAt: TimeInterval, now: TimeInterval, progressed: Bool) -> Bool {
        progressed || now - startedAt < 10
    }
}

private struct GoogleUncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
}

struct GatewayControlProgress: Codable, Sendable {
    var received: UInt64 = 0
    var submitted: UInt64 = 0
    var sent: UInt64 = 0
    var acknowledged: UInt64 = 0
    var inFlight = 0
    var queued = 0
    var lastWriteMilliseconds = 0.0
    var lastAcknowledgementMilliseconds = 0.0
    var maximumAcknowledgementMilliseconds = 0.0
    var totalAcknowledgementMilliseconds = 0.0
    var closed = false
}

enum GoogleWebRTCConfiguration {
    static let receiverFieldTrials = [
        "WebRTC-ForcePlayoutDelay": "min_ms:0,max_ms:50"
    ]
}

enum GoogleScreenReceiverError: LocalizedError, Sendable {
    case invalidOptions
    case unavailable
    case invalidSignal
    case setupTimedOut
    case transportFailed

    var errorDescription: String? {
        switch self {
        case .invalidOptions: L10n.render("Google 화면 전송 설정이 올바르지 않아요.")
        case .unavailable: L10n.render("Google 화면 영상 엔진을 준비하지 못했어요.")
        case .invalidSignal: L10n.render("Google 화면 영상 응답이 올바르지 않아요.")
        case .setupTimedOut: L10n.render("Google 화면 영상 연결 시간이 초과됐어요.")
        case .transportFailed: L10n.render("Google 화면 영상 연결이 끊겼어요.")
        }
    }
}

enum GoogleScreenFailureReason: String, Sendable {
    case transport, setupTimeout, localVideoSocket, peerClosed, controlClosed
    case controlBackpressure, controlSend, controlFrame, controlTransport, refreshSignal
    case senderFailed, senderStopped, invalidSignal
    case geometryChanged
}

struct GooglePackedI420: Sendable, Equatable {
    let width: Int
    let height: Int
    let presentationTimeMicroseconds: UInt64
    let pixels: Data
    var color: GoogleI420Color = .unspecified
}

enum GoogleScreenWire {
    static let codec = Data([0x49, 0x34, 0x32, 0x30])
    static let maximumFrameBytes = 25 * 1_024 * 1_024

    static func preamble(deviceName: String = RelayIdentity.current.name) -> Data {
        var result = Data([0])
        let name = Data(deviceName.utf8.prefix(63))
        result.append(name)
        result.append(Data(repeating: 0, count: 64 - name.count))
        result.append(codec)
        return result
    }

    static func sessionHeader(width: Int, height: Int, color: GoogleI420Color = .unspecified) -> Data? {
        guard (1...8_192).contains(width), (1...8_192).contains(height) else { return nil }
        var result = Data()
        result.append(contentsOf: [0x80, color.matrix.rawValue, color.fullRange ? 1 : 0, 0])
        append(UInt32(width), to: &result)
        append(UInt32(height), to: &result)
        return result
    }

    static func frameHeader(_ frame: GooglePackedI420, includeSessionHeader: Bool) -> Data? {
        guard frame.width > 0, frame.height > 0,
            frame.pixels.count > 0, frame.pixels.count <= maximumFrameBytes,
            frame.pixels.count == expectedFrameBytes(width: frame.width, height: frame.height)
        else { return nil }
        var result = Data(capacity: includeSessionHeader ? 24 : 12)
        if includeSessionHeader {
            guard let session = sessionHeader(width: frame.width, height: frame.height, color: frame.color) else {
                return nil
            }
            result.append(session)
        }
        let ptsMask = (UInt64(1) << 61) - 1
        append((frame.presentationTimeMicroseconds & ptsMask) | (UInt64(1) << 61), to: &result)
        append(UInt32(frame.pixels.count), to: &result)
        return result
    }

    static func expectedFrameBytes(width: Int, height: Int) -> Int {
        let chromaWidth = (width + 1) / 2
        let chromaHeight = (height + 1) / 2
        return width * height + 2 * chromaWidth * chromaHeight
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var encoded = value.bigEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }
}

struct GoogleFrameSinkSnapshot: Sendable {
    let framesDecoded: UInt64
    let framesDroppedBySink: UInt64
    let framesRejectedBySourceOrder: UInt64
    let framesReplacedWhilePending: UInt64
    let lastRenderTimestampNanoseconds: Int64?
    let lastSourceRTPTimestamp: UInt32?
    let frameWidth: Int
    let frameHeight: Int
    let color: GoogleI420Color?
}

final class GoogleScreenFrameSink: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "local.androidrelay.google-video-loopback")
    private let onFailure: @Sendable () -> Void
    private let onFirstFrame: @Sendable () -> Void
    private let pack: @Sendable (RTCVideoFrame) -> GooglePackedI420?
    private var writer: (@Sendable (Data, @escaping @Sendable (Bool) -> Void) -> Void)?
    private var connection: NWConnection?
    private var pending: (frame: RTCVideoFrame, presentationTimeMicroseconds: UInt64)?
    private var sending = false
    private var stopped = false
    private var failurePublished = false
    private var sentWidth = 0
    private var sentHeight = 0
    private var sentColor: GoogleI420Color?
    private var framesDecoded: UInt64 = 0
    private var framesDropped: UInt64 = 0
    private var framesRejectedBySourceOrder: UInt64 = 0
    private var framesReplacedWhilePending: UInt64 = 0
    private var lastRenderTimestampNanoseconds: Int64?
    private var lastSourceRTPTimestamp: UInt32?
    private var firstFramePublished = false
    private var frameOrder = DecodedFrameOrder()

    init(
        onFailure: @escaping @Sendable () -> Void, onFirstFrame: @escaping @Sendable () -> Void,
        pack: @escaping @Sendable (RTCVideoFrame) -> GooglePackedI420? = GoogleScreenReceiver.pack
    ) {
        self.onFailure = onFailure
        self.onFirstFrame = onFirstFrame
        self.pack = pack
    }

    func attach(_ value: NWConnection, alreadyStarted: Bool = false) {
        let accepted = lock.withLock { () -> Bool in
            guard !stopped, connection == nil, writer == nil else { return false }
            connection = value
            return true
        }
        guard accepted else {
            value.cancel()
            return
        }
        value.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.connectionFailed() }
        }
        if !alreadyStarted { value.start(queue: queue) }
        attachWriter { bytes, completion in
            value.send(content: bytes, completion: .contentProcessed { completion($0 == nil) })
        }
    }

    func attachWriter(_ send: @escaping @Sendable (Data, @escaping @Sendable (Bool) -> Void) -> Void) {
        let accepted = lock.withLock { () -> Bool in
            guard !stopped, writer == nil else { return false }
            writer = send
            sending = true
            return true
        }
        if accepted { write(GoogleScreenWire.preamble(), frame: false) }
    }

    func offer(_ frame: RTCVideoFrame, at now: ContinuousClock.Instant = .now) {
        let start = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            framesDecoded &+= 1
            lastRenderTimestampNanoseconds = frame.timeStampNs
            let rtp = UInt32(bitPattern: frame.timeStamp)
            lastSourceRTPTimestamp = rtp
            guard let pts = frameOrder.admit(rtpTimestamp: rtp, at: now) else {
                framesRejectedBySourceOrder &+= 1
                framesDropped &+= 1
                return false
            }
            if pending != nil {
                framesDropped &+= 1
                framesReplacedWhilePending &+= 1
            }
            pending = (frame, pts)
            guard writer != nil, !sending else { return false }
            sending = true
            return true
        }
        if start { queue.async { [weak self] in self?.sendLatest() } }
    }

    private func sendLatest() {
        let source = lock.withLock { () -> (frame: RTCVideoFrame, presentationTimeMicroseconds: UInt64)? in
            guard !stopped, let source = pending else {
                sending = false
                return nil
            }
            pending = nil
            return source
        }
        guard let source else { return }
        guard let pixels = pack(source.frame) else {
            connectionFailed()
            return
        }
        let packed = GooglePackedI420(
            width: pixels.width, height: pixels.height,
            presentationTimeMicroseconds: source.presentationTimeMicroseconds,
            pixels: pixels.pixels, color: pixels.color)
        let header = lock.withLock { () -> Data? in
            guard !stopped else { return nil }
            let changed = sentWidth != packed.width || sentHeight != packed.height || sentColor != packed.color
            guard let header = GoogleScreenWire.frameHeader(packed, includeSessionHeader: changed) else { return nil }
            sentWidth = packed.width
            sentHeight = packed.height
            sentColor = packed.color
            return header
        }
        guard let header else {
            connectionFailed()
            return
        }
        write(header, pixels: packed.pixels, frame: true)
    }

    private func write(_ bytes: Data, pixels: Data? = nil, frame: Bool) {
        let send = lock.withLock { stopped ? nil : writer }
        send?(bytes) { [weak self, bytes] ok in
            defer { withExtendedLifetime(bytes) {} }
            guard let self else { return }
            if !ok {
                connectionFailed()
                return
            }
            if let pixels {
                write(pixels, frame: true)
                return
            }
            let first = lock.withLock { () -> Bool in
                guard !stopped, frame, !firstFramePublished else { return false }
                firstFramePublished = true
                return true
            }
            if first { onFirstFrame() }
            queue.async { [weak self] in self?.sendLatest() }
        }
    }

    func snapshot() -> GoogleFrameSinkSnapshot {
        lock.withLock {
            GoogleFrameSinkSnapshot(
                framesDecoded: framesDecoded, framesDroppedBySink: framesDropped,
                framesRejectedBySourceOrder: framesRejectedBySourceOrder,
                framesReplacedWhilePending: framesReplacedWhilePending,
                lastRenderTimestampNanoseconds: lastRenderTimestampNanoseconds,
                lastSourceRTPTimestamp: lastSourceRTPTimestamp,
                frameWidth: sentWidth, frameHeight: sentHeight, color: sentColor)
        }
    }
    func stop() {
        let connection = lock.withLock { () -> NWConnection? in
            stopped = true
            pending = nil
            writer = nil
            let result = self.connection
            self.connection = nil
            return result
        }
        connection?.stateUpdateHandler = nil
        connection?.cancel()
    }
    private func connectionFailed() {
        let notify = lock.withLock { () -> Bool in
            guard !stopped, !failurePublished else { return false }
            failurePublished = true
            return true
        }
        stop()
        if notify { onFailure() }
    }
}

private final class GoogleScreenCallbackBox: @unchecked Sendable {
    weak var owner: GoogleScreenReceiver?
    func failed() { Task { @MainActor [weak owner] in owner?.failed(.transportFailed, reason: .localVideoSocket) } }
    func firstFrame() { Task { @MainActor [weak owner] in owner?.receivedFirstFrame() } }
}

private final class GoogleScreenNativeRetirement: @unchecked Sendable {
    var peer: RTCPeerConnection?
    var factory: RTCPeerConnectionFactory?
    var track: RTCVideoTrack?
    var controlChannel: RTCDataChannel?
    let renderer: RTCVideoRenderer

    init(
        peer: RTCPeerConnection?, factory: RTCPeerConnectionFactory?, track: RTCVideoTrack?,
        controlChannel: RTCDataChannel?, renderer: RTCVideoRenderer
    ) {
        self.peer = peer
        self.factory = factory
        self.track = track
        self.controlChannel = controlChannel
        self.renderer = renderer
    }

    func drain() {
        track?.remove(renderer)
        controlChannel?.delegate = nil
        controlChannel?.close()
        peer?.delegate = nil
        peer?.close()
        controlChannel = nil
        track = nil
        peer = nil
        factory = nil
    }
}

actor GoogleScreenDiagnostics {
    static let shared = GoogleScreenDiagnostics(
        url: ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "")
            ? nil
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "\(RelayIdentity.current.storageName)/Diagnostics/google-video.json"))

    struct Receiver: Codable, Sendable {
        var framesDecoded: UInt64 = 0
        var framesDroppedBySink: UInt64 = 0
        var framesRejectedBySourceOrder: UInt64 = 0
        var framesReplacedWhilePending: UInt64 = 0
        var lastRenderTimestampNanoseconds: Int64?
        var lastSourceRTPTimestamp: UInt32?
        var packetsReceived: Double?
        var packetsLost: Double?
        var bytesReceived: Double?
        var nackCount: Double?
        var pliCount: Double?
        var framesReceived: Double?
        var receivedFramesPerSecond: Double?
        var sampledAtUptime: TimeInterval?
        var framesDropped: Double?
        var framesDecodedByRTP: Double?
        var freezeCount: Double?
        var totalFreezesDurationSeconds: Double?
        var totalAssemblyTimeSeconds: Double?
        var framesAssembledFromMultiplePackets: Double?
        var jitterSeconds: Double?
        var jitterBufferDelaySeconds: Double?
        var jitterBufferEmittedCount: Double?
        var jitterBufferTargetDelaySeconds: Double?
        var jitterBufferMinimumDelaySeconds: Double?
        var totalDecodeTimeSeconds: Double?
        var framesPerSecond: Double?
        var frameWidth: Int = 0
        var frameHeight: Int = 0
        var decoderImplementation: String?
        var selectedIceRoundTripTimeSeconds: Double?
        var availableIncomingBitrate: Double?
        var localCandidateType: String?
        var remoteCandidateType: String?
        var transportProtocol: String?
        var relayProtocol: String?
        var intervalBufferMilliseconds: Double?
        var intervalDecodeMilliseconds: Double?
        var decoderTiming: GoogleVideoDecoderTelemetry.Snapshot?
        var renderColorMatrix: UInt8?
        var renderFullRange: Bool?

        var status: String {
            guard let transportProtocol else { return L10n.render("실시간 영상, 경로 확인 중") }
            let relayed = localCandidateType == "relay" || remoteCandidateType == "relay"
            var parts = [
                L10n.render("실시간 \(transportProtocol.uppercased()) \(relayed ? L10n.render("중계") : L10n.render("직결"))")
            ]
            if let seconds = selectedIceRoundTripTimeSeconds, seconds.isFinite, seconds >= 0 {
                parts.append("RTT \(Int((seconds * 1_000).rounded())) ms")
            }
            if let delay = intervalBufferMilliseconds, delay.isFinite, delay >= 0 {
                parts.append(L10n.render("수신 대기 \(Int(delay.rounded())) ms"))
            }
            return parts.joined(separator: ", ")
        }
    }

    struct Snapshot: Codable, Sendable {
        var updatedAt: String
        var session: String = ""
        var connected = false
        var controlConnected = false
        var controlFramesSent: UInt64 = 0
        var controlFramesReceived: UInt64 = 0
        var controlBytesSent: UInt64 = 0
        var controlBytesReceived: UInt64 = 0
        var gatewayControl: GatewayControlProgress?
        var firstDecoded = false
        var codec: String?
        var failureReason: String?
        var sender: GoogleScreenSendStats?
        var receiver = Receiver()
    }

    private let url: URL?
    private let sleep: @Sendable (Duration) async throws -> Void
    private var value = Snapshot(updatedAt: "")
    private var activeSession: String?
    private var dirty = false
    private var previousReceiver: Receiver?
    private var trafficObservation: ApplicationTrafficObservation?
    private var pendingWrite: Task<Void, Never>?
    private let timestampFormatter = ISO8601DateFormatter()

    init(url: URL?, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.url = url
        self.sleep = sleep
    }

    func reset(session: String) {
        pendingWrite?.cancel()
        pendingWrite = nil
        previousReceiver = nil
        trafficObservation = nil
        activeSession = session
        value = Snapshot(updatedAt: timestamp(), session: session)
        scheduleWrite()
    }
    func stopped(session: String) {
        guard activeSession == session else { return }
        activeSession = nil
        value.connected = false
        value.controlConnected = false
        dirty = true
        _ = flush()
    }
    func failed(session: String, reason: GoogleScreenFailureReason) {
        guard value.session == session else { return }
        value.failureReason = reason.rawValue
        dirty = true
        _ = flush()
    }
    func connected(session: String) {
        guard activeSession == session else { return }
        value.connected = true
        scheduleWrite()
    }
    func controlConnected(session: String) {
        guard activeSession == session else { return }
        value.controlConnected = true
        scheduleWrite()
    }
    func gatewayControl(_ progress: GatewayControlProgress, session: String) {
        guard activeSession == session else { return }
        value.gatewayControl = progress
        scheduleWrite()
    }
    func trafficObservation(session expected: String) -> ApplicationTrafficObservation? {
        guard activeSession == expected, let observation = trafficObservation else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - observation.observedAtUptime
        return age >= 0 && age <= 6 ? observation : nil
    }
    func controlSent(bytes: Int, session: String) {
        guard activeSession == session else { return }
        value.controlFramesSent &+= 1
        value.controlBytesSent &+= UInt64(max(0, bytes))
        scheduleWrite()
    }
    func controlReceived(bytes: Int, session: String) {
        guard activeSession == session else { return }
        value.controlFramesReceived &+= 1
        value.controlBytesReceived &+= UInt64(max(0, bytes))
        scheduleWrite()
    }
    func firstDecoded(session: String) {
        guard activeSession == session else { return }
        value.firstDecoded = true
        scheduleWrite()
    }
    func codec(_ codec: String, session: String) {
        guard activeSession == session else { return }
        if codec.utf8.count <= 16 { value.codec = codec }
        scheduleWrite()
    }
    func sender(_ stats: GoogleScreenSendStats, codec: String?, session: String) {
        guard activeSession == session else { return }
        value.sender = stats
        if let codec, codec.utf8.count <= 16 { value.codec = codec }
        scheduleWrite()
    }
    func receiver(_ stats: Receiver, session: String) -> String? {
        guard activeSession == session else { return nil }
        var current = stats
        let interval = VideoReceiveInterval(
            delay: stats.jitterBufferDelaySeconds, emitted: stats.jitterBufferEmittedCount,
            decodeTime: stats.totalDecodeTimeSeconds, decoded: stats.framesDecodedByRTP,
            previousDelay: previousReceiver?.jitterBufferDelaySeconds,
            previousEmitted: previousReceiver?.jitterBufferEmittedCount,
            previousDecodeTime: previousReceiver?.totalDecodeTimeSeconds,
            previousDecoded: previousReceiver?.framesDecodedByRTP)
        current.intervalBufferMilliseconds = interval.bufferMilliseconds
        current.intervalDecodeMilliseconds = interval.decodeMilliseconds
        previousReceiver = stats
        if let bytes = current.bytesReceived, bytes.isFinite, bytes >= 0, bytes < Double(UInt64.max),
            let sampled = current.sampledAtUptime, sampled.isFinite, sampled >= 0
        {
            let received = UInt64(bytes).addingReportingOverflow(value.controlBytesReceived)
            trafficObservation =
                received.overflow
                ? nil
                : .init(
                    totals: .init(sentBytes: value.controlBytesSent, receivedBytes: received.partialValue),
                    observedAtUptime: sampled)
        } else {
            trafficObservation = nil
        }
        value.receiver = current
        scheduleWrite()
        return current.status
    }

    private func scheduleWrite() {
        dirty = true
        guard pendingWrite == nil, url != nil else { return }
        pendingWrite = Task { [weak self, sleep] in
            do { try await sleep(.seconds(30)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    @discardableResult func flush() -> Bool {
        pendingWrite?.cancel()
        pendingWrite = nil
        guard dirty, let url else { return true }
        value.updatedAt = timestamp()
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            dirty = false
            return true
        } catch { return false }
    }

    private func timestamp() -> String { timestampFormatter.string(from: Date()) }
}

@MainActor
final class GoogleScreenReceiver: NSObject {
    struct Options: Sendable, Equatable {
        static let bitrateRange = 100_000...30_000_000
        let requestedSize: Int
        let requestedFPS: Int
        let requestedBitrate: Int
        let maxSize: Int
        let fps: Int
        let bitrate: Int
        let codec: String
        var localBitrateMbps: Int?
        var internetBitrateMbps: Int?

        init(
            maxSize: Int, fps: Int, bitrate: Int, codec: String, localBitrateMbps: Int? = nil,
            internetBitrateMbps: Int? = nil
        ) {
            requestedSize = maxSize
            requestedFPS = fps
            requestedBitrate = bitrate
            self.maxSize = min(max(maxSize, 320), 2_560)
            self.fps = min(max(fps, 5), 60)
            self.bitrate = min(max(bitrate, 100_000), 30_000_000)
            self.codec = codec.lowercased() == "h265" ? "h265" : "h264"
            self.localBitrateMbps = localBitrateMbps
            self.internetBitrateMbps = internetBitrateMbps
        }
    }

    struct Geometry: Sendable, Equatable {
        let physicalWidth: Int
        let physicalHeight: Int
    }

    private static let retirementQueue = DispatchQueue(label: "local.androidrelay.google-video-retirement")
    private static let webRTCInitialized: Bool = {
        RTCInitFieldTrialDictionary(GoogleWebRTCConfiguration.receiverFieldTrials)
        return RTCInitializeSSL()
    }()
    private let client: RelayWebSocketClient?
    private let viewOnlyProjection: Bool
    private let realtimeResource: String?
    var realtimeGatewayControl: GatewayRealtimeControl?
    private let signalSender: @MainActor (GoogleScreenMediaSignal) async throws -> Void
    private let onFailure: @MainActor () -> Void
    private let onStatus: @MainActor (String) -> Void
    private let callbackBox: GoogleScreenCallbackBox
    nonisolated private let frameSink: GoogleScreenFrameSink
    private var session = ""
    private var trafficSource: ApplicationTrafficSource?
    private var peer: RTCPeerConnection?
    private var factory: RTCPeerConnectionFactory?
    private var remoteTrack: RTCVideoTrack?
    private var controlChannel: RTCDataChannel?
    private let decoderTelemetry = GoogleVideoDecoderTelemetry()
    private var queuedCandidates: [RTCIceCandidate] = []
    private let localCandidates = GoogleLocalCandidateQueue()
    private var remoteDescriptionSet = false
    private var geometryContinuation: CheckedContinuation<Geometry, Error>?
    private var controlContinuation: CheckedContinuation<Void, Error>?
    private var mediaContinuation: CheckedContinuation<Void, Error>?
    private var mediaConnected = false
    private var answeredGeometry: Geometry?
    private var controlOpened = false
    private var controlRegistered = false
    private var terminalError: Error?
    private var setupTimeout: Task<Void, Never>?
    var recoveryRemaining: (@MainActor () -> TimeInterval?)?
    var onDecodedFrame: (@MainActor () -> Void)?
    private nonisolated let firstDecodedReceipt = GoogleFirstDecodedReceipt()
    private var statsTask: Task<Void, Never>?
    private var receivedFrameRate = ReceivedFrameRate()
    private var captureWatchdog: Task<Void, Never>?
    private var captureConnected = false
    private var lastCaptureSnapshot: MirrorCaptureSnapshot?
    private var lastPublishedCaptureEpoch: UInt64?
    private(set) var quality: MirrorStreamQuality?
    private let supportsLiveBitrate: Bool
    private var bitrateControl: GoogleScreenBitrateControl?
    var liveBitrateCap: MirrorLiveBitrateCap? { bitrateControl?.current }
    func setLiveBitrateCap(_ megabits: Int, for carrier: MirrorVideoCarrier) async -> Bool {
        await bitrateControl?.setCap(megabits, for: carrier) ?? false
    }
    private(set) var failureReason: GoogleScreenFailureReason?
    private var physicalGeometry: Geometry?
    private var geometryFence = CaptureGeometryFence()
    private var progressV2 = false
    var onQualityChange: (() -> Void)?
    private(set) var firstFramePolicy = ScreenFirstFramePolicy()
    private(set) var captureState: ScreenFirstFramePolicy.Action = .waiting
    var onCaptureStateChange: (@MainActor () -> Void)?
    private var callbacksSuppressed = false
    private var failurePublished = false
    private var disconnectedRecovery: Task<Void, Never>?
    private var earlyControl = GoogleControlRegistrationBuffer()
    private var lastControlProgress = -Double.infinity
    private var offerDispatchStarted = false
    private var offerSent = false
    private var stopSignalSent = false
    private var offerContinuations: [UUID: CheckedContinuation<RTCSessionDescription, Error>] = [:]
    private var voidContinuations: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var signalWriteTasks: [UUID: Task<Void, Never>] = [:]

    init(
        client: RelayWebSocketClient? = nil, realtimeResource: String? = nil, viewOnlyProjection: Bool = false,
        supportsLiveBitrate: Bool = false,
        signalSender: (@MainActor (GoogleScreenMediaSignal) async throws -> Void)? = nil,
        onStatus: @escaping @MainActor (String) -> Void = { _ in },
        onFailure: @escaping @MainActor () -> Void
    ) {
        self.client = client
        self.supportsLiveBitrate = supportsLiveBitrate
        self.viewOnlyProjection = viewOnlyProjection
        self.realtimeResource = realtimeResource
        self.signalSender =
            signalSender ?? { signal in
                guard let client else { throw GatewayError.closed }
                try await client.gatewayConnection().signal(signal)
            }
        self.onFailure = onFailure
        self.onStatus = onStatus
        let callbackBox = GoogleScreenCallbackBox()
        self.callbackBox = callbackBox
        self.frameSink = GoogleScreenFrameSink(
            onFailure: { [weak callbackBox] in callbackBox?.failed() },
            onFirstFrame: { [weak callbackBox] in callbackBox?.firstFrame() })
        super.init()
        callbackBox.owner = self
    }

    func start(token: String, options: Options, localOnly: Bool = false, phoneVersion: Int64? = nil) async throws
        -> Geometry
    {
        quality = MirrorStreamQuality(
            requestedSize: options.requestedSize, requestedFPS: options.requestedFPS,
            requestedBitrate: options.requestedBitrate,
            requestedCodec: MirrorStreamQuality.Codec(rawValue: options.codec) ?? .h264,
            admittedBitrate: options.bitrate)
        guard peer == nil, token.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw GoogleScreenReceiverError.invalidOptions
        }
        guard Self.webRTCInitialized else { throw GoogleScreenReceiverError.unavailable }
        session = UUID().uuidString.lowercased()
        if supportsLiveBitrate {
            let control = GoogleScreenBitrateControl(
                session: session,
                localMbps: min(20, options.localBitrateMbps ?? options.bitrate / 1_000_000),
                internetMbps: min(20, options.internetBitrateMbps ?? options.bitrate / 1_000_000),
                startMbps: options.bitrate / 1_000_000, phoneVersion: phoneVersion
            ) { [weak self] signal in
                guard let self else { throw GatewayError.closed }
                try await sendTracked(signal)
            }
            bitrateControl = control
            control.onChange = { [weak self, weak control] in
                guard let self, let control else { return }
                quality?.useLiveCap(control.applied)
                quality?.liveBitrateCap = control.current
                quality?.adaptationFailure = control.failure
                onQualityChange?()
            }
        }
        await GoogleScreenDiagnostics.shared.reset(session: session)
        let trafficSession = session
        trafficSource?.retire()
        trafficSource = ApplicationTrafficSource(
            route: .googleVideo, basis: .googleRTPAndControlPayload,
            observationProvider: { await GoogleScreenDiagnostics.shared.trafficObservation(session: trafficSession) })
        do {
            let configuration = RTCConfiguration()
            configuration.sdpSemantics = .unifiedPlan
            configuration.bundlePolicy = .maxBundle
            configuration.rtcpMuxPolicy = .require
            configuration.tcpCandidatePolicy = .disabled
            configuration.continualGatheringPolicy = .gatherContinually
            configuration.iceServers = localOnly ? [] : [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])]
            let factory = RTCPeerConnectionFactory(
                encoderFactory: RTCDefaultVideoEncoderFactory(),
                decoderFactory: GoogleMeasuredVideoDecoderFactory(telemetry: decoderTelemetry))
            self.factory = factory
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: self)
            else {
                throw GoogleScreenReceiverError.unavailable
            }
            self.peer = peer
            let receiver = RTCRtpTransceiverInit()
            receiver.direction = .recvOnly
            guard peer.addTransceiver(of: .video, init: receiver) != nil else {
                throw GoogleScreenReceiverError.unavailable
            }
            if realtimeResource == nil || realtimeGatewayControl != nil {
                let controlConfiguration = RTCDataChannelConfiguration()
                controlConfiguration.isOrdered = true
                controlConfiguration.maxPacketLifeTime = -1
                controlConfiguration.maxRetransmits = -1
                controlConfiguration.isNegotiated = false
                let label =
                    realtimeGatewayControl == nil ? RelayGoogleControlContract.label : GatewayRealtimeControl.label
                controlConfiguration.protocol = label
                guard
                    let control = peer.dataChannel(
                        forLabel: label,
                        configuration: controlConfiguration
                    )
                else { throw GoogleScreenReceiverError.unavailable }
                control.delegate = self
                controlChannel = control
            }
            let setupBudget =
                recoveryRemaining?().map { min(MirrorTiming.receiverSetup, .seconds($0)) }
                ?? MirrorTiming.receiverSetup
            guard setupBudget > .zero else { throw GoogleScreenReceiverError.setupTimedOut }
            setupTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: setupBudget) } catch { return }
                self?.failed(.setupTimedOut, reason: .setupTimeout)
            }
            let offer = try await createOffer(peer, constraints: constraints)
            try await setLocalDescription(offer, on: peer)
            let signal = GoogleScreenMediaSignal(
                session: session, type: .offer, token: token,
                maxSize: options.maxSize, fps: options.fps, bitrate: options.bitrate,
                codec: options.codec, sdp: offer.sdp, captureProgressVersion: 2)
            guard signal.isValid else { throw GoogleScreenReceiverError.invalidOptions }
            offerDispatchStarted = true
            try await sendTracked(signal)
            guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
            offerSent = true
            await ProductDiagnostics.shared.record("screen.googleOfferSent")
            try await flushLocalCandidates()
            guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
            statsTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: MirrorTiming.receiverStats) } catch { return }
                    self?.collectStats()
                }
            }
            let geometry = try await waitForGeometry()
            guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
            if realtimeResource != nil {
                if !mediaConnected { try await withCheckedThrowingContinuation { mediaContinuation = $0 } }
                guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
                if realtimeGatewayControl == nil {
                    setupTimeout?.cancel()
                    setupTimeout = nil
                    return geometry
                }
            }
            try await waitForControlOpen()
            if realtimeGatewayControl != nil {
                controlRegistered = true
                await GoogleScreenDiagnostics.shared.controlConnected(session: session)
                await ProductDiagnostics.shared.record("screen.googleControlReady")
                setupTimeout?.cancel()
                setupTimeout = nil
                return geometry
            }
            let transport = RelayGoogleControlTransport(
                generation: session, token: token,
                sendFrame: { [weak self] frame in
                    guard let self else { return false }
                    return await self.sendControlFrame(frame)
                },
                failTransport: { [weak self] in
                    await self?.controlTransportFailed()
                })
            guard let client else { throw GatewayError.closed }
            let installed = await client.installGoogleControlTransport(transport)
            guard installed else {
                throw GoogleScreenReceiverError.transportFailed
            }
            guard !callbacksSuppressed else {
                await client.removeGoogleControlTransport(generation: session)
                throw terminalError ?? CancellationError()
            }
            controlRegistered = true
            for frame in earlyControl.registered() { client.offerGoogleControlFrame(frame, generation: session) }
            await GoogleScreenDiagnostics.shared.controlConnected(session: session)
            await ProductDiagnostics.shared.record("screen.googleControlReady")
            setupTimeout?.cancel()
            setupTimeout = nil
            return geometry
        } catch {
            stopInternal(resumeWith: error)
            throw error
        }
    }

    func handle(_ envelope: RelayEnvelope) async {
        guard !callbacksSuppressed, envelope.kind == .screenSignal,
            let signal = try? envelope.decodedPayload(as: GoogleScreenMediaSignal.self),
            signal.resourceID == realtimeResource, signal.session == session, signal.isValid
        else { return }
        do {
            switch signal.type {
            case .answer:
                guard !remoteDescriptionSet, let peer, let sdp = signal.sdp,
                    let width = signal.physicalWidth, let height = signal.physicalHeight
                else {
                    throw GoogleScreenReceiverError.invalidSignal
                }
                progressV2 = signal.captureProgressVersion == 2
                _ = geometryFence.admit(signal.stats?.captureGeneration)
                physicalGeometry = Geometry(physicalWidth: width, physicalHeight: height)
                if let stats = signal.stats {
                    observeCapture(stats, progressV2: progressV2)
                    quality?.observe(stats, codec: signal.codec)
                    onQualityChange?()
                }
                let answer = RTCSessionDescription(type: .answer, sdp: sdp)
                try await setRemoteDescription(answer, on: peer)
                remoteDescriptionSet = true
                if let codec = signal.codec {
                    await GoogleScreenDiagnostics.shared.codec(codec, session: signal.session)
                }
                for candidate in queuedCandidates { try await add(candidate, to: peer) }
                queuedCandidates.removeAll(keepingCapacity: false)
                attachRemoteTrackIfAvailable()
                finishGeometry(Geometry(physicalWidth: width, physicalHeight: height))
            case .candidate:
                guard let peer, let text = signal.candidate, let line = signal.mline else {
                    throw GoogleScreenReceiverError.invalidSignal
                }
                let candidate = RTCIceCandidate(sdp: text, sdpMLineIndex: Int32(line), sdpMid: signal.mid)
                if remoteDescriptionSet {
                    do { try await add(candidate, to: peer) } catch { if !mediaConnected { throw error } }
                } else {
                    guard queuedCandidates.count < 64 else { throw GoogleScreenReceiverError.invalidSignal }
                    queuedCandidates.append(candidate)
                }
            case .stats:
                guard geometryFence.admit(progressV2 ? signal.stats?.captureGeneration : nil) else { return }
                if !viewOnlyProjection, progressV2, let old = physicalGeometry, let width = signal.physicalWidth,
                    let height = signal.physicalHeight,
                    [width, height].sorted() != [old.physicalWidth, old.physicalHeight].sorted()
                {
                    failed(.transportFailed, reason: .geometryChanged)
                    return
                }
                if let width = signal.physicalWidth, let height = signal.physicalHeight {
                    physicalGeometry = Geometry(physicalWidth: width, physicalHeight: height)
                }
                if let stats = signal.stats {
                    observeCapture(stats, progressV2: progressV2)
                    quality?.observe(stats, codec: signal.codec)
                    onQualityChange?()
                    await GoogleScreenDiagnostics.shared.sender(stats, codec: signal.codec, session: signal.session)
                }
            case .failed:
                failed(.transportFailed, reason: signal.reason == "geometry_changed" ? .geometryChanged : .senderFailed)
            case .stop:
                failed(.transportFailed, reason: .senderStopped)
            case .bitrateApplied:
                bitrateControl?.receive(signal)
            case .offer, .refresh, .bitrate:
                break
            }
        } catch {
            failed(error as? GoogleScreenReceiverError ?? .invalidSignal, reason: .invalidSignal)
        }
    }

    func observeCapture(_ stats: GoogleScreenSendStats, progressV2: Bool) {
        if firstFramePolicy.screenIsOff { _ = firstFramePolicy.poll(at: ProcessInfo.processInfo.systemUptime) }
        firstFramePolicy.observe(
            realFrames: stats.realFramesCaptured, displayState: stats.displayState,
            generation: progressV2 ? stats.captureGeneration : nil,
            generationFrames: progressV2 ? stats.generationFrames : nil,
            ageMilliseconds: stats.lastRealFrameAgeMilliseconds, captureState: stats.captureState,
            at: ProcessInfo.processInfo.systemUptime)
        checkCapture()
    }

    func observeGatewayControl(_ progress: GatewayControlProgress) {
        let current = session
        Task { await GoogleScreenDiagnostics.shared.gatewayControl(progress, session: current) }
    }

    private var videoPaused = false
    func setVideoPaused(_ paused: Bool) {
        guard videoPaused != paused else { return }
        videoPaused = paused
        if paused {
            captureWatchdog?.cancel()
            captureWatchdog = nil
        } else {
            if !progressV2 { firstFramePolicy.retry(at: ProcessInfo.processInfo.systemUptime) }
            checkCapture()
        }
    }

    private func checkCapture() {
        guard !callbacksSuppressed, !videoPaused else { return }
        let action = firstFramePolicy.poll(at: ProcessInfo.processInfo.systemUptime)
        if action == .refresh && !progressV2 { refresh() }
        captureState = action == .refresh ? .waiting : action
        publishCaptureIfChanged()
        reconcileCaptureWatchdog()
    }

    func retryCapture() {
        firstFramePolicy.retry(at: ProcessInfo.processInfo.systemUptime)
        captureState = .waiting
        refresh()
        publishCaptureIfChanged()
        reconcileCaptureWatchdog()
    }

    func phoneWakeRequested() {
        if captureState != .ready { retryCapture() }
    }

    private func startCaptureWatchdog() {
        captureConnected = true
        firstFramePolicy.connected(at: ProcessInfo.processInfo.systemUptime)
        checkCapture()
    }

    private func publishCaptureIfChanged() {
        let snapshot = MirrorCaptureSnapshot(state: captureState, policy: firstFramePolicy)
        guard snapshot != lastCaptureSnapshot || firstFramePolicy.rendererEpoch != lastPublishedCaptureEpoch else {
            return
        }
        lastCaptureSnapshot = snapshot
        lastPublishedCaptureEpoch = firstFramePolicy.rendererEpoch
        onCaptureStateChange?()
    }

    private func reconcileCaptureWatchdog() {
        guard captureConnected, !callbacksSuppressed, !videoPaused,
            (captureState == .waiting && firstFramePolicy.realFrames != nil && firstFramePolicy.displayState == "on")
        else {
            captureWatchdog?.cancel()
            captureWatchdog = nil
            return
        }
        guard captureWatchdog == nil else { return }
        captureWatchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: MirrorTiming.captureWatchdog) } catch { return }
                guard let self, !callbacksSuppressed else { return }
                checkCapture()
            }
        }
    }

    func attachVideo(_ connection: NWConnection, alreadyStarted: Bool = false) {
        frameSink.attach(connection, alreadyStarted: alreadyStarted)
    }

    func refresh() {
        guard !callbacksSuppressed, offerSent else { return }
        let signal = GoogleScreenMediaSignal(session: session, type: .refresh)
        Task { @MainActor [weak self] in
            guard let self, !callbacksSuppressed else { return }
            do { try await signalSender(boundSignal(signal)) } catch {
                guard !callbacksSuppressed else { return }
                await ProductDiagnostics.shared.record("screen.refreshHintFailed.keptMedia")
            }
        }
    }

    func stop() {
        guard !callbacksSuppressed else { return }
        stopInternal(resumeWith: CancellationError())
    }

    fileprivate func failed(_ error: GoogleScreenReceiverError, reason: GoogleScreenFailureReason = .transport) {
        guard !callbacksSuppressed, !failurePublished else { return }
        failurePublished = true
        failureReason = reason
        let failedSession = session
        Task {
            await ProductDiagnostics.shared.record("screen.googleFailure." + reason.rawValue)
            await GoogleScreenDiagnostics.shared.failed(session: failedSession, reason: reason)
        }
        stopInternal(resumeWith: error)
        onFailure()
    }

    fileprivate func receivedFirstFrame() {
        guard !callbacksSuppressed else { return }
        Task { [session] in
            await ProductDiagnostics.shared.record("screen.googleFirstDecoded")
            await GoogleScreenDiagnostics.shared.firstDecoded(session: session)
        }
    }

    private func waitForGeometry() async throws -> Geometry {
        if let terminalError { throw terminalError }
        if let answeredGeometry { return answeredGeometry }
        return try await withCheckedThrowingContinuation { geometryContinuation = $0 }
    }

    private func waitForControlOpen() async throws {
        if let terminalError { throw terminalError }
        if controlOpened { return }
        try await withCheckedThrowingContinuation { controlContinuation = $0 }
    }

    private nonisolated let controlCapacity = RelayCapacitySignal()
    private let controlSendTurns = RelaySendTurns()

    func sendGatewayControl(_ frame: Data) async -> Bool {
        guard realtimeGatewayControl != nil, controlRegistered,
            frame.count <= GatewayRealtimeControl.maximumFrameBytes
        else { return false }
        return await sendControlFrame(frame)
    }

    private func sendControlFrame(_ frame: Data) async -> Bool {
        do { try await controlSendTurns.acquire(0) } catch { return false }
        defer { Task { await controlSendTurns.release(0) } }
        guard !Task.isCancelled else { return false }
        guard !callbacksSuppressed, let channel = controlChannel, channel.readyState == .open,
            !frame.isEmpty, frame.count <= RelayGoogleControlContract.maximumFrameBytes
        else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + MirrorTiming.controlDrainSeconds
        let size = UInt64(frame.count)
        while true {
            let revision = controlCapacity.revision(0)
            guard !callbacksSuppressed, controlChannel === channel, channel.readyState == .open else { return false }
            if channel.bufferedAmount <= RelayGoogleControlContract.maximumBufferedBytes - size { break }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                if realtimeGatewayControl == nil { failed(.transportFailed, reason: .controlBackpressure) }
                return false
            }
            do {
                try await controlCapacity.wait(
                    lane: 0, after: revision, timeout: max(0.01, deadline - ProcessInfo.processInfo.systemUptime))
            } catch {
                if !Task.isCancelled, !callbacksSuppressed, realtimeGatewayControl == nil {
                    failed(.transportFailed, reason: .controlBackpressure)
                }
                return false
            }
        }
        let accepted = channel.sendData(RTCDataBuffer(data: frame, isBinary: true))
        if accepted {
            Task { [session] in await GoogleScreenDiagnostics.shared.controlSent(bytes: frame.count, session: session) }
        } else if realtimeGatewayControl == nil {
            failed(.transportFailed, reason: .controlSend)
        }
        return accepted
    }

    private func controlTransportFailed() { failed(.transportFailed, reason: .controlTransport) }

    fileprivate func controlStateChanged(_ channel: RTCDataChannel) {
        guard !callbacksSuppressed, controlChannel === channel else { return }
        switch channel.readyState {
        case .open:
            guard !controlOpened else { return }
            controlOpened = true
            controlContinuation?.resume()
            controlContinuation = nil
        case .closing, .closed:
            failed(.transportFailed, reason: .controlClosed)
        case .connecting:
            break
        @unknown default:
            failed(.transportFailed, reason: .controlClosed)
        }
    }

    fileprivate func receivedControlFrame(_ frame: Data, from channel: RTCDataChannel) {
        guard !callbacksSuppressed, controlOpened, controlChannel === channel,
            !frame.isEmpty, frame.count <= RelayGoogleControlContract.maximumFrameBytes
        else {
            failed(.transportFailed, reason: .controlFrame)
            return
        }
        if let realtimeGatewayControl {
            guard controlRegistered else {
                failed(.transportFailed, reason: .controlFrame)
                return
            }
            do { try realtimeGatewayControl.receive(frame) } catch {
                failed(.transportFailed, reason: .controlFrame)
                return
            }
        } else {
            do {
                for buffered in try earlyControl.offer(frame, registered: controlRegistered) {
                    client?.offerGoogleControlFrame(buffered, generation: session)
                }
            } catch {
                failed(.transportFailed, reason: .controlFrame)
                return
            }
        }
        lastControlProgress = ProcessInfo.processInfo.systemUptime
        let trafficSession = session
        Task { await GoogleScreenDiagnostics.shared.controlReceived(bytes: frame.count, session: trafficSession) }
    }

    fileprivate func rejectedControlFrame(from channel: RTCDataChannel) {
        guard controlChannel === channel else { return }
        failed(.transportFailed, reason: .controlFrame)
    }

    private func finishGeometry(_ value: Geometry) {
        guard answeredGeometry == nil, terminalError == nil else { return }
        answeredGeometry = value
        geometryContinuation?.resume(returning: value)
        geometryContinuation = nil
    }

    private func stopInternal(resumeWith error: Error) {
        bitrateControl?.stop()
        bitrateControl = nil
        controlCapacity.close()
        realtimeGatewayControl?.close()
        realtimeGatewayControl = nil
        disconnectedRecovery?.cancel()
        disconnectedRecovery = nil
        earlyControl = GoogleControlRegistrationBuffer()
        guard !callbacksSuppressed else { return }
        let endedSession = session
        Task { await GoogleScreenDiagnostics.shared.stopped(session: endedSession) }
        signalStopIfNeeded()
        callbacksSuppressed = true
        trafficSource?.retire()
        trafficSource = nil
        setupTimeout?.cancel()
        setupTimeout = nil
        statsTask?.cancel()
        statsTask = nil
        captureWatchdog?.cancel()
        captureWatchdog = nil
        captureConnected = false
        terminalError = error
        geometryContinuation?.resume(throwing: error)
        geometryContinuation = nil
        controlContinuation?.resume(throwing: error)
        controlContinuation = nil
        mediaContinuation?.resume(throwing: error)
        mediaContinuation = nil
        mediaConnected = false
        queuedCandidates.removeAll(keepingCapacity: false)
        localCandidates.removeAll()
        let offers = offerContinuations.values
        offerContinuations.removeAll(keepingCapacity: false)
        let operations = voidContinuations.values
        voidContinuations.removeAll(keepingCapacity: false)
        let writes = signalWriteTasks.values
        signalWriteTasks.removeAll(keepingCapacity: false)
        for task in writes { task.cancel() }
        for continuation in offers { continuation.resume(throwing: error) }
        for continuation in operations { continuation.resume(throwing: error) }
        frameSink.stop()
        if controlRegistered, realtimeResource == nil {
            let generation = session
            Task { [client] in await client?.removeGoogleControlTransport(generation: generation) }
        }
        controlRegistered = false
        let retirement = GoogleScreenNativeRetirement(
            peer: peer, factory: factory, track: remoteTrack,
            controlChannel: controlChannel, renderer: self)
        peer = nil
        factory = nil
        remoteTrack = nil
        controlChannel = nil
        Self.retirementQueue.async { retirement.drain() }
    }

    private func signalStopIfNeeded() {
        guard offerDispatchStarted, !stopSignalSent else { return }
        stopSignalSent = true
        let signal = boundSignal(GoogleScreenMediaSignal(session: session, type: .stop))
        Task { [signalSender] in try? await signalSender(signal) }
    }

    private func createOffer(_ peer: RTCPeerConnection, constraints: RTCMediaConstraints) async throws
        -> RTCSessionDescription
    {
        guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
        let id = UUID()
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<RTCSessionDescription, Error>) in
            offerContinuations[id] = continuation
            peer.offer(for: constraints) { offer, error in
                let result = GoogleUncheckedSendable(value: (offer, error))
                Task { @MainActor [weak self] in
                    self?.finishOffer(id, offer: result.value.0, error: result.value.1)
                }
            }
        }
    }

    private func setLocalDescription(_ description: RTCSessionDescription, on peer: RTCPeerConnection) async throws {
        guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
        let id = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            voidContinuations[id] = continuation
            peer.setLocalDescription(description) { error in
                Task { @MainActor [weak self] in self?.finishOperation(id, error: error) }
            }
        }
    }

    private func setRemoteDescription(_ description: RTCSessionDescription, on peer: RTCPeerConnection) async throws {
        guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
        let id = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            voidContinuations[id] = continuation
            peer.setRemoteDescription(description) { error in
                Task { @MainActor [weak self] in self?.finishOperation(id, error: error) }
            }
        }
    }

    private func add(_ candidate: RTCIceCandidate, to peer: RTCPeerConnection) async throws {
        guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
        let id = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            voidContinuations[id] = continuation
            peer.add(candidate) { error in
                Task { @MainActor [weak self] in self?.finishOperation(id, error: error) }
            }
        }
    }

    private func finishOffer(_ id: UUID, offer: RTCSessionDescription?, error: Error?) {
        guard let continuation = offerContinuations.removeValue(forKey: id) else { return }
        if let offer {
            continuation.resume(returning: offer)
        } else {
            continuation.resume(throwing: error ?? GoogleScreenReceiverError.unavailable)
        }
    }

    private func finishOperation(_ id: UUID, error: Error?) {
        guard let continuation = voidContinuations.removeValue(forKey: id) else { return }
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }

    private func sendTracked(_ signal: GoogleScreenMediaSignal) async throws {
        guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
        let signal = boundSignal(signal)
        let id = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            voidContinuations[id] = continuation
            signalWriteTasks[id] = Task { @MainActor [weak self, signalSender] in
                let completionError: Error?
                do {
                    try await signalSender(signal)
                    completionError = nil
                } catch {
                    completionError = error
                }
                guard let self else { return }
                signalWriteTasks.removeValue(forKey: id)
                finishOperation(id, error: completionError)
            }
        }
    }

    private func boundSignal(_ signal: GoogleScreenMediaSignal) -> GoogleScreenMediaSignal {
        var value = signal
        value.resourceID = realtimeResource
        return value
    }

    private func flushLocalCandidates() async throws {
        guard offerSent, !callbacksSuppressed else { return }
        try await localCandidates.flush(mediaConnected: { self.mediaConnected }) { signal in
            try await sendTracked(signal)
            guard !callbacksSuppressed else { throw terminalError ?? CancellationError() }
        }
    }

    private func attachRemoteTrackIfAvailable() {
        guard remoteTrack == nil,
            let track = peer?.receivers.compactMap({ $0.track as? RTCVideoTrack }).first
        else { return }
        remoteTrack = track
        track.add(self)
    }

    private func collectStats() {
        guard !callbacksSuppressed, let peer else { return }
        let sampledSession = session
        peer.statistics { [weak self] report in
            let parsed = Self.parseStats(report)
            Task { @MainActor [weak self] in
                guard let self, !callbacksSuppressed, self.session == sampledSession else { return }
                var value = parsed
                if let sampledAt = value.sampledAtUptime {
                    value.receivedFramesPerSecond = receivedFrameRate.sample(
                        frames: value.framesReceived, at: sampledAt)
                    quality?.receivedFPS = value.receivedFramesPerSecond
                    quality?.receivedFPSObservedAt = sampledAt
                    if value.frameWidth > 0 { quality?.width = value.frameWidth }
                    if value.frameHeight > 0 { quality?.height = value.frameHeight }
                    onQualityChange?()
                }
                value.decoderTiming = decoderTelemetry.snapshot()
                let sink = frameSink.snapshot()
                value.framesDecoded = max(value.framesDecoded, sink.framesDecoded)
                value.framesDroppedBySink = sink.framesDroppedBySink
                value.framesRejectedBySourceOrder = sink.framesRejectedBySourceOrder
                value.framesReplacedWhilePending = sink.framesReplacedWhilePending
                value.lastRenderTimestampNanoseconds = sink.lastRenderTimestampNanoseconds
                value.lastSourceRTPTimestamp = sink.lastSourceRTPTimestamp
                value.renderColorMatrix = sink.color?.matrix.rawValue
                value.renderFullRange = sink.color?.fullRange
                if value.frameWidth == 0 { value.frameWidth = sink.frameWidth }
                if value.frameHeight == 0 { value.frameHeight = sink.frameHeight }
                guard let status = await GoogleScreenDiagnostics.shared.receiver(value, session: sampledSession),
                    !callbacksSuppressed, session == sampledSession
                else { return }
                onStatus(status)
                await bitrateControl?.retryIfNeeded()
            }
        }
    }

    nonisolated private static func parseStats(_ report: RTCStatisticsReport) -> GoogleScreenDiagnostics.Receiver {
        var result = GoogleScreenDiagnostics.Receiver()
        result.sampledAtUptime = ProcessInfo.processInfo.systemUptime
        var transportID: String?
        for item in report.statistics.values {
            if item.type == "inbound-rtp",
                string(item.values["kind"]) == "video" || string(item.values["mediaType"]) == "video"
            {
                result.packetsReceived = number(item.values["packetsReceived"])
                result.packetsLost = number(item.values["packetsLost"])
                result.bytesReceived = number(item.values["bytesReceived"])
                result.nackCount = number(item.values["nackCount"])
                result.pliCount = number(item.values["pliCount"])
                result.framesReceived = number(item.values["framesReceived"])
                result.framesDropped = number(item.values["framesDropped"])
                result.framesDecodedByRTP = number(item.values["framesDecoded"])
                result.freezeCount = number(item.values["freezeCount"])
                result.totalFreezesDurationSeconds = number(item.values["totalFreezesDuration"])
                result.totalAssemblyTimeSeconds = number(item.values["totalAssemblyTime"])
                result.framesAssembledFromMultiplePackets = number(item.values["framesAssembledFromMultiplePackets"])
                result.jitterSeconds = number(item.values["jitter"])
                result.jitterBufferDelaySeconds = number(item.values["jitterBufferDelay"])
                result.jitterBufferEmittedCount = number(item.values["jitterBufferEmittedCount"])
                result.jitterBufferTargetDelaySeconds = number(item.values["jitterBufferTargetDelay"])
                result.jitterBufferMinimumDelaySeconds = number(item.values["jitterBufferMinimumDelay"])
                result.totalDecodeTimeSeconds = number(item.values["totalDecodeTime"])
                result.framesPerSecond = number(item.values["framesPerSecond"])
                result.framesDecoded = UInt64(number(item.values["framesDecoded"]) ?? 0)
                result.frameWidth = Int(number(item.values["frameWidth"]) ?? 0)
                result.frameHeight = Int(number(item.values["frameHeight"]) ?? 0)
                result.decoderImplementation = bounded(string(item.values["decoderImplementation"]), maximum: 128)
                transportID = string(item.values["transportId"])
            }
        }
        let transport = transportID.flatMap { report.statistics[$0] }
        let pairID = transport.flatMap { string($0.values["selectedCandidatePairId"]) }
        let pair =
            pairID.flatMap { report.statistics[$0] } ?? report.statistics.values
            .filter { $0.type == "candidate-pair" && bool($0.values["selected"]) }
            .sorted { $0.id < $1.id }.first
            ?? report.statistics.values.filter {
                $0.type == "candidate-pair" && bool($0.values["nominated"]) && string($0.values["state"]) == "succeeded"
            }.sorted { $0.id < $1.id }.first
        if let pair {
            result.selectedIceRoundTripTimeSeconds = number(pair.values["currentRoundTripTime"])
            result.availableIncomingBitrate = number(pair.values["availableIncomingBitrate"])
            let local = string(pair.values["localCandidateId"]).flatMap { report.statistics[$0] }
            let remote = string(pair.values["remoteCandidateId"]).flatMap { report.statistics[$0] }
            let types = ["host", "srflx", "prflx", "relay"]
            result.localCandidateType = local.flatMap { string($0.values["candidateType"]) }.flatMap {
                types.contains($0) ? $0 : nil
            }
            result.remoteCandidateType = remote.flatMap { string($0.values["candidateType"]) }.flatMap {
                types.contains($0) ? $0 : nil
            }
            result.transportProtocol = local.flatMap { string($0.values["protocol"]) }.flatMap {
                ["udp", "tcp"].contains($0) ? $0 : nil
            }
            result.relayProtocol = local.flatMap { string($0.values["relayProtocol"]) }.flatMap {
                ["udp", "tcp", "tls"].contains($0) ? $0 : nil
            }
        }
        return result
    }

    nonisolated private static func number(_ value: NSObject?) -> Double? { (value as? NSNumber)?.doubleValue }
    nonisolated private static func string(_ value: NSObject?) -> String? { value as? String }
    nonisolated private static func bool(_ value: NSObject?) -> Bool { (value as? NSNumber)?.boolValue == true }
    nonisolated private static func bounded(_ value: String?, maximum: Int) -> String? {
        value.flatMap { $0.utf8.count <= maximum ? $0 : nil }
    }
}

extension GoogleScreenReceiver: RTCVideoRenderer {
    nonisolated func setSize(_ size: CGSize) {}

    nonisolated func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        frameSink.offer(frame)
        guard firstDecodedReceipt.take() else { return }
        Task { @MainActor [weak self] in
            guard let self, !callbacksSuppressed else { return }
            onDecodedFrame?()
        }
    }

    nonisolated static func pack(_ frame: RTCVideoFrame) -> GooglePackedI420? {
        let i420Frame = frame.newI420()
        guard let source = i420Frame.buffer as? RTCI420Buffer else { return nil }
        let sourceWidth = Int(source.width)
        let sourceHeight = Int(source.height)
        let rotated = frame.rotation == ._90 || frame.rotation == ._270
        let width = rotated ? sourceHeight : sourceWidth
        let height = rotated ? sourceWidth : sourceHeight
        let chromaWidth = (width + 1) / 2
        let chromaHeight = (height + 1) / 2
        let size = GoogleScreenWire.expectedFrameBytes(width: width, height: height)
        guard size > 0, size <= GoogleScreenWire.maximumFrameBytes else { return nil }
        if frame.rotation == ._0, Int(source.strideY) == width, Int(source.strideU) == chromaWidth,
            Int(source.strideV) == chromaWidth,
            source.dataU == source.dataY + width * height, source.dataV == source.dataU + chromaWidth * chromaHeight
        {
            let pixels = Data(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: source.dataY), count: size,
                deallocator: .custom { _, _ in withExtendedLifetime(source) {} })
            return GooglePackedI420(
                width: width, height: height,
                presentationTimeMicroseconds: UInt64(max(0, frame.timeStampNs / 1_000)), pixels: pixels,
                color: GoogleI420Color.from(frame))
        }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        let y = storage.assumingMemoryBound(to: UInt8.self)
        let u = y.advanced(by: width * height)
        let v = u.advanced(by: chromaWidth * chromaHeight)
        RTCYUVHelper.i420Rotate(
            source.dataY, srcStrideY: source.strideY,
            srcU: source.dataU, srcStrideU: source.strideU,
            srcV: source.dataV, srcStrideV: source.strideV,
            dstY: y, dstStrideY: Int32(width), dstU: u, dstStrideU: Int32(chromaWidth),
            dstV: v, dstStrideV: Int32(chromaWidth), width: Int32(sourceWidth),
            height: Int32(sourceHeight), mode: frame.rotation)
        let pixels = Data(
            bytesNoCopy: storage, count: size, deallocator: .custom { pointer, _ in pointer.deallocate() })
        return GooglePackedI420(
            width: width, height: height,
            presentationTimeMicroseconds: UInt64(max(0, frame.timeStampNs / 1_000)), pixels: pixels,
            color: GoogleI420Color.from(frame))
    }
}

private final class GoogleFirstDecodedReceipt: @unchecked Sendable {
    private let lock = NSLock()
    private var delivered = false
    func take() -> Bool {
        lock.withLock {
            guard !delivered else { return false }
            delivered = true
            return true
        }
    }
}

extension GoogleScreenReceiver: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection, didChangeLocalCandidate local: RTCIceCandidate,
        remoteCandidate remote: RTCIceCandidate, lastReceivedMs: Int32, changeReason: String
    ) {
        let carrier = GoogleScreenBitrateControl.carrier(local: local.sdp, remote: remote.sdp)
        Task { @MainActor [weak self] in
            guard let self, !callbacksSuppressed else { return }
            await bitrateControl?.updateCarrier(carrier)
        }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        dataChannel.close()
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let text = candidate.sdp
        let mid = candidate.sdpMid
        let line = Int(candidate.sdpMLineIndex)
        Task { @MainActor [weak self] in
            guard let self, !callbacksSuppressed, text.utf8.count <= 4_096, (mid?.utf8.count ?? 0) <= 64,
                (0...8).contains(line)
            else { return }
            let signal = GoogleScreenMediaSignal(
                session: session, type: .candidate,
                candidate: text, mid: mid, mline: line)
            do { try localCandidates.offer(signal, mediaConnected: mediaConnected) } catch {
                failed(.invalidSignal)
                return
            }
            do { try await flushLocalCandidates() } catch { failed(.transportFailed) }
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor [weak self] in
            guard let self, !callbacksSuppressed else { return }
            switch newState {
            case .connected:
                mediaConnected = true
                mediaContinuation?.resume()
                mediaContinuation = nil
                startCaptureWatchdog()
                disconnectedRecovery?.cancel()
                disconnectedRecovery = nil
                Task { [session] in
                    await ProductDiagnostics.shared.record("screen.googleConnected")
                    await GoogleScreenDiagnostics.shared.connected(session: session)
                }
            case .disconnected:
                guard disconnectedRecovery == nil else { return }
                let began = ProcessInfo.processInfo.systemUptime
                disconnectedRecovery = Task { @MainActor [weak self] in
                    var lastProgress = began
                    var frames = self?.frameSink.snapshot().framesDecoded ?? 0
                    var control = self?.lastControlProgress ?? -Double.infinity
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: MirrorTiming.iceRecovery) } catch { return }
                        guard let self, !callbacksSuppressed else { return }
                        let received = frameSink.snapshot().framesDecoded
                        let progressed = received > frames || lastControlProgress > control
                        frames = received
                        control = lastControlProgress
                        let now = ProcessInfo.processInfo.systemUptime
                        if progressed { lastProgress = now }
                        if GoogleICEDisconnectionGrace.retain(startedAt: lastProgress, now: now, progressed: progressed)
                        {
                            continue
                        }
                        disconnectedRecovery = nil
                        failed(.transportFailed, reason: .peerClosed)
                        Task { await ProductDiagnostics.shared.record("screen.googleDisconnectedTimeout") }
                        return
                    }
                }
            case .failed, .closed:
                failed(.transportFailed, reason: .peerClosed)
            default:
                break
            }
        }
    }

    nonisolated func peerConnection(
        _ peerConnection: RTCPeerConnection,
        didStartReceivingOn transceiver: RTCRtpTransceiver
    ) {
        Task { @MainActor [weak self] in self?.attachRemoteTrackIfAvailable() }
    }
}

extension GoogleScreenReceiver: RTCDataChannelDelegate {
    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didChangeBufferedAmount amount: UInt64) {
        controlCapacity.signal(0)
    }

    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let channel = GoogleUncheckedSendable(value: dataChannel)
        Task { @MainActor [weak self] in self?.controlStateChanged(channel.value) }
    }

    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard buffer.isBinary else {
            let channel = GoogleUncheckedSendable(value: dataChannel)
            Task { @MainActor [weak self] in self?.rejectedControlFrame(from: channel.value) }
            return
        }
        let channel = GoogleUncheckedSendable(value: dataChannel)
        let frame = Data(buffer.data)
        Task { @MainActor [weak self] in self?.receivedControlFrame(frame, from: channel.value) }
    }
}
