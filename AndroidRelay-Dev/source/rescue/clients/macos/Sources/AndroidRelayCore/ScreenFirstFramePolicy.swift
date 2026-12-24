import Foundation

public struct ScreenFirstFramePolicy: Sendable {
    public enum Action: Equatable, Sendable { case waiting, ready, refresh, screenOff, stalled }
    public private(set) var realFrames: Double?
    public private(set) var displayState: String?
    public private(set) var rendererEpoch: UInt64 = 0
    private var nextCheck: TimeInterval?
    private var attempts = 0
    private var baseline: Double = 0
    private var generation: Double?
    private var generationFrames: Double?
    private var fresh = false
    private var ageMilliseconds: Double?
    private var reportedStalled = false
    public init() {}
    public var screenIsOff: Bool { ["off", "doze", "doze_suspend"].contains(displayState) }
    public var allowsDecodedFrame: Bool { !screenIsOff && (realFrames == nil || fresh) }
    public mutating func observe(
        realFrames: Double?, displayState: String?,
        generation: Double? = nil, generationFrames: Double? = nil,
        ageMilliseconds: Double? = nil, captureState: String? = nil, at now: TimeInterval? = nil
    ) {
        if screenIsOff, generation == self.generation, displayState == nil || displayState == "unknown" { return }
        let changed = generation != nil && generation != self.generation
        let replaced = changed && (self.generation ?? 0) > 0
        let woke = screenIsOff && displayState == "on"
        if replaced || woke {
            rendererEpoch &+= 1
            if woke || fresh {
                attempts = 0
                if let now { nextCheck = now + 3 }
            }
        }
        if changed {
            baseline = 0
            fresh = false
        } else if woke {
            baseline = self.generationFrames ?? self.realFrames ?? 0
            fresh = false
        }
        self.generation = generation
        self.generationFrames = generationFrames
        reportedStalled = captureState == "capture_stalled"
        self.ageMilliseconds = ageMilliseconds
        self.realFrames = realFrames
        self.displayState = displayState
        if screenIsOff {
            fresh = false
            return
        }
        if let count = generationFrames ?? realFrames, count > baseline,
            rendererEpoch == 0 || ageMilliseconds == nil || (ageMilliseconds! >= 0 && ageMilliseconds! <= 3_000)
        {
            fresh = true
        }
    }
    public mutating func connected(at now: TimeInterval) {
        if nextCheck == nil { nextCheck = now + 3 }
    }
    public mutating func retry(at now: TimeInterval) {
        rendererEpoch &+= 1
        baseline = generationFrames ?? realFrames ?? 0
        fresh = false
        attempts = 0
        reportedStalled = false
        nextCheck = now + 3
    }
    public mutating func poll(at now: TimeInterval) -> Action {
        if screenIsOff {
            nextCheck = now + 3
            return .screenOff
        }
        if fresh { return .ready }
        if reportedStalled { return .stalled }
        guard realFrames != nil, displayState == "on", let nextCheck, now >= nextCheck else { return .waiting }
        if attempts >= 2 { return .stalled }
        attempts += 1
        self.nextCheck = now + 3
        return .refresh
    }
}
