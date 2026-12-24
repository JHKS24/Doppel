import AndroidRelayCore
import Foundation

struct SnapshotFreshness: Sendable {
    let decision: V2ObservationDecision
    let observation: V2Observation?
    let receivedAt: TimeInterval

    init(
        decision: V2ObservationDecision = .applyFresh, observation: V2Observation? = nil,
        receivedAt: TimeInterval = V2MonotonicClock.now()
    ) {
        self.decision = decision
        self.observation = observation
        self.receivedAt = receivedAt
    }
    static var stale: Self { Self(decision: .applyStale) }
    init(evidence: ProductReadEvidence?, legacy: Bool = false) {
        if let evidence {
            self.init(
                decision: evidence.decision ?? .applyStale, observation: evidence.observation,
                receivedAt: evidence.receivedAt)
        } else {
            self.init(decision: legacy ? .applyFresh : .applyStale)
        }
    }
    func isInventoryCurrent(at now: TimeInterval = V2MonotonicClock.now()) -> Bool {
        guard decision == .applyFresh || decision == .applyStale else { return false }
        guard let observation else { return decision == .applyFresh }
        let age = Double(observation.ageAtSendMs) + max(0, now - receivedAt) * 1_000
        return observation.delivery == .live && age.isFinite && age <= 120_000
    }
    func isFresh(at now: TimeInterval = V2MonotonicClock.now()) -> Bool {
        guard decision == .applyFresh else { return false }
        guard let observation else { return true }
        let queued = max(0, now - receivedAt) * 1_000
        return observation.delivery == .live && queued.isFinite && Double(observation.ageAtSendMs) + queued <= 5_000
    }
}
