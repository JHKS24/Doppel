import AndroidRelayCore
import Foundation

final class MacNotificationGrantStore: @unchecked Sendable {
    enum Scope: Sendable { case connection, pairing }
    struct Consent: Equatable, Sendable {
        let scope: Scope
        let preview: Bool
    }
    struct Lease: Sendable {
        let id: UUID
        let owner: MacNotificationOwner
        let preview: Bool
        fileprivate let consent: MacApplicationConsent?
    }
    private let lock = NSLock()
    private let persistence: MacApplicationConsentStore
    private let currentConnection: @Sendable (String) -> String?
    private var epoch = UUID(), principal: String?, owner: MacNotificationOwner?
    private var connectionRoute: String?
    private var preview = false
    private var persistenceError: (any Error)?
    init(
        consentStore: MacApplicationConsentStore = .init(),
        currentConnection: @escaping @Sendable (String) -> String? = { _ in nil }
    ) {
        persistence = consentStore
        self.currentConnection = currentConnection
    }

    func setGrant(_ principal: String, preview: Bool = false, scope: Scope = .connection) throws {
        try lock.withLock {
            clearRuntime()
            let route = scope == .connection ? currentConnection(principal) : nil
            if scope == .connection, route == nil { throw MacControlErrorCode.permissionDenied }
            do {
                if scope == .pairing {
                    try persistence.approve(
                        pairingID: principal,
                        scope: .init(
                            capability: .notifications,
                            resource: "mac-notifications", access: preview ? "preview" : "metadata"))
                } else {
                    if try persistenceError != nil || saved(principal) != nil {
                        try persistence.revoke(pairingID: principal, capability: .notifications)
                    }
                    self.principal = principal
                    self.preview = preview
                    connectionRoute = route
                }
                persistenceError = nil
            } catch {
                persistenceError = error
                throw error
            }
        }
    }
    @discardableResult
    func allow(_ principal: String, preview: Bool = false) -> Result<Void, any Error> {
        Result { try setGrant(principal, preview: preview) }
    }
    func consent(for principal: String) throws -> Consent? {
        try lock.withLock {
            invalidateEndedConnection()
            if let persistenceError { throw persistenceError }
            if self.principal == principal { return Consent(scope: .connection, preview: preview) }
            return try saved(principal).map { Consent(scope: .pairing, preview: $0.scope.access == "preview") }
        }
    }
    func revoke(pairingID: String? = nil) throws {
        try lock.withLock {
            if pairingID == nil || principal == pairingID || owner?.principal == pairingID { clearRuntime() }
            do {
                try persistence.revoke(pairingID: pairingID, capability: .notifications)
                persistenceError = nil
            } catch {
                persistenceError = error
                throw error
            }
        }
    }
    private func clearRuntime() {
        epoch = UUID()
        principal = nil
        owner = nil
        connectionRoute = nil
        preview = false
    }
    @discardableResult
    private func invalidateEndedConnection() -> String? {
        guard let principal, let connectionRoute, currentConnection(principal) != connectionRoute else { return nil }
        clearRuntime()
        return principal
    }
    private func saved(_ principal: String) throws -> MacApplicationConsent? {
        let records = try persistence.records(pairingID: principal, capability: .notifications)
        guard records.count <= 1 else { throw MacApplicationConsentStore.Failure.invalidScope }
        return records.first
    }
    func acquire(_ value: MacNotificationOwner) throws -> Lease {
        try lock.withLock {
            invalidateEndedConnection()
            if let persistenceError { throw persistenceError }
            guard owner == nil || (owner?.principal == value.principal && owner?.session == value.session) else {
                throw MacControlErrorCode.permissionDenied
            }
            let consent = try saved(value.principal)
            guard (principal == value.principal && connectionRoute != nil) || consent != nil else {
                throw MacControlErrorCode.permissionDenied
            }
            owner = value
            return .init(
                id: epoch, owner: value, preview: consent.map { $0.scope.access == "preview" } ?? preview,
                consent: consent)
        }
    }
    func current(_ lease: Lease) -> Bool {
        lock.withLock {
            invalidateEndedConnection()
            guard persistenceError == nil, epoch == lease.id,
                owner?.principal == lease.owner.principal, owner?.session == lease.owner.session
            else { return false }
            if let consent = lease.consent { return (try? persistence.contains(consent)) == true }
            return principal == lease.owner.principal
        }
    }
    @discardableResult
    func release(route: String) -> String? {
        lock.withLock {
            if let released = invalidateEndedConnection() { return released }
            if connectionRoute == route {
                let released = principal
                clearRuntime()
                return released
            }
            guard owner?.route == route else { return nil }
            epoch = UUID()
            owner = nil
            return nil
        }
    }
}
