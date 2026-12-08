public struct CaptureGeometryFence: Sendable {
    public private(set) var generation: Double?
    public init() {}
    public mutating func admit(_ next: Double?) -> Bool {
        guard let next else { return generation == nil }
        guard next.isFinite, next >= 0, next.rounded(.down) == next else { return false }
        if let generation, next < generation { return false }
        generation = next
        return true
    }
}

public struct DecodedFrameOrder: Sendable {
    private var latest: UInt32?
    private var ticks: UInt64 = 0
    public init() {}
    public mutating func admit(rtpTimestamp: UInt32) -> UInt64? {
        if let latest {
            let delta = rtpTimestamp &- latest
            guard delta > 0, delta < 0x8000_0000 else { return nil }
            ticks += UInt64(delta)
        }
        latest = rtpTimestamp
        return ticks / 9 * 100 + ticks % 9 * 100 / 9
    }
}
