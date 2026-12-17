import AndroidRelayCore
import Foundation
import Security

actor HelperMacKeyStore: HelperKeyDetailsProviding {
    struct Operations: @unchecked Sendable {
        var ownsProcess: () -> Bool = { Bundle.main.bundleIdentifier == RelayIdentity.current.bundleIdentifier }
        var login: () throws -> Any = {
            guard case .unlocked(let chain) = SystemKeychain.loginKeychain() else { throw HelperError.keyUnavailable }
            return chain
        }
        var copy: ([String: Any]) -> (OSStatus, Data?) = { query in
            var value: CFTypeRef?
            let status = MirrorLabUnlockMacroKeychainStore.withoutUI {
                let (status, found) = SystemKeychain.copyMatching(query)
                value = found
                return status
            }
            return (status, value as? Data)
        }
        var update: ([String: Any], [String: Any]) -> OSStatus = { query, values in
            MirrorLabUnlockMacroKeychainStore.withoutUI { SystemKeychain.update(query, values) }
        }
        var add: ([String: Any]) -> OSStatus = { query in
            MirrorLabUnlockMacroKeychainStore.withoutUI { SystemKeychain.add(query) }
        }
        var delete: ([String: Any]) -> OSStatus = { query in
            MirrorLabUnlockMacroKeychainStore.withoutUI { SystemKeychain.delete(query) }
        }
    }
    private let operations: Operations, files: any HelperFileIO
    private let service: String
    private let metaName: String
    private let fixedAccount: String
    init(
        files: any HelperFileIO, operations: Operations = .init(), identity: RelayIdentity = .current,
        serviceSuffix: String = "local.androidrelay.helper.openai", metaName: String = "openai-key-meta.json",
        fixedAccount: String = "helper-openai-v1"
    ) {
        self.files = files
        self.operations = operations
        self.service = identity.scoped(serviceSuffix)
        self.metaName = metaName
        self.fixedAccount = fixedAccount
    }
    private func metadata() -> [String: Any] {
        guard let bytes = try? files.read(metaName),
            let value = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
        else { return [:] }
        return value
    }
    private func writeMetadata(_ value: [String: Any]) throws {
        try files.replace(JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), at: metaName)
    }
    private func account() -> String { metadata()["account"] as? String ?? fixedAccount }
    private func query(_ account: String) throws -> [String: Any] {
        guard operations.ownsProcess() else { throw HelperError.keyUnavailable }
        return [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
            kSecMatchSearchList as String: [try operations.login()],
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
        ]
    }
    private func read(_ account: String) throws -> String? {
        var q = try query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = operations.copy(q)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw HelperError.keyUnavailable
        }
        return value
    }
    func status() async -> HelperKeyState { await details().state }
    func details() async -> HelperKeyDetails {
        do {
            guard let key = try read(account()) else {
                return HelperKeyDetails(
                    state: .missing, validationRejected: metadata()["validationRejected"] as? Bool ?? false)
            }
            let meta = metadata()
            return HelperKeyDetails(
                state: .available, suffix: String(key.suffix(4)), checkedAtUtcMs: meta["checkedAtUtcMs"] as? String,
                modelCount: meta["modelCount"] as? Int, validationRejected: meta["validationRejected"] as? Bool ?? false
            )
        } catch { return HelperKeyDetails(state: .unreadable) }
    }
    func authorizationHeader() async throws -> String {
        guard let key = try read(account()) else { throw HelperError.noKey }
        return "Bearer " + key
    }
    func save(_ key: String, checkedAtUtcMs: String?, modelCount: Int?, work: HelperInferenceWorkers.Work? = nil) throws
    {
        try work?.check()
        guard !key.isEmpty else { throw HelperError.invalid }
        let current = account()
        let value = Data(key.utf8)
        let changes: [String: Any] = [kSecValueData as String: value, kSecAttrSynchronizable as String: false]
        var q = try query(current)
        let updated = operations.update(q, changes)
        var active = current
        if updated != errSecSuccess {
            if updated == errSecItemNotFound {
                let login = (q.removeValue(forKey: kSecMatchSearchList as String) as? [Any])?.first
                q[kSecUseKeychain as String] = login
                if operations.add(q.merging(changes) { _, new in new }) != errSecSuccess {
                    active = try saveNewAccount(value)
                }
            } else {
                let removed = operations.delete(q)
                if removed == errSecSuccess || removed == errSecItemNotFound {
                    let login = (q.removeValue(forKey: kSecMatchSearchList as String) as? [Any])?.first
                    q[kSecUseKeychain as String] = login
                    if operations.add(q.merging(changes) { _, new in new }) != errSecSuccess {
                        active = try saveNewAccount(value)
                    }
                } else {
                    active = try saveNewAccount(value)
                }
            }
        }
        var meta: [String: Any] = ["account": active, "validationRejected": false]
        if let checkedAtUtcMs { meta["checkedAtUtcMs"] = checkedAtUtcMs }
        if let modelCount { meta["modelCount"] = modelCount }
        try writeMetadata(meta)
    }
    private func saveNewAccount(_ value: Data) throws -> String {
        let name = fixedAccount + "-" + UUID().uuidString.lowercased()
        var q = try query(name)
        let login = (q.removeValue(forKey: kSecMatchSearchList as String) as? [Any])?.first
        q[kSecUseKeychain as String] = login
        q[kSecValueData as String] = value
        guard operations.add(q) == errSecSuccess else { throw HelperError.storeError }
        return name
    }
    func markRejected(work: HelperInferenceWorkers.Work? = nil) throws {
        try work?.check()
        var meta = metadata()
        meta["validationRejected"] = true
        try writeMetadata(meta)
    }
    func delete() throws {
        let status = operations.delete(try query(account()))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw HelperError.keyUnavailable }
        try files.remove(metaName)
    }
    func offerValue() throws -> String {
        guard let value = try read(account()) else { throw HelperError.noKey }
        return value
    }
    func readValue() throws -> String? { try read(account()) }
}
