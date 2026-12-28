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
    var requiredTrackChangeCount: Int64?
    private var departure: (sample: ProductMedia, timeline: MediaPlaybackTimeline, at: ContinuousClock.Instant)

    init(
        action: Action, item: ProductMedia, position: Double, seek: Int64?, now: ContinuousClock.Instant,
        requiredTrackChangeCount: Int64? = nil
    ) {
        self.action = action
        original = item
        pressedAt = now
        self.requiredTrackChangeCount = requiredTrackChangeCount
        var value = item
        value.positionMilliseconds = Int64(max(0, position))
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
        departure = (item, timeline, now)
    }

    mutating func depart(from sample: ProductMedia, timeline: MediaPlaybackTimeline, at now: ContinuousClock.Instant) {
        departure = (sample, timeline, now)
    }

    private func restarted(_ sample: ProductMedia, at now: ContinuousClock.Instant) -> Bool {
        guard departure.timeline.position(at: departure.at) > 1_000, let current = sample.positionMilliseconds,
            !sample.hasSameTimelineSample(as: departure.sample)
        else { return false }
        let elapsed = max(0, departure.at.duration(to: now) / .milliseconds(1))
        let played = sample.playing ? elapsed * max(0, sample.playbackSpeed ?? 1) : 0
        return Double(current) < departure.timeline.position(at: now) && Double(current) <= 1_000 + played
    }

    func isSuperseded(by sample: ProductMedia) -> Bool {
        action == .seek && sample.trackKey != original.trackKey
    }
    func confirms(_ sample: ProductMedia, at now: ContinuousClock.Instant) -> Bool {
        guard !isSuperseded(by: sample) else { return false }
        switch action {
        case .play: return sample.playing
        case .pause: return !sample.playing
        case .seek:
            guard !sample.hasSameTimelineSample(as: original),
                let position = sample.positionMilliseconds
            else { return false }
            let target = Double(projected.positionMilliseconds ?? 0)
            let advanced = timeline.position(at: now)
            return Double(position) >= min(target, advanced) - 1_000
                && Double(position) <= max(target, advanced) + 1_000
        case .next, .previous:
            if let requiredTrackChangeCount, let count = sample.trackChangeCount {
                return count >= requiredTrackChangeCount
            }
            return sample.trackKey != departure.sample.trackKey || action == .previous && restarted(sample, at: now)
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
