import Foundation

public struct MediaPlaybackTimeline: Sendable {
    private let position: Double
    private let duration: Double?
    private let speed: Double
    private let sampledAt: ContinuousClock.Instant

    public init(_ item: ProductMedia, sampledAt: ContinuousClock.Instant) {
        self.position = Double(max(0, item.positionMilliseconds ?? 0))
        self.duration = item.durationMilliseconds.flatMap { $0 > 0 ? Double($0) : nil }
        let rate = item.playbackSpeed ?? 1
        self.speed = item.playing && item.positionMilliseconds != nil && rate.isFinite ? rate : 0
        self.sampledAt = sampledAt
    }

    private init(position: Double, duration: Double?, sampledAt: ContinuousClock.Instant) {
        self.position = position
        self.duration = duration
        self.speed = 0
        self.sampledAt = sampledAt
    }

    public func position(at instant: ContinuousClock.Instant) -> Double {
        let components = sampledAt.duration(to: instant).components
        let elapsed = max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
        let value = max(0, position + elapsed * 1_000 * speed)
        return duration.map { min($0, value) } ?? value
    }

    public func frozen(at instant: ContinuousClock.Instant) -> Self {
        Self(position: position(at: instant), duration: duration, sampledAt: instant)
    }
}
