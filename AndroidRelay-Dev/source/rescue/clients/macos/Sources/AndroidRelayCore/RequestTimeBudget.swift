import Foundation

public struct RequestTimeBudget: Sendable {
    public let startedAt: TimeInterval
    public let deadline: TimeInterval
    public init?(timeout: TimeInterval, now: TimeInterval) {
        guard timeout.isFinite, timeout > 0, now.isFinite,
            (now + timeout).isFinite
        else { return nil }
        startedAt = now
        deadline = now + timeout
    }
    public func remaining(at now: TimeInterval) -> TimeInterval {
        guard now.isFinite, now >= startedAt else { return 0 }
        return max(0, deadline - now)
    }
}
