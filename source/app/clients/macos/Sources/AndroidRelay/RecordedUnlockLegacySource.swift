import Foundation
import Security

struct MirrorLabUnlockLegacySource {
    var read: (String) throws -> Data?
    var delete: (String) throws -> Void
    static var live: Self {
        func query(_ device: String) throws -> [String: Any]? {
            var dynamic: SecCode?
            var code: SecStaticCode?
            var info: CFDictionary?
            guard SecCodeCopySelf([], &dynamic) == errSecSuccess, let dynamic,
                SecCodeCopyStaticCode(dynamic, [], &code) == errSecSuccess, let code,
                SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                    == errSecSuccess
            else {
                throw MirrorLabUnlockMacroError.migrationUnavailable
            }
            guard let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty
            else { return nil }
            return [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "local.androidrelay.app.unlockMacro."
                    + Data(device.utf8).base64EncodedString(),
                kSecAttrAccount as String: "recording-v1",
                kSecAttrAccessGroup as String: team + ".local.androidrelay.mirrorlab.lan",
                kSecUseDataProtectionKeychain as String: true, kSecAttrSynchronizable as String: false,
                kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
            ]
        }
        return Self(
            read: { device in
                guard var query = try query(device) else { return nil }
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var result: CFTypeRef?
                let status = MirrorLabUnlockMacroKeychainStore.withoutUI {
                    let (status, found) = SystemKeychain.copyMatching(query)
                    result = found
                    return status
                }
                if status == errSecItemNotFound { return nil }
                guard status == errSecSuccess, let data = result as? Data else {
                    throw MirrorLabUnlockMacroError.migrationUnavailable
                }
                return data
            },
            delete: { device in
                guard let query = try query(device) else { return }
                let status = MirrorLabUnlockMacroKeychainStore.withoutUI { SystemKeychain.delete(query) }
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw MirrorLabUnlockMacroError.migrationDeleteFailed
                }
            })
    }
}
