import AndroidRelayCore
import Foundation

@MainActor final class GatewayGuardLease {
    let connection: GatewayConnection
    private(set) var resourceID: String?
    private var releasedResourceID: String?
    private(set) var releaseReason: String?
    private(set) var releasePowerOutcome: V2GuardPowerOutcome?
    private let clockNow: @MainActor () -> ContinuousClock.Instant
    private let renewalSleep: @MainActor (Duration) async throws -> Void
    private var protectedUntil: ContinuousClock.Instant?
    private var renewalAt: ContinuousClock.Instant
    var remaining: Duration { protectedUntil.map { max(.zero, clockNow().duration(to: $0)) } ?? .zero }
    var sessionIsOpen: Bool { !connection.router.isClosed }
    func canRetryRenewal(after error: Error) -> Bool {
        guard sessionIsOpen, resourceID != nil, remaining > .zero else { return false }
        if let error = error as? GatewayError {
            return error == .timedOut || error == .directUnavailable
        }
        if let error = error as? ProductError, case .notConnected = error { return true }
        return false
    }
    init(
        _ connection: GatewayConnection,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.connection = connection
        clockNow = now
        renewalSleep = sleep
        renewalAt = now() + .seconds(2)
    }
    func waitForRenewal() async throws {
        guard remaining > .zero else { throw GatewayError.timedOut }
        try await renewalSleep(min(remaining, max(.zero, clockNow().duration(to: renewalAt))))
        guard remaining > .zero else { throw GatewayError.timedOut }
    }
    func acquire() async throws -> V2GatewayResult {
        let started = clockNow()
        let result = try await connection.request(
            .guardAcquire, parameters: ["proof": .string("begin")], timeout: .seconds(25))
        guard let id = result.resourceID, result.guardPhase != nil else { throw V2Error.invalid }
        resourceID = id
        if result.guardPhase == .active, started.duration(to: clockNow()) >= .seconds(3) {
            let renewalStarted = clockNow()
            let renewed = try await connection.request(.guardRenew, resourceID: id, timeout: .seconds(3))
            guard renewed.resourceID == id else { throw V2Error.invalid }
            return try accepted(renewed, started: renewalStarted)
        }
        return try accepted(result, started: started)
    }
    func proof(_ value: String) async throws -> V2GatewayResult {
        guard let resourceID else { throw GatewayError.closed }
        let started = clockNow()
        let result = try await connection.request(
            .guardAcquire, resourceID: resourceID, parameters: ["proof": .string(value)])
        guard self.resourceID == resourceID, result.resourceID == resourceID else { throw V2Error.invalid }
        return try accepted(result, started: started)
    }
    func renew() async throws -> V2GatewayResult {
        guard let resourceID else { throw GatewayError.closed }
        guard remaining > .zero else { throw GatewayError.timedOut }
        let started = clockNow()
        let result = try await connection.request(
            .guardRenew, resourceID: resourceID, timeout: min(.seconds(3), remaining))
        guard self.resourceID == resourceID, result.resourceID == resourceID else { throw V2Error.invalid }
        return try accepted(result, started: started)
    }
    func release(_ action: ScreenGuardReleaseBehavior) async throws -> V2GatewayResult {
        guard let resourceID = resourceID ?? releasedResourceID else { throw GatewayError.closed }
        let result = try await connection.request(
            .guardRelease, resourceID: resourceID,
            parameters: ["action": .string(action.rawValue)], timeout: .seconds(5))
        guard self.resourceID == resourceID || releasedResourceID == resourceID,
            result.resourceID == resourceID,
            result.guardPhase == .released
        else { throw V2Error.invalid }
        self.resourceID = nil
        releasedResourceID = nil
        releaseReason = result.guardReason
        releasePowerOutcome = result.guardPowerOutcome
        protectedUntil = nil
        return result
    }
    private func accepted(_ result: V2GatewayResult, started: ContinuousClock.Instant) throws -> V2GatewayResult {
        if result.guardPhase == .active {
            protectedUntil = started + .seconds(6)
            guard remaining > .zero else { throw GatewayError.timedOut }
            renewalAt = clockNow() + min(.seconds(2), remaining / 3)
        } else {
            protectedUntil = nil
            if result.guardPhase == .released {
                releasedResourceID = resourceID
                resourceID = nil
                releaseReason = result.guardReason
            }
        }
        return result
    }
}
