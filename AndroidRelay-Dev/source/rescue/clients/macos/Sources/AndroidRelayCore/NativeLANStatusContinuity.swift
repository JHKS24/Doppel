import Foundation

public enum NativeLANStatusContinuity {
    public static let maximumSilence: TimeInterval = 15
    public static func retainScreen(permitted: Bool, peerRevoked: Bool,
                                    samePairedIntent: Bool, ownsLiveResource: Bool) -> Bool {
        permitted && !peerRevoked && samePairedIntent && ownsLiveResource
    }
    public static func retain(transientFailure: Bool, authorized: Bool,
                              lastAuthenticatedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard transientFailure, authorized, now.isFinite, let lastAuthenticatedAt,
              lastAuthenticatedAt.isFinite else { return false }
        let age = now - lastAuthenticatedAt
        return age >= 0 && age < maximumSilence
    }
}
