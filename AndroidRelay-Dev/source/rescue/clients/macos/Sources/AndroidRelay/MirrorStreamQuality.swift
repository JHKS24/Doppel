import AndroidRelayCore

enum MirrorVideoCarrier: Sendable { case local, internet }

struct MirrorLiveBitrateCap: Equatable, Sendable {
    let carrier: MirrorVideoCarrier
    let megabits: Int
}

struct MirrorStreamQuality: Equatable, Sendable {
    enum Codec: String, Sendable { case h264, h265 }
    let requestedSize: Int
    let requestedFPS: Int
    var requestedBitrate: Int
    let requestedCodec: Codec
    var admittedBitrate: Int
    var liveBitrateCap: MirrorLiveBitrateCap? {
        didSet { if let liveBitrateCap { requestedBitrate = liveBitrateCap.megabits * 1_000_000 } }
    }
    private(set) var appliedBitrateCap: MirrorLiveBitrateCap?
    var codec: Codec?
    var width: Int?
    var height: Int?
    var fps: Double?
    var receivedFPS: Double?
    var receivedFPSObservedAt: Double?
    var targetBitrate: Double?
    var adaptedSize: Int?
    var adaptedFPS: Int?
    var receivedVideoBitsPerSecond: Double?
    var gatewayRoundTripMilliseconds: Double?
    var laneBackpressureMilliseconds: Int64?
    var adaptationFailure: GatewayError?
    var codecChanged: Bool { codec.map { $0 != requestedCodec } ?? false }
    var bitrateLimited: Bool { admittedBitrate < requestedBitrate }
    var adapted: Bool {
        (adaptedSize.map { $0 < requestedSize } ?? false) || (adaptedFPS.map { $0 < requestedFPS } ?? false)
            || (targetBitrate.map { $0 < Double(admittedBitrate) } ?? false)
    }
    mutating func useLiveCap(_ cap: MirrorLiveBitrateCap?) {
        appliedBitrateCap = cap
        guard let cap else { return }
        liveBitrateCap = cap
        admittedBitrate = requestedBitrate
        if let targetBitrate, targetBitrate > Double(admittedBitrate) { self.targetBitrate = nil }
    }
    private static func dimension(_ value: Double?) -> Int? {
        guard let value, value.isFinite, value >= 0, value <= 8192 else { return nil }
        return Int(value)
    }
    mutating func observe(_ stats: GoogleScreenSendStats, codec: String?) {
        if let codec = codec.flatMap({ Codec(rawValue: $0.lowercased()) }) { self.codec = codec }
        fps = stats.framesPerSecond
        targetBitrate = stats.targetBitrate
        adaptedSize = Self.dimension(stats.adaptedMaxSize)
        adaptedFPS = Self.dimension(stats.adaptedMaxFPS)
    }
}
