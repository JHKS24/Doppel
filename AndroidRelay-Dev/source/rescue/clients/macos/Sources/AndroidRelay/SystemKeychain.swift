import AndroidRelayCore
import Foundation
import Security

enum SystemKeychain {
    static let usesUserKeychain = isDoppelBundle(Bundle.main)

    static func isDoppelBundle(_ bundle: Bundle) -> Bool {
        guard bundle.bundleURL.pathExtension == "app", let identifier = bundle.bundleIdentifier else { return false }
        return identifier.hasPrefix("local.androidrelay.")
    }

    static let memory = MemoryKeychain()

    static func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        guard usesUserKeychain else { return memory.copy(query) }
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        return (status, value)
    }

    static func add(_ item: [String: Any]) -> OSStatus {
        usesUserKeychain ? SecItemAdd(item as CFDictionary, nil) : memory.add(item)
    }

    static func update(_ query: [String: Any], _ values: [String: Any]) -> OSStatus {
        usesUserKeychain ? SecItemUpdate(query as CFDictionary, values as CFDictionary) : memory.update(query, values)
    }

    static func delete(_ query: [String: Any]) -> OSStatus {
        usesUserKeychain ? SecItemDelete(query as CFDictionary) : memory.delete(query)
    }

    static func setUserInteractionAllowed(_ allowed: Bool) -> OSStatus {
        usesUserKeychain ? SecKeychainSetUserInteractionAllowed(allowed) : errSecSuccess
    }

    static func withoutUI(_ work: () -> OSStatus) -> OSStatus {
        guard usesUserKeychain else { return work() }
        var allowed: DarwinBoolean = false
        let read = SecKeychainGetUserInteractionAllowed(&allowed)
        guard read == errSecSuccess else { return read }
        let disabled = SecKeychainSetUserInteractionAllowed(false)
        guard disabled == errSecSuccess else { return disabled }
        defer { _ = SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        return work()
    }

    enum LoginKeychain { case unlocked(Any), locked, unavailable }

    static func loginKeychain() -> LoginKeychain {
        guard usesUserKeychain else { return .unlocked(MemoryKeychain.searchList) }
        var keychain: SecKeychain?
        var state: SecKeychainStatus = 0
        let path = FileManager.default.homeDirectoryForCurrentUser.appending(
            path: "Library/Keychains/login.keychain-db"
        ).path
        let status = withoutUI {
            let opened = SecKeychainOpen(path, &keychain)
            guard opened == errSecSuccess, let keychain else { return opened }
            return SecKeychainGetStatus(keychain, &state)
        }
        guard status == errSecSuccess, let keychain else { return .unavailable }
        return state & UInt32(kSecUnlockStateStatus) != 0 ? .unlocked(keychain) : .locked
    }
}

extension RelayIdentity {
    public func prepareDoppelProcess() throws {
        try prepareProcess(setKeychainInteractionAllowed: SystemKeychain.setUserInteractionAllowed)
    }
}

final class MemoryKeychain: @unchecked Sendable {
    static let searchList = "memory-keychain"
    private struct Key: Hashable {
        var itemClass: String
        var service: String
        var account: String
        var group: String
        var dataProtection: Bool
    }
    private let lock = NSLock()
    private var items: [Key: Data] = [:]

    private static func itemClass(_ query: [String: Any]) -> String {
        (query[kSecClass as String] as? String) ?? (kSecClassGenericPassword as String)
    }
    private static func dataProtection(_ query: [String: Any]) -> Bool {
        (query[kSecUseDataProtectionKeychain as String] as? Bool) ?? false
    }
    private static func key(_ item: [String: Any]) -> Key {
        Key(
            itemClass: itemClass(item), service: (item[kSecAttrService as String] as? String) ?? "",
            account: (item[kSecAttrAccount as String] as? String) ?? "",
            group: (item[kSecAttrAccessGroup as String] as? String) ?? "", dataProtection: dataProtection(item))
    }
    private func matches(_ key: Key, _ query: [String: Any]) -> Bool {
        guard key.itemClass == Self.itemClass(query), key.dataProtection == Self.dataProtection(query) else {
            return false
        }
        if let service = query[kSecAttrService as String] as? String, service != key.service { return false }
        if let account = query[kSecAttrAccount as String] as? String, account != key.account { return false }
        if let group = query[kSecAttrAccessGroup as String] as? String, group != key.group { return false }
        return true
    }
    private func found(_ query: [String: Any]) -> [Key] {
        items.keys.filter { matches($0, query) }.sorted {
            ($0.service, $0.account, $0.group) < ($1.service, $1.account, $1.group)
        }
    }

    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        lock.withLock {
            guard let key = found(query).first, let data = items[key] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, (query[kSecReturnData as String] as? Bool) == true ? data as CFData : nil)
        }
    }

    func add(_ item: [String: Any]) -> OSStatus {
        let key = Self.key(item)
        return lock.withLock {
            guard items[key] == nil else { return errSecDuplicateItem }
            items[key] = (item[kSecValueData as String] as? Data) ?? Data()
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ values: [String: Any]) -> OSStatus {
        lock.withLock {
            let keys = found(query)
            guard !keys.isEmpty else { return errSecItemNotFound }
            for old in keys {
                guard let data = items[old] else { continue }
                var new = old
                if let service = values[kSecAttrService as String] as? String { new.service = service }
                if let account = values[kSecAttrAccount as String] as? String { new.account = account }
                if new != old, items[new] != nil { return errSecDuplicateItem }
                items[old] = nil
                items[new] = (values[kSecValueData as String] as? Data) ?? data
            }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            let keys = found(query)
            guard !keys.isEmpty else { return errSecItemNotFound }
            for key in keys { items[key] = nil }
            return errSecSuccess
        }
    }
}
