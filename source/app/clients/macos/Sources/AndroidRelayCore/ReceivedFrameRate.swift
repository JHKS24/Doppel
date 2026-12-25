import Foundation

public struct ReceivedFrameRate: Sendable {
    private var previous: (frames: Double, time: TimeInterval)?
    public init() {}

    public mutating func sample(frames: Double?, at time: TimeInterval) -> Double? {
        guard let frames, frames.isFinite, frames >= 0, time.isFinite, time >= 0 else {
            previous = nil
            return nil
        }
        guard let old = previous else {
            previous = (frames, time)
            return nil
        }
        guard time > old.time else { return nil }
        previous = (frames, time)
        guard frames >= old.frames else { return nil }
        let rate = (frames - old.frames) / (time - old.time)
        return rate.isFinite ? rate : nil
    }
}
