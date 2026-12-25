import AndroidRelayCore
import CryptoKit
import Foundation
import Security

final class SealedKeychain: KeychainStore, @unchecked Sendable {
    struct Enclave: Sendable {
        typealias Agreement = @Sendable (P256.KeyAgreement.PublicKey) throws -> SharedSecret
        var create: @Sendable () throws -> (saved: Data, agreement: Agreement)
        var restore: @Sendable (Data) throws -> Agreement

        static let live = Enclave(
            create: {
                guard
                    let access = SecAccessControlCreateWithFlags(
                        nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                        .privateKeyUsage, nil)
                else { throw RelayKeychainError.operationFailed(errSecNotAvailable) }
                let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
                return (key.dataRepresentation, { try key.sharedSecretFromKeyAgreement(with: $0) })
            },
            restore: { saved in
                let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: saved)
                return { try key.sharedSecretFromKeyAgreement(with: $0) }
            })
    }

    private struct Envelope: Codable {
        var enclave: Data
        var peer: Data
        var box: Data
    }
    private struct Seal {
        var enclave: Data
        var peer: Data
        var key: SymmetricKey
    }
    private enum Stamp: Equatable { case missing, file(inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int) }
    private static let purpose = Data("Doppel sealed items v1".utf8)

    private let directory: URL
    private let file: URL
    private let enclave: Enclave
    private let lock = NSLock()
    private var seal: Seal?
    private var items = KeychainItems()
    private var loaded: Stamp?

    static func standard() -> SealedKeychain {
        SealedKeychain(
            directory: URL.applicationSupportDirectory
                .appending(path: RelayIdentity.current.storageName).appending(path: "Vault"))
    }

    init(directory: URL, enclave: Enclave = .live) {
        self.directory = directory
        self.enclave = enclave
        file = directory.appending(path: "items.sealed")
    }

    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        lock.withLock {
            let status = current() ? errSecSuccess : exclusively(load)
            return status == errSecSuccess ? items.copy(query) : (status, nil)
        }
    }
    func add(_ item: [String: Any]) -> OSStatus { change { $0.add(item) } }
    func update(_ query: [String: Any], _ values: [String: Any]) -> OSStatus { change { $0.update(query, values) } }
    func delete(_ query: [String: Any]) -> OSStatus { change { $0.delete(query) } }

    private func change(_ body: (inout KeychainItems) -> OSStatus) -> OSStatus {
        lock.withLock {
            exclusively {
                let status = load()
                guard status == errSecSuccess else { return status }
                var next = items
                let result = body(&next)
                guard result == errSecSuccess, next != items else { return result }
                return store(next)
            }
        }
    }

    private func exclusively(_ work: () -> OSStatus) -> OSStatus {
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch { return errSecIO }
        let descriptor = open(directory.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return errSecIO }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 { guard errno == EINTR else { return errSecIO } }
        defer { flock(descriptor, LOCK_UN) }
        return work()
    }

    private func stamp() -> Stamp? {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return errno == ENOENT ? .missing : nil }
        return .file(
            inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
            nanoseconds: info.st_mtimespec.tv_nsec)
    }
    private func current() -> Bool {
        guard let loaded else { return false }
        return stamp() == loaded
    }

    private func load() -> OSStatus {
        guard let now = stamp() else { return errSecIO }
        if now == loaded { return errSecSuccess }
        guard now != .missing else {
            items = .init()
            seal = nil
            loaded = now
            return errSecSuccess
        }
        guard let bytes = try? Data(contentsOf: file) else { return errSecIO }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes),
            let peer = try? P256.KeyAgreement.PublicKey(rawRepresentation: envelope.peer),
            let agreement = try? enclave.restore(envelope.enclave)
        else { return setAside() }
        guard let key = try? Self.key(agreement, peer) else { return errSecNotAvailable }
        guard let box = try? AES.GCM.SealedBox(combined: envelope.box),
            let plain = try? AES.GCM.open(box, using: key, authenticating: Self.purpose),
            let saved = try? JSONDecoder().decode(KeychainItems.self, from: plain)
        else { return setAside() }
        items = saved
        seal = Seal(enclave: envelope.enclave, peer: envelope.peer, key: key)
        loaded = now
        return errSecSuccess
    }

    private func store(_ next: KeychainItems) -> OSStatus {
        do {
            let seal = try seal ?? newSeal()
            guard
                let box = try AES.GCM.seal(JSONEncoder().encode(next), using: seal.key, authenticating: Self.purpose)
                    .combined
            else { return errSecNotAvailable }
            let bytes = try JSONEncoder().encode(Envelope(enclave: seal.enclave, peer: seal.peer, box: box))
            guard write(bytes), let now = stamp() else { return errSecIO }
            self.seal = seal
            items = next
            loaded = now
            return errSecSuccess
        } catch { return errSecNotAvailable }
    }

    private func newSeal() throws -> Seal {
        let made = try enclave.create()
        let peer = P256.KeyAgreement.PrivateKey().publicKey
        return Seal(enclave: made.saved, peer: peer.rawRepresentation, key: try Self.key(made.agreement, peer))
    }

    private static func key(_ agreement: Enclave.Agreement, _ peer: P256.KeyAgreement.PublicKey) throws -> SymmetricKey
    {
        try agreement(peer).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: purpose, sharedInfo: Data(), outputByteCount: 32)
    }

    private func setAside() -> OSStatus {
        guard rename(file.path, directory.appending(path: "items.unreadable").path) == 0 else { return errSecIO }
        items = .init()
        seal = nil
        loaded = .missing
        return errSecSuccess
    }

    private func write(_ bytes: Data) -> Bool {
        let draft = directory.appending(path: ".items-\(UUID().uuidString)").path
        let descriptor = open(draft, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        let written = bytes.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += count
            }
            return fsync(descriptor) == 0
        }
        guard close(descriptor) == 0, written, rename(draft, file.path) == 0 else {
            unlink(draft)
            return false
        }
        return true
    }
}
