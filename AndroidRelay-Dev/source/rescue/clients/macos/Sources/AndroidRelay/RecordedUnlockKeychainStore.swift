import AndroidRelayCore
import Foundation
import Security

final class MirrorLabUnlockMacroKeychainStore: MirrorLabUnlockMacroStore {
    struct Operations {
        var ownsProcess: () -> Bool = { Bundle.main.bundleIdentifier == RelayIdentity.current.bundleIdentifier }
        var login: () throws -> Any = { try loginKeychain() }
        var copy: ([String: Any]) -> (OSStatus, Data?) = { query in
            var result: CFTypeRef?
            let status = withoutUI {
                let (status, found) = SystemKeychain.copyMatching(query)
                result = found
                return status
            }
            return (status, result as? Data)
        }
        var update: ([String: Any], [String: Any]) -> OSStatus = { query, values in
            withoutUI { SystemKeychain.update(query, values) }
        }
        var add: ([String: Any]) -> OSStatus = { query in withoutUI { SystemKeychain.add(query) } }
        var delete: ([String: Any]) -> OSStatus = { query in withoutUI { SystemKeychain.delete(query) } }
    }
    private let operations: Operations
    private let identity: RelayIdentity
    private let legacy: MirrorLabUnlockLegacySource?
    public convenience init() { self.init(operations: Operations(), legacy: .live) }
    init(operations: Operations, identity: RelayIdentity = .current, legacy: MirrorLabUnlockLegacySource? = nil) {
        self.operations = operations
        self.identity = identity
        self.legacy = identity.isClone ? nil : legacy
    }
    static func withoutUI(_ work: () -> OSStatus) -> OSStatus { SystemKeychain.withoutUI(work) }
    private static func loginKeychain() throws -> Any {
        switch SystemKeychain.loginKeychain() {
        case .unlocked(let keychain): return keychain
        case .locked: throw MirrorLabUnlockMacroError.loginLocked
        case .unavailable: throw MirrorLabUnlockMacroError.storage
        }
    }
    private func query(_ deviceID: String) throws -> [String: Any] {
        guard operations.ownsProcess() else { throw MirrorLabUnlockMacroError.mainAppRequired }
        guard !deviceID.isEmpty else { throw MirrorLabUnlockMacroError.noDevice }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: identity.unlockRecordingKeychainService(deviceID: deviceID),
            kSecAttrAccount as String: "recording-v1", kSecAttrSynchronizable as String: false,
            kSecMatchSearchList as String: [try operations.login()],
        ]
    }
    public func load(deviceID: String) throws -> Data? {
        var query = try query(deviceID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = operations.copy(query)
        if status == errSecSuccess, let data { return data.isEmpty ? nil : data }
        guard status == errSecItemNotFound else { throw MirrorLabUnlockMacroError.storage }
        if let service = identity.previousUnlockRecordingKeychainService(deviceID: deviceID) {
            var previous = query
            previous[kSecAttrService as String] = service
            let (oldStatus, oldData) = operations.copy(previous)
            if oldStatus == errSecItemNotFound { return nil }
            guard oldStatus == errSecSuccess, let oldData else { throw MirrorLabUnlockMacroError.storage }
            if !oldData.isEmpty {
                let archive = try MirrorLabUnlockPreferences.decode(oldData)
                archive.clear()
            }
            var destination = try self.query(deviceID)
            let login = (destination.removeValue(forKey: kSecMatchSearchList as String) as? [Any])?.first
            destination[kSecUseKeychain as String] = login
            destination[kSecValueData as String] = oldData
            let added = operations.add(destination)
            guard added == errSecSuccess || added == errSecDuplicateItem else {
                throw MirrorLabUnlockMacroError.storage
            }
            let (verified, bytes) = operations.copy(query)
            guard verified == errSecSuccess, bytes == oldData else { throw MirrorLabUnlockMacroError.storage }
            return oldData.isEmpty ? nil : oldData
        }
        guard let legacy else { return nil }
        var old: Data?
        let archive: MirrorLabUnlockMacroArchive
        do {
            old = try legacy.read(deviceID)
            archive = try old.map { try MirrorLabUnlockPreferences.decode($0) } ?? .init()
        } catch {
            archive = .init()
            archive.migrationNotice = MirrorLabUnlockMacroError.migrationUnavailable.rawValue
        }
        defer {
            let count = old?.count ?? 0
            old?.resetBytes(in: 0..<count)
            archive.clear()
        }
        var bytes = try JSONEncoder().encode(archive)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        try save(bytes, deviceID: deviceID)
        if old != nil, archive.migrationNotice == nil {
            do { try legacy.delete(deviceID) } catch {
                archive.migrationNotice = MirrorLabUnlockMacroError.migrationDeleteFailed.rawValue
                bytes.resetBytes(in: 0..<bytes.count)
                bytes = try JSONEncoder().encode(archive)
                try save(bytes, deviceID: deviceID)
            }
        }
        return bytes
    }
    public func save(_ data: Data, deviceID: String) throws {
        var query = try query(deviceID)
        let values: [String: Any] = [kSecValueData as String: data, kSecAttrSynchronizable as String: false]
        let updated = operations.update(query, values)
        if updated == errSecItemNotFound {
            let login = (query.removeValue(forKey: kSecMatchSearchList as String) as? [Any])?.first
            query[kSecUseKeychain as String] = login
            let added = operations.add(query.merging(values) { _, new in new })
            guard added == errSecSuccess else { throw MirrorLabUnlockMacroError.storage }
        } else if updated != errSecSuccess {
            throw MirrorLabUnlockMacroError.storage
        }
    }
    public func delete(deviceID: String) throws {
        if identity.isClone {
            try save(Data(), deviceID: deviceID)
            return
        }
        let status = operations.delete(try query(deviceID))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MirrorLabUnlockMacroError.storage }
    }
}
