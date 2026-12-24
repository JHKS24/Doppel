import AndroidRelayCore
import Foundation

enum MacNotificationViewing { static let offered = false }

actor MacNotificationController {
    private nonisolated let consentAccess = MacNotificationConsentAccess()
    private let grants: MacNotificationGrantStore
    private let source: any MacNotificationSourceReading
    private let unlocked: @Sendable () -> Bool
    private var revisions = MacNotificationRevisionStore()
    private var busy = false
    private var lastLease: MacNotificationGrantStore.Lease?
    init(
        grants: MacNotificationGrantStore, source: any MacNotificationSourceReading,
        unlocked: @escaping @Sendable () -> Bool
    ) {
        self.grants = grants
        self.source = source
        self.unlocked = unlocked
    }
    @discardableResult
    nonisolated func allow(_ principal: String, preview: Bool) -> Result<Void, any Error> {
        Result { try writeGrant(principal, preview: preview, scope: .connection) }
    }
    func setGrant(_ principal: String, preview: Bool = false, scope: MacNotificationGrantStore.Scope = .connection)
        throws
    {
        if let ticket = consentAccess.revocationTicket { try revokeAll(ticket: ticket) }
        try writeGrant(principal, preview: preview, scope: scope)
    }
    private nonisolated func writeGrant(_ principal: String, preview: Bool, scope: MacNotificationGrantStore.Scope)
        throws
    {
        let ticket = consentAccess.generation
        guard consentAccess.permits(ticket) else { throw MacNotificationConsentAccess.Failure.pending }
        do {
            try grants.setGrant(principal, preview: preview, scope: scope)
            consentAccess.store(.success(try grants.consent(for: principal)), for: principal, ticket: ticket)
        } catch {
            consentAccess.store(.failure(error), for: principal, ticket: ticket)
            throw error
        }
    }
    func consent(for principal: String) async throws -> MacNotificationGrantStore.Consent? {
        let ticket = consentAccess.generation
        guard consentAccess.permits(ticket) else { throw MacNotificationConsentAccess.Failure.pending }
        let result = Result { try grants.consent(for: principal) }
        guard consentAccess.permits(ticket) else { throw MacNotificationConsentAccess.Failure.pending }
        consentAccess.store(result, for: principal, ticket: ticket)
        return try result.get()
    }
    nonisolated func consent(for principal: String) throws -> MacNotificationGrantStore.Consent? {
        let (result, refresh) = consentAccess.snapshot(principal)
        if refresh { Task { _ = try? await self.consent(for: principal) } }
        return try result.get()
    }
    func revoke(pairingID: String) throws {
        defer { clearRevoked() }
        let ticket = consentAccess.generation
        do {
            try grants.revoke(pairingID: pairingID)
            consentAccess.store(.success(nil), for: pairingID, ticket: ticket)
        } catch {
            consentAccess.store(.failure(error), for: pairingID, ticket: ticket)
            throw error
        }
    }
    nonisolated static func isPending(_ error: any Error) -> Bool { error is MacNotificationConsentAccess.Failure }
    func revokeConsent() async throws {
        try revokeAll(ticket: consentAccess.beginRevocation())
    }
    nonisolated func revoke() {
        let ticket = consentAccess.beginRevocation()
        Task { try? await self.revokeAll(ticket: ticket) }
    }
    private func revokeAll(ticket: UUID) throws {
        guard consentAccess.revocationTicket == ticket else { return }
        defer { clearRevoked() }
        let result = Result { try grants.revoke() }
        consentAccess.finishRevocation(result, ticket: ticket)
        try result.get()
    }
    private func clearRevoked() {
        if let lastLease, !grants.current(lastLease) {
            revisions.clear()
            self.lastLease = nil
        }
    }
    func execute(_ input: MacNotificationInput, owner: MacNotificationOwner, authorized: @escaping @Sendable () -> Bool)
        async throws -> MacNotificationSnapshot
    {
        try input.validate()
        let generation = consentAccess.generation
        guard authorized() else { throw MacControlErrorCode.stale }
        guard consentAccess.permits(generation) else { throw MacControlErrorCode.permissionDenied }
        guard !busy else { throw MacControlErrorCode.leaseBusy }
        let lease = try grants.acquire(owner)
        busy = true
        defer { busy = false }
        let current: @Sendable () -> Bool = {
            authorized() && self.consentAccess.permits(generation) && self.grants.current(lease)
        }
        var dismissed: String?
        if input.operation == .dismiss {
            guard unlocked() else { throw MacControlErrorCode.locked }
            let expected = try revisions.resolve(input, lease: lease)
            try await source.dismiss(expected, authorized: { current() && self.unlocked() })
            dismissed = expected.id
        }
        let values = try await source.read()
        guard current() else {
            revisions.clear()
            throw MacControlErrorCode.stale
        }
        let value = revisions.snapshot(values, lease: lease, locked: !unlocked(), dismissedID: dismissed)
        lastLease = lease
        try value.validate()
        return value
    }
    func release(route: String) {
        if let principal = grants.release(route: route) { consentAccess.invalidate(principal) }
        clearRevoked()
    }
}

private final class MacNotificationConsentAccess: @unchecked Sendable {
    enum Failure: Error { case pending }
    typealias Snapshot = Result<MacNotificationGrantStore.Consent?, any Error>
    private let lock = NSLock()
    private var epoch = UUID()
    private var pendingRevocation = false
    private var values: [String: Snapshot] = [:]
    private var refreshing: Set<String> = []
    var generation: UUID { lock.withLock { epoch } }
    var revocationTicket: UUID? { lock.withLock { pendingRevocation ? epoch : nil } }
    func permits(_ ticket: UUID) -> Bool { lock.withLock { epoch == ticket && !pendingRevocation } }
    func snapshot(_ principal: String) -> (Snapshot, Bool) {
        lock.withLock {
            if pendingRevocation { return (.failure(Failure.pending), false) }
            let refresh = refreshing.insert(principal).inserted
            return (values[principal] ?? .failure(Failure.pending), refresh)
        }
    }
    func store(_ value: Snapshot, for principal: String, ticket: UUID) {
        lock.withLock {
            guard ticket == epoch, !pendingRevocation else { return }
            values[principal] = value
            refreshing.remove(principal)
        }
    }
    func invalidate(_ principal: String) {
        lock.withLock {
            values.removeValue(forKey: principal)
            refreshing.remove(principal)
        }
    }
    func beginRevocation() -> UUID {
        lock.withLock {
            epoch = UUID()
            pendingRevocation = true
            refreshing.removeAll()
            values = values.mapValues { _ in .failure(Failure.pending) }
            return epoch
        }
    }
    func finishRevocation(_ result: Result<Void, any Error>, ticket: UUID) {
        lock.withLock {
            guard ticket == epoch else { return }
            pendingRevocation = false
            values = values.mapValues { _ in result.map { nil } }
        }
    }
}
