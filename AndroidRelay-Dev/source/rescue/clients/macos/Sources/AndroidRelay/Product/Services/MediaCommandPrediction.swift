import AndroidRelayCore
import Foundation
import OSLog

struct MediaCommandPrediction {
    enum Action: String {
        case play, pause, previous, next, seek
        var isSkip: Bool { self == .next || self == .previous }
    }
    let token = UUID()
    let action: Action
    let original: ProductMedia
    let projected: ProductMedia
    let pressedAt: ContinuousClock.Instant
    let timeline: MediaPlaybackTimeline
    let originalTimeline: MediaPlaybackTimeline
    var requiredTrackChangeCount: Int?

    init(
        action: Action, item: ProductMedia, position: Double, seek: Int64?, now: ContinuousClock.Instant,
        requiredTrackChangeCount: Int? = nil
    ) {
        self.action = action
        original = item
        pressedAt = now
        self.requiredTrackChangeCount = requiredTrackChangeCount
        var value = item
        value.positionMilliseconds = Int64(max(0, position))
        originalTimeline = MediaPlaybackTimeline(value, sampledAt: now)
        switch action {
        case .play:
            value.playing = true
            value.playbackSpeed = 1
        case .pause: value.playing = false
        case .seek:
            let requested = max(0, seek ?? 0)
            value.positionMilliseconds =
                item.durationMilliseconds.flatMap { $0 > 0 ? min($0, requested) : nil } ?? requested
        case .next, .previous: break
        }
        projected = value
        timeline = MediaPlaybackTimeline(value, sampledAt: now)
    }

    func isSuperseded(by sample: ProductMedia) -> Bool {
        sample.trackKey != original.trackKey && action != .next && action != .previous
    }
    func confirms(_ sample: ProductMedia, at now: ContinuousClock.Instant, trackChangeCount: Int = 0) -> Bool {
        guard !isSuperseded(by: sample) else { return false }
        switch action {
        case .play: return sample.playing
        case .pause: return !sample.playing
        case .seek:
            guard sample.trackKey == original.trackKey, !sample.hasSameTimelineSample(as: original),
                let position = sample.positionMilliseconds
            else { return false }
            let target = Double(projected.positionMilliseconds ?? 0)
            let advanced = timeline.position(at: now)
            return Double(position) >= min(target, advanced) - 1_000
                && Double(position) <= max(target, advanced) + 1_000
        case .next, .previous:
            if let requiredTrackChangeCount { return trackChangeCount >= requiredTrackChangeCount }
            if sample.trackKey != original.trackKey { return true }
            return action == .previous && !sample.hasSameTimelineSample(as: original)
                && originalTimeline.position(at: now) > 1_000 && (sample.positionMilliseconds ?? Int64.max) <= 1_000
        }
    }
}

enum MediaControlTiming {
    private static let logger = Logger(subsystem: "local.androidrelay", category: "media-control")
    static func record(action: String, result: String, pressedAt: ContinuousClock.Instant, now: ContinuousClock.Instant)
    {
        let elapsed = pressedAt.duration(to: now).components
        let milliseconds = max(0, elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
        logger.info(
            "action=\(action, privacy: .public) result=\(result, privacy: .public) press_to_state_ms=\(milliseconds)")
    }
}
