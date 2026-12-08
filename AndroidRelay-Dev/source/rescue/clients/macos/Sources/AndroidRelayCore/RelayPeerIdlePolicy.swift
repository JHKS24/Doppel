import Foundation

public struct RelayPeerIdlePolicy: Sendable {
    private var idleSince: TimeInterval?
    public init() {}
    public mutating func shouldRelease(now: TimeInterval, allocated: Bool,
                                      reducedActivity: Bool, userWorkActive: Bool,
                                      requestsPending: Bool) -> Bool {
        guard allocated, reducedActivity, !userWorkActive else {
            idleSince = nil
            return false
        }
        if idleSince == nil { idleSince = now }
        guard !requestsPending, now - (idleSince ?? now) >= 120 else { return false }
        idleSince = nil
        return true
    }
}
