import Foundation
import LocalAuthentication
import Security

struct MacApplicationConsentScope: Codable, Hashable, Sendable {
    enum Capability: String, Codable, Sendable { case work, quota, screen, notifications }
    let capability: Capability
    let resource: String
    var threadID: String? = nil
    var cwd: String? = nil
    var access: String? = nil
    var inputAllowed: Bool? = nil
}

struct MacApplicationConsent: Codable, Equatable, Sendable {
    let id: UUID
    let pairingID: String
    let scope: MacApplicationConsentScope
}

protocol MacApplicationConsentPersistence: Sendable {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

final class MemoryMacApplicationConsentPersistence: MacApplicationConsentPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() throws -> Data? { lock.withLock { data } }
    func write(_ data: Data) throws { lock.withLock { self.data = data } }
}

struct KeychainMacApplicationConsentPersistence: MacApplicationConsentPersistence {
    let keychain: RelayConfigurationKeychain
    init(keychain: RelayConfigurationKeychain = .init()) { self.keychain = keychain }

    func query(context: LAContext) -> [String: Any] {
        context.interactionNotAllowed = true
        var query = keychain.query(for: "authenticated-phone-application-consent-v1")
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        query[kSecUseAuthenticationContext as String] = context
        return query
    }

    func read() throws -> Data? {
        try keychain.loadData(account: "authenticated-phone-application-consent-v1", allowAuthenticationUI: false)
    }

    func write(_ data: Data) throws {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query = query(context: context)
        try withExtendedLifetime(context) {
            let status = SystemKeychain.update(query, [kSecValueData as String: data])
            if status == errSecSuccess { return }
            guard status == errSecItemNotFound else { throw RelayKeychainError.operationFailed(status) }
            var item = query
            item[kSecValueData as String] = data
            if case .dataProtection = keychain.backend {
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            let added = SystemKeychain.add(item)
            guard added == errSecSuccess else { throw RelayKeychainError.operationFailed(added) }
        }
    }
}

final class MacApplicationConsentStore: @unchecked Sendable {
    enum Failure: Error { case invalidScope, fenced }
    private struct Document: Codable {
        var version = 1
        var records: [MacApplicationConsent] = []
    }
    private let persistence: any MacApplicationConsentPersistence
    private let lock = NSLock()
    private var cachedDocument: Document?
    private struct Revocation {
        let pairingID: String?
        let capability: MacApplicationConsentScope.Capability?
        let id: UUID?
        func matches(_ record: MacApplicationConsent) -> Bool {
            (pairingID == nil || record.pairingID == pairingID)
                && (capability == nil || record.scope.capability == capability) && (id == nil || record.id == id)
        }
    }
    private var pendingRevocations: [Revocation] = []
    init(persistence: any MacApplicationConsentPersistence = MemoryMacApplicationConsentPersistence()) {
        self.persistence = persistence
    }

    func reloadAfterExplicitRecovery() throws {
        try lock.withLock {
            cachedDocument = nil
            guard pendingRevocations.isEmpty else { throw Failure.fenced }
            _ = try load()
        }
    }

    private func load() throws -> Document {
        if let cachedDocument { return cachedDocument }
        let document = try readDocument()
        cachedDocument = document
        return document
    }
    private func readDocument() throws -> Document {
        guard let data = try persistence.read() else { return Document() }
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version == 1,
            Set(document.records.map(\.id)).count == document.records.count
        else { throw Failure.invalidScope }
        for record in document.records { try validate(pairingID: record.pairingID, scope: record.scope) }
        return document
    }

    private func validate(pairingID: String, scope: MacApplicationConsentScope) throws {
        guard UUID(uuidString: pairingID) != nil, !scope.resource.isEmpty else { throw Failure.invalidScope }
        switch scope.capability {
        case .work, .quota: break
        case .screen:
            guard UUID(uuidString: scope.resource) != nil, scope.inputAllowed != nil,
                scope.threadID == nil, scope.cwd == nil, scope.access == nil
            else { throw Failure.invalidScope }
        case .notifications:
            guard scope.resource == "mac-notifications", ["metadata", "preview"].contains(scope.access),
                scope.threadID == nil, scope.cwd == nil, scope.inputAllowed == nil
            else { throw Failure.invalidScope }
        }
    }

    func records(pairingID: String, capability: MacApplicationConsentScope.Capability) throws -> [MacApplicationConsent]
    {
        try lock.withLock {
            try checkFence(pairingID: pairingID, capability: capability)
            return try load().records.filter { record in
                record.pairingID == pairingID && record.scope.capability == capability
                    && !pendingRevocations.contains { $0.matches(record) }
            }
        }
    }
    private func checkFence(
        pairingID: String, capability: MacApplicationConsentScope.Capability, reapprovingScope: Bool = false
    ) throws {
        if pendingRevocations.contains(where: {
            $0.id == nil && ($0.pairingID == nil || $0.pairingID == pairingID)
                && ($0.capability == nil || $0.capability == capability) && (!reapprovingScope || $0.capability == nil)
        }) {
            throw Failure.fenced
        }
    }
    func contains(_ consent: MacApplicationConsent) throws -> Bool {
        try records(pairingID: consent.pairingID, capability: consent.scope.capability).contains(consent)
    }
    @discardableResult
    func approve(pairingID: String, scope: MacApplicationConsentScope) throws -> MacApplicationConsent {
        try lock.withLock {
            try checkFence(pairingID: pairingID, capability: scope.capability, reapprovingScope: true)
            try validate(pairingID: pairingID, scope: scope)
            cachedDocument = nil
            var document = try load()
            let existing = document.records.first(where: { record in
                record.pairingID == pairingID && record.scope == scope
                    && !pendingRevocations.contains { $0.matches(record) }
            })
            let replacesChoice = scope.capability == .screen || scope.capability == .notifications
            if let existing, !replacesChoice, pendingRevocations.isEmpty { return existing }
            let record = existing ?? MacApplicationConsent(id: UUID(), pairingID: pairingID, scope: scope)
            document.records.removeAll { record in
                pendingRevocations.contains { $0.matches(record) } || record.id == existing?.id
            }
            if replacesChoice {
                document.records.removeAll { $0.pairingID == pairingID && $0.scope.capability == scope.capability }
            }
            document.records.append(record)
            try persistence.write(JSONEncoder().encode(document))
            cachedDocument = document
            pendingRevocations.removeAll()
            return record
        }
    }
    func revoke(pairingID: String? = nil, capability: MacApplicationConsentScope.Capability? = nil, id: UUID? = nil)
        throws
    {
        try lock.withLock {
            pendingRevocations.append(.init(pairingID: pairingID, capability: capability, id: id))
            cachedDocument = nil
            do {
                var document = try load()
                document.records.removeAll { record in pendingRevocations.contains { $0.matches(record) } }
                try persistence.write(JSONEncoder().encode(document))
                cachedDocument = document
                pendingRevocations.removeAll()
            } catch {
                throw error
            }
        }
    }
}
