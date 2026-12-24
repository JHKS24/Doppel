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
    private var latest: (timestamp: UInt32, at: ContinuousClock.Instant)?
    private var ticks: UInt64 = 0
    public init() {}
    public mutating func admit(rtpTimestamp: UInt32, at now: ContinuousClock.Instant = .now) -> UInt64? {
        if let latest {
            let elapsed = latest.at.duration(to: now)
            if elapsed >= .seconds(Double(0x4000_0000) / 90_000) {
                ticks += UInt64(elapsed / .seconds(1) * 90_000)
            } else {
                let delta = rtpTimestamp &- latest.timestamp
                guard delta > 0, delta < 0x8000_0000 else { return nil }
                ticks += UInt64(delta)
            }
        }
        latest = (rtpTimestamp, now)
        return ticks / 9 * 100 + ticks % 9 * 100 / 9
    }
}
