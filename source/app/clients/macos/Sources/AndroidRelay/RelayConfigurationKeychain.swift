import AndroidRelayCore
import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct RelayConfigurationKeychain: Sendable {
    enum Backend: Sendable { case fileBased, dataProtection(accessGroup: String) }
    let backend: Backend
    private let identity: RelayIdentity
    private let forbidInteraction: @Sendable () -> OSStatus
    private let addMigratedItem: @Sendable ([String: Any]) -> OSStatus
    private let readItem: @Sendable ([String: Any]) -> (OSStatus, Data?)
    init(
        backend: Backend = .fileBased, identity: RelayIdentity = .current,
        readItem: @escaping @Sendable ([String: Any]) -> (OSStatus, Data?) = { query in
            let (status, value) = SystemKeychain.copyMatching(query)
            return (status, value as? Data)
        }, addMigratedItem: @escaping @Sendable ([String: Any]) -> OSStatus = { SystemKeychain.add($0) },
        forbidInteraction: @escaping @Sendable () -> OSStatus = { SystemKeychain.setUserInteractionAllowed(false) }
    ) {
        self.backend = backend
        self.identity = identity
        self.readItem = readItem
        self.addMigratedItem = addMigratedItem
        self.forbidInteraction = forbidInteraction
    }
    private var usesDataProtection: Bool {
        if case .dataProtection = backend { return true }
        return false
    }
    private var service: String { identity.pairingKeychainService }
    private let account = "primary-device"

    func historyEncryptionKey() throws -> SymmetricKey {
        let account = "clipboard-history-aes256-v1"
        if let data = try loadData(account: account, allowAuthenticationUI: false) {
            guard data.count == 32 else { throw RelayKeychainError.operationFailed(errSecDecode) }
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        var item = query(for: account)
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        if usesDataProtection { item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
        item[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        let status = addMigratedItem(item)
        if status == errSecDuplicateItem, let data = try loadData(account: account, allowAuthenticationUI: false) {
            guard data.count == 32 else { throw RelayKeychainError.operationFailed(errSecDecode) }
            return SymmetricKey(data: data)
        }
        guard status == errSecSuccess else { throw RelayKeychainError.operationFailed(status) }
        return key
    }

    func load(allowAuthenticationUI: Bool = false) throws -> RelayConnectionConfiguration? {
        guard let data = try loadData(account: account, allowAuthenticationUI: allowAuthenticationUI) else {
            return nil
        }
        return try JSONDecoder().decode(RelayConnectionConfiguration.self, from: data)
    }

    func authorizeExplicitReload() async throws -> Bool {
        guard identity.isClone else { return false }
        try await ClonePairingAuthorizationCommand.authorizeFromUserAction()
        return true
    }

    func loadDevices(allowAuthenticationUI: Bool = false) throws -> PairedDevices? {
        guard let data = try loadData(account: "paired-devices-v1", allowAuthenticationUI: allowAuthenticationUI) else {
            return nil
        }
        return try JSONDecoder().decode(PairedDevices.self, from: data)
    }

    func saveDevices(_ value: PairedDevices) throws {
        try saveData(JSONEncoder().encode(value), account: "paired-devices-v1")
    }

    func migrateAccessFromUserAction(scope: CloneKeychainMigration.Scope) throws {
        guard identity.isClone, !usesDataProtection else { throw RelayKeychainError.operationFailed(errSecParam) }
        try CloneKeychainMigration.migrate(
            scope: scope,
            read: { account, interactive in
                try migrationRead(account: account, interactive: interactive)
            },
            saveExisting: { account, _ in
                var query = query(for: account)
                query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
                let status = SystemKeychain.update(query, [kSecAttrService as String: service])
                guard status == errSecSuccess else { throw RelayKeychainError.operationFailed(status) }
            },
            pairedAccounts: { data in
                try JSONDecoder().decode(PairedDevices.self, from: data).devices.map { floorAccount($0) }
            })
    }

    func verifyMigratedAccess(scope: CloneKeychainMigration.Scope) throws {
        var accounts = scope.accounts
        if scope == .pairings, let data = try migrationRead(account: "paired-devices-v1", interactive: false) {
            accounts += try JSONDecoder().decode(PairedDevices.self, from: data).devices.map { floorAccount($0) }
        }
        for account in accounts { _ = try migrationRead(account: account, interactive: false) }
    }

    private func migrationRead(account: String, interactive: Bool) throws -> Data? {
        SystemKeychain.interaction.lock()
        defer { SystemKeychain.interaction.unlock() }
        guard SystemKeychain.setUserInteractionAllowed(interactive) == errSecSuccess else {
            throw RelayKeychainError.operationFailed(errSecInteractionNotAllowed)
        }
        defer { _ = SystemKeychain.setUserInteractionAllowed(false) }
        return try loadData(account: account, allowAuthenticationUI: interactive)
    }

    private func floorAccount(_ device: PairedDevice) -> String {
        let binding = device.configuration.channelID + ":" + device.configuration.encryptionKey
        return "protocol-floor-v2-" + SHA256.hash(data: Data(binding.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func minimumProtocol(for device: PairedDevice) throws -> Int {
        guard let bytes = try loadData(account: floorAccount(device), allowAuthenticationUI: false) else {
            return device.minimumPeerProtocol ?? 1
        }
        guard bytes == Data([2]) else { throw RelayKeychainError.operationFailed(errSecDecode) }
        return 2
    }

    func persistMinimumProtocol(_ minimum: Int, for device: PairedDevice) throws {
        guard minimum == 2 else { throw RelayKeychainError.operationFailed(errSecParam) }
        var item = query(for: floorAccount(device))
        item[kSecValueData as String] = Data([2])
        item[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        if usesDataProtection { item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
        let status = SystemKeychain.add(item)
        if status == errSecSuccess { return }
        if status == errSecDuplicateItem, try minimumProtocol(for: device) == 2 { return }
        throw RelayKeychainError.operationFailed(status)
    }

    func forgetLegacy(matching configuration: RelayConnectionConfiguration) throws {
        guard try load(allowAuthenticationUI: true) == configuration else { return }
        try saveData(Data(), account: account)
    }

    func loadData(account: String, allowAuthenticationUI: Bool) throws -> Data? {
        var query = query(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var authenticationContext: LAContext?
        if !allowAuthenticationUI {
            let context = LAContext()
            context.interactionNotAllowed = true
            authenticationContext = context
            query[kSecUseAuthenticationContext as String] = context
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        }
        func read(_ query: [String: Any]) throws -> Data? {
            let (status, item) = withExtendedLifetime(authenticationContext) { readItem(query) }
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let item else {
                throw RelayKeychainError.operationFailed(status == errSecSuccess ? errSecDecode : status)
            }
            return item
        }
        if let data = try read(query) { return data.isEmpty ? nil : data }
        for oldService in identity.previousPairingKeychainServices {
            var old = query
            old[kSecAttrService as String] = oldService
            guard let data = try read(old) else { continue }
            let disabled = forbidInteraction()
            guard disabled == errSecSuccess else { throw RelayKeychainError.operationFailed(disabled) }
            var item = self.query(for: account)
            item[kSecValueData as String] = data
            item[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            if usesDataProtection {
                item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            let status = addMigratedItem(item)
            guard status == errSecSuccess || status == errSecDuplicateItem else {
                throw RelayKeychainError.operationFailed(status)
            }
            var verify = query
            verify[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            guard try read(verify) == data else { throw RelayKeychainError.operationFailed(errSecDuplicateItem) }
            return data.isEmpty ? nil : data
        }
        return nil
    }

    func save(_ configuration: RelayConnectionConfiguration) throws {
        try saveData(JSONEncoder().encode(configuration), account: account)
    }

    private func saveData(_ data: Data, account: String) throws {
        let baseQuery = query(for: account)
        let updates = [kSecValueData as String: data]
        let updateStatus = SystemKeychain.update(baseQuery, updates)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else { throw RelayKeychainError.operationFailed(updateStatus) }

        var item = baseQuery
        item[kSecValueData as String] = data
        if usesDataProtection { item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
        let addStatus = SystemKeychain.add(item)
        guard addStatus == errSecSuccess else { throw RelayKeychainError.operationFailed(addStatus) }
    }

    func query(for account: String) -> [String: Any] {
        var value: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: usesDataProtection,
        ]
        if case .dataProtection(let group) = backend { value[kSecAttrAccessGroup as String] = group }
        return value
    }

}

enum RelayKeychainError: LocalizedError {
    case operationFailed(OSStatus)
    case reauthorizationRequired

    var errorDescription: String? {
        switch self {
        case .operationFailed:
            L10n.render("저장된 연결 키를 읽거나 저장하지 못했어요.")
        case .reauthorizationRequired:
            L10n.render("저장된 페어링에 접근하려면 승인이 필요해요. 설정의 ‘페어링 목록 불러오기’를 눌러 주세요.")
        }
    }
}
