import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

enum ContentDownloadExecution {
    @TaskLocal static var userInitiated = false
}

enum ContentDownloadPolicy {
    enum Decision: Equatable { case allowed, disabled, disconnected, cellular, metered, unknown }
    static func decision(
        policy: ProductPolicy, connected: Bool, internet: Bool,
        phoneNetwork: ProductNetworkKind?, phoneMetered: Bool?, macExpensive: Bool
    ) -> Decision {
        guard connected, policy.connectionPermitted else { return .disconnected }
        guard policy.automaticContentSync else { return .disabled }
        guard internet else { return .allowed }
        switch phoneNetwork {
        case .cellular:
            if !policy.allowCellularContentSync { return .cellular }
        case .wifi, .ethernet:
            if phoneMetered != false, !policy.allowMeteredContentSync { return .metered }
        case .vpn, .unknown, nil:
            if !policy.allowCellularContentSync || !policy.allowMeteredContentSync { return .unknown }
        case .some(.none): return .unknown
        }
        if macExpensive, !policy.allowMeteredContentSync { return .metered }
        return .allowed
    }
}

struct OfflineRecentContent: Codable, Equatable, Sendable {
    var scope: String
    var page: ProductRecentPage
    var folder = ""
    var range: String?
    var sort: String?
    var descending: Bool?
}
struct OfflineContentChange: Sendable {
    var phone: OfflinePhoneContent?
    var recent: [String: OfflineRecentContent]?
}
struct OfflineContentSnapshot: Codable, Equatable, Sendable {
    var version = 1
    var phone = OfflinePhoneContent()
    var recent: [String: OfflineRecentContent] = [:]
    var updatedAt: Date = Date()
    fileprivate var parts: [String: UUID]?
}

actor OfflineContentStore {
    let root: URL
    private let keyProvider: @Sendable () throws -> SymmetricKey
    private var cachedKey: SymmetricKey?
    private let write: @Sendable (Data, URL) throws -> Void
    private let now: @Sendable () -> Date
    private struct Part: Equatable {
        let id: UUID
        let stamp: ReceivedFileMetadata
    }
    private struct Memory {
        let device: String
        let stamp: ReceivedFileMetadata
        let snapshot: OfflineContentSnapshot
        let bytes: Int
        let parts: [String: Part]
        var omitted = Set<String>()
    }
    private var verified: (device: String, parts: [String: Part])?
    private var memory: Memory?
    var memoryCacheBytes: Int { memory?.bytes ?? 0 }
    var memoryCacheDevice: String? { memory?.device }
    private(set) var authenticatedReadCount = 0
    private var blocked = Set<String>()
    static let maximumBytes = 48 * 1024 * 1024
    init(
        root: URL, key: @escaping @Sendable () throws -> SymmetricKey,
        now: @escaping @Sendable () -> Date = { Date() },
        write: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) {
        self.root = root
        keyProvider = key
        self.now = now
        self.write = write
    }
    static func production() -> OfflineContentStore {
        OfflineContentStore(
            root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("\(RelayIdentity.current.storageName)/Offline Content", isDirectory: true),
            key: { try RelayConfigurationKeychain().historyEncryptionKey() })
    }
    private func key() throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        let next = try keyProvider()
        cachedKey = next
        return next
    }
    private func url(_ device: String) -> URL {
        let name = V2Bytes.hex(Data(SHA256.hash(data: Data(device.utf8))))
        return root.appendingPathComponent(name + ".sealed")
    }
    private func aad(_ device: String) -> Data { Data(("AndroidRelay.OfflineContent.v1\0" + device).utf8) }
    private func fingerprint(_ path: URL) throws -> ReceivedFileMetadata? {
        guard let info = try ReceivedFileMetadata.read(path) else { return nil }
        guard info.size > 0 else { throw ProductError.invalidFile }
        guard info.size <= Self.maximumBytes else { throw ProductError.remote("size") }
        return info
    }
    private func read<T: Decodable>(_ path: URL, stamp: ReceivedFileMetadata, binding: Data, as type: T.Type) throws
        -> T
    {
        let bytes = try Data(contentsOf: path)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key(), authenticating: binding)
        authenticatedReadCount += 1
        guard try fingerprint(path) == stamp else { throw ProductError.invalidFile }
        return try JSONDecoder().decode(type, from: plain)
    }
    func load(device: String) throws -> OfflineContentSnapshot? { try record(device)?.snapshot }

    private func record(_ device: String, needing fields: Set<String>? = nil) throws -> Memory? {
        let cached = memory
        memory = nil
        guard !blocked.contains(device) else { return nil }
        let path = url(device)
        guard let stamp = try fingerprint(path) else { return nil }
        if let cached, cached.device == device, cached.stamp == stamp,
            try cached.parts.values.allSatisfy({
                try fingerprint(path.appendingPathExtension($0.id.uuidString)) == $0.stamp
            })
        {
            memory = cached
            return cached
        }
        var snapshot = try read(path, stamp: stamp, binding: aad(device), as: OfflineContentSnapshot.self)
        guard snapshot.version == 1 || snapshot.version == 2 else { throw ProductError.invalidFile }
        var parts = [String: Part]()
        var omitted = Set<String>()
        var bytes = Int(stamp.size) - 28
        if snapshot.version == 2 {
            guard let ids = snapshot.parts else { throw ProductError.invalidFile }
            func restore<T: Decodable>(_ name: String, into value: inout T) throws {
                guard let id = ids[name] else { return }
                let file = path.appendingPathExtension(id.uuidString)
                guard let stamp = try fingerprint(file) else { throw ProductError.invalidFile }
                bytes += Int(stamp.size)
                guard bytes <= Self.maximumBytes - 28 else { throw ProductError.remote("size") }
                let part = Part(id: id, stamp: stamp)
                parts[name] = part
                if let fields, !fields.contains(name), verified?.device == device, verified?.parts[name] == part {
                    omitted.insert(name)
                } else {
                    value = try read(
                        file, stamp: stamp, binding: aad(device) + Data((name + id.uuidString).utf8), as: T.self)
                }
            }
            try restore("threads", into: &snapshot.phone.threads)
            try restore("calls", into: &snapshot.phone.calls)
            try restore("contacts", into: &snapshot.phone.contacts)
            try restore("histories", into: &snapshot.phone.histories)
            try restore("recent", into: &snapshot.recent)
            snapshot.parts = nil
            snapshot.version = 1
        }
        verified = (device, parts)
        let loaded = Memory(
            device: device, stamp: stamp, snapshot: snapshot, bytes: bytes, parts: parts, omitted: omitted)
        if omitted.isEmpty, bytes <= 4 * 1024 * 1024 { memory = loaded }
        return loaded
    }

    func merge(device: String, phone: OfflinePhoneContent? = nil, recent: [String: OfflineRecentContent]? = nil) throws
        -> Date?
    {
        try merge(device: device, changes: [.init(phone: phone, recent: recent)])
    }

    func merge(device: String, changes: [OfflineContentChange]) throws -> Date? {
        guard !blocked.contains(device) else { return nil }
        var fields = Set<String>()
        for change in changes {
            if let phone = change.phone {
                if phone.threads != nil {
                    fields.insert("threads")
                    fields.insert("histories")
                }
                if phone.calls != nil { fields.insert("calls") }
                if phone.contacts != nil { fields.insert("contacts") }
                if phone.historiesAreAuthoritative != false { fields.insert("histories") }
            }
            if change.recent != nil { fields.insert("recent") }
        }
        let old = try record(device, needing: fields)
        let previous = old?.snapshot
        var snapshot = previous ?? OfflineContentSnapshot()
        for change in changes {
            if let phone = change.phone {
                if let threads = phone.threads { snapshot.phone.threads = threads }
                if let calls = phone.calls { snapshot.phone.calls = calls }
                if let contacts = phone.contacts { snapshot.phone.contacts = contacts }
                if phone.historiesAreAuthoritative != false {
                    snapshot.phone.histories = phone.histories
                    snapshot.phone.historiesAreAuthoritative = true
                }
                if let threads = phone.threads, !snapshot.phone.histories.isEmpty {
                    let ids = Set(threads.map(\.id))
                    snapshot.phone.histories = snapshot.phone.histories.filter { ids.contains($0.key) }
                }
            }
            if let recent = change.recent { snapshot.recent = recent }
        }
        if let previous, snapshot.phone == previous.phone, snapshot.recent == previous.recent {
            return previous.updatedAt
        }
        if previous == nil, snapshot.phone == OfflinePhoneContent(), snapshot.recent.isEmpty { return nil }
        snapshot.updatedAt = now()
        let path = url(device)
        var index = snapshot
        var parts = [String: Part]()
        var bytes = 0
        var staged = [URL]()
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { for file in staged { try? FileManager.default.removeItem(at: file) } }
        func store<T: Encodable & Equatable>(_ name: String, _ value: inout T, previous: T?, empty: T) throws {
            if let part = old?.parts[name], old?.omitted.contains(name) == true || previous == value {
                parts[name] = part
                bytes += Int(part.stamp.size)
                value = empty
                return
            }
            guard value != empty else { return }
            let data = try JSONEncoder().encode(value)
            guard data.count >= 32 * 1024 else { return }
            bytes += data.count + 28
            guard bytes <= Self.maximumBytes - 28 else { throw ProductError.remote("size") }
            let id = UUID()
            let file = path.appendingPathExtension(id.uuidString)
            let binding = aad(device) + Data((name + id.uuidString).utf8)
            let encrypted = try AES.GCM.seal(data, using: key(), authenticating: binding).combined!
            staged.append(file)
            try write(encrypted, file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            guard let stamp = try fingerprint(file) else { throw ProductError.invalidFile }
            parts[name] = Part(id: id, stamp: stamp)
            value = empty
        }
        try store("threads", &index.phone.threads, previous: previous?.phone.threads, empty: nil)
        try store("calls", &index.phone.calls, previous: previous?.phone.calls, empty: nil)
        try store("contacts", &index.phone.contacts, previous: previous?.phone.contacts, empty: nil)
        try store("histories", &index.phone.histories, previous: previous?.phone.histories, empty: [:])
        try store("recent", &index.recent, previous: previous?.recent, empty: [:])
        if !parts.isEmpty {
            index.version = 2
            index.parts = parts.mapValues(\.id)
        }
        let data = try JSONEncoder().encode(index)
        bytes += data.count
        guard bytes <= Self.maximumBytes - 28 else { throw ProductError.remote("size") }
        let encrypted = try AES.GCM.seal(data, using: key(), authenticating: aad(device)).combined!
        try write(encrypted, path)
        staged.removeAll()
        memory = nil
        if let old {
            for (name, part) in old.parts where parts[name]?.id != part.id {
                try FileManager.default.removeItem(at: path.appendingPathExtension(part.id.uuidString))
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        guard let stamp = try fingerprint(path) else { throw ProductError.invalidFile }
        verified = (device, parts)
        if old?.omitted.isEmpty != false, bytes <= 4 * 1024 * 1024 {
            memory = Memory(device: device, stamp: stamp, snapshot: snapshot, bytes: bytes, parts: parts)
        }
        return snapshot.updatedAt
    }
    func remove(device: String) throws {
        blocked.insert(device)
        if memory?.device == device { memory = nil }
        if verified?.device == device { verified = nil }
        let path = url(device)
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where file.deletingPathExtension().lastPathComponent == path.lastPathComponent
            && UUID(uuidString: file.pathExtension) != nil
        {
            try FileManager.default.removeItem(at: file)
        }
    }
    func resume(device: String) { blocked.remove(device) }
    func clear() throws {
        memory = nil
        verified = nil
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }
}
