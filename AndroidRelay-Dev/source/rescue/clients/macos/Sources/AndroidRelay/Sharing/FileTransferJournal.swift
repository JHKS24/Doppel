import AndroidRelayCore
import CryptoKit
import Foundation
import Darwin

enum FileTransferPhase: String, Codable, Sendable {
    case preparing, transferring, paused, checking, completed, cancelling, cancelled, failed
}
struct FileTransferCheckpoint: Codable, Sendable {
    var id: String
    var device: String
    var source: String
    var name: String
    var size: Int64
    var sha256: String
    var mime: String
    var offset: Int64 = 0
    var phase = FileTransferPhase.preparing
    var updated = Date()
    var savedURL: URL?
    var stagingURL: URL?
    var transport: V2Transport? = nil
    var purpose: V2TransferPurpose? = nil
    var cleanupPending: Bool? = nil
    var needsRemoteCleanup: Bool {
        phase == .completed && savedURL != nil && (cleanupPending ?? stagingURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
    }
    var feature: ProductFeature? = nil
    var effectiveFeature: ProductFeature { feature ?? .files }
}

struct FileTransferJournal: Sendable {
    enum Failure: Error, Equatable { case damagedRecord }
    let root: URL
    var access: DeviceStoreAccess { DeviceStoreAccess(root: root) }
    private static let admission = NSRecursiveLock()
    static var application: FileTransferJournal {
        FileTransferJournal(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(RelayIdentity.current.storageName)/Transfer State", isDirectory: true))
    }
    private static func decode(_ data: Data) throws -> FileTransferCheckpoint {
        do { return try JSONDecoder().decode(FileTransferCheckpoint.self, from: data) }
        catch is DecodingError { throw Failure.damagedRecord }
    }
    func key(device: String, source: String) -> String {
        SHA256.hash(data: Data((device + "\u{0}" + source).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func load(_ key: String, allowExpiredTerminal: Bool = false) throws -> FileTransferCheckpoint? {
        Self.admission.lock(); defer { Self.admission.unlock() }
        try sweep()
        let path = root.appendingPathComponent(key + ".json")
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let value = try Self.decode(Data(contentsOf: path))
        if !allowExpiredTerminal, value.phase == .failed, Date().timeIntervalSince(value.updated) > 86400 { throw BulkTransferError.remote(.expired) }
        return value
    }
    func admitDownload(_ value: FileTransferCheckpoint, key: String, limit: Int64 = 2_147_483_648) throws {
        try Self.admission.withLock {
            try sweep()
            let files = FileManager.default.fileExists(atPath: root.path)
                ? try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) : []
            if let staging = value.stagingURL, value.savedURL == nil {
                let attributes = try FileManager.default.attributesOfFileSystem(forPath: staging.deletingLastPathComponent().path)
                guard let available = attributes[.systemFreeSize] as? NSNumber,
                    max(0, value.size - value.offset) <= available.int64Value else { throw BulkTransferError.remote(.space) }
            }
            var reserved: Int64 = 0
            for file in files where file.pathExtension == "json" && file.lastPathComponent != key + ".json" {
                let existing = try Self.decode(Data(contentsOf: file))
                guard existing.device == value.device else { continue }
                let bytes = try reservedDownloadBytes(existing)
                guard bytes <= limit - reserved else { throw BulkTransferError.remote(.space) }
                reserved += bytes
            }
            let requested = try reservedDownloadBytes(value, admitting: true)
            guard requested <= limit - reserved else { throw BulkTransferError.remote(.space) }
            try save(value, key: key)
        }
    }
    private func reservedDownloadBytes(_ value: FileTransferCheckpoint, admitting: Bool = false) throws -> Int64 {
        guard value.size >= 0 else { throw Failure.damagedRecord }
        guard let staging = value.stagingURL else { return 0 }
        var metadata = stat()
        if lstat(staging.path, &metadata) == 0 { return value.size }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if admitting && value.savedURL == nil { return value.size }
        return [.completed, .cancelled, .failed].contains(value.phase) ? 0 : value.size
    }
    private func completedStaging(_ value: FileTransferCheckpoint) -> URL? {
        guard value.phase == .completed, let saved = value.savedURL, let staging = value.stagingURL,
              staging.lastPathComponent.hasPrefix(".android-relay-"),
              !saved.standardizedFileURL.path.hasPrefix(staging.standardizedFileURL.path + "/"),
              saved.standardizedFileURL != staging.standardizedFileURL,
              FileManager.default.fileExists(atPath: staging.path) else { return nil }
        return staging
    }
    func save(_ input: FileTransferCheckpoint, key: String) throws {
        var value = input
        let completed = completedStaging(value)
        if completed != nil, value.cleanupPending == nil { value.cleanupPending = true }
        Self.admission.lock(); defer { Self.admission.unlock() }
        try access.write(value.device) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !FileManager.default.fileExists(atPath: root.appendingPathComponent(key + ".json").path) {
                try sweep()
                guard try FileManager.default.contentsOfDirectory(atPath: root.path).filter({ $0.hasSuffix(".json") }).count < 4096 else { throw BulkTransferError.remote(.busy) }
            }
            try Self.atomic(JSONEncoder().encode(value), to: root.appendingPathComponent(key + ".json"))
            if let completed { try FileManager.default.removeItem(at: completed) }
        }
    }
    func quarantineDamagedMetadata() throws -> Int {
        try Self.admission.withLock { try access.whileIdle {
            let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard parent >= 0 else {
                if errno == ENOENT { return 0 }
                throw POSIXError(.EIO)
            }
            defer { close(parent) }
            func ownedDirectory(_ fd: Int32) -> Bool {
                var info = stat()
                return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR &&
                    info.st_uid == getuid() && info.st_mode & 0o077 == 0
            }
            guard ownedDirectory(parent) else { throw Failure.damagedRecord }
            var count = 0
            for name in try FileManager.default.contentsOfDirectory(atPath: root.path) {
                guard name.hasSuffix(".json"), name.utf8.count == 69,
                    name.dropLast(5).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { continue }
                var info = stat()
                guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                    info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
                    info.st_size >= 0, info.st_size <= 262_144 else { throw Failure.damagedRecord }
                let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW)
                guard fd >= 0 else { throw POSIXError(.EIO) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                var opened = stat()
                guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                    throw Failure.damagedRecord
                }
                let bytes = try handle.read(upToCount: 262_145) ?? Data()
                if (try? JSONDecoder().decode(FileTransferCheckpoint.self, from: bytes)) != nil { continue }
                var current = stat()
                guard bytes.count == info.st_size, fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                    current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                    current.st_size == info.st_size, current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                    current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw Failure.damagedRecord }
                guard mkdirat(parent, ".quarantine", 0o700) == 0 || errno == EEXIST else { throw POSIXError(.EIO) }
                let destination = openat(parent, ".quarantine", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard destination >= 0 else { throw Failure.damagedRecord }
                defer { close(destination) }
                guard ownedDirectory(destination) else { throw Failure.damagedRecord }
                guard renameat(parent, name, destination, UUID().uuidString.lowercased() + ".json") == 0,
                    fsync(destination) == 0, fsync(parent) == 0 else { throw POSIXError(.EIO) }
                count += 1
            }
            return count
        } }
    }
    func sweep(now: Date = Date()) throws {
        Self.admission.lock(); defer { Self.admission.unlock() }
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            var value = try Self.decode(Data(contentsOf: file))
            if completedStaging(value) != nil {
                if value.cleanupPending == nil { value.cleanupPending = true }
                try save(value, key: file.deletingPathExtension().lastPathComponent)
            }
            let age = now.timeIntervalSince(value.updated)
            if age > 86400, value.phase != .checking, value.phase != .cancelling, !value.needsRemoteCleanup {
                let previousPhase = value.phase
                if let staging = value.stagingURL, staging.lastPathComponent.hasPrefix(".android-relay-"),
                   FileManager.default.fileExists(atPath: staging.path) {
                    try FileManager.default.removeItem(at: staging)
                }
                if value.phase != .completed && value.phase != .cancelled { value.phase = .failed }
                if age > 8 * 86400 { try FileManager.default.removeItem(at: file) }
                else if value.phase != previousPhase { try Self.atomic(JSONEncoder().encode(value), to: file) }
            }
        }
    }
    static func atomic(_ bytes: Data, to target: URL) throws {
        let temporary = target.appendingPathExtension("tmp")
        try bytes.write(to: temporary, options: .atomic)
        let handle = try FileHandle(forWritingTo: temporary); defer { try? handle.close() }
        try handle.synchronize()
        guard rename(temporary.path, target.path) == 0 else { throw POSIXError(.EIO) }
        let directory = open(target.deletingLastPathComponent().path, O_RDONLY)
        guard directory >= 0 else { throw POSIXError(.EIO) }; defer { close(directory) }
        guard fsync(directory) == 0 else { throw POSIXError(.EIO) }
    }
    func find(device: String, transferID: String) throws -> (key: String, value: FileTransferCheckpoint)? {
        try Self.admission.withLock {
            guard FileManager.default.fileExists(atPath: root.path) else { return nil }
            for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                let value = try Self.decode(Data(contentsOf: file))
                if value.device == device && value.id == transferID { return (file.deletingPathExtension().lastPathComponent, value) }
            }
            return nil
        }
    }
    func startNewUpload(device: String, source: URL, purpose: V2TransferPurpose = .file) throws {
        try Self.admission.withLock {
            try access.check(device)
            let key = key(device: device, source: source.standardizedFileURL.path + (purpose == .file ? "" : "|" + purpose.rawValue))
            try sweep()
            let file = root.appendingPathComponent(key + ".json")
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            let previous = try Self.decode(Data(contentsOf: file))
            guard [.completed, .cancelled, .failed].contains(previous.phase) else { throw BulkTransferError.checking(previous.id) }
            try FileManager.default.removeItem(at: root.appendingPathComponent(key + ".json"))
        }
    }
    func quiesce(device: String) async throws { try await access.fenceAndDrain(device) }

    func unresolved(device: String) throws -> [FileTransferCheckpoint] {
        try Self.admission.withLock {
            try sweep()
            guard FileManager.default.fileExists(atPath: root.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .compactMap { file -> FileTransferCheckpoint? in
                    let entry = try Self.decode(Data(contentsOf: file))
                    guard file.deletingPathExtension().lastPathComponent != key(device: entry.device, source: entry.source + "|companionUpdate"),
                        entry.purpose == nil || entry.purpose == .file else { return nil }
                    return entry
                }
                .filter { $0.device == device && ($0.needsRemoteCleanup || ![.completed, .cancelled, .failed].contains($0.phase)) }
                .sorted { $0.updated < $1.updated }
        }
    }

    @discardableResult func remove(device: String) throws -> Int64 {
        Self.admission.lock(); defer { Self.admission.unlock() }
        guard FileManager.default.fileExists(atPath: root.path) else { return 0 }
        var count: Int64 = 0
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            let entry = try Self.decode(Data(contentsOf: file))
            if entry.device == device {
                if let staging = entry.stagingURL, staging.lastPathComponent.hasPrefix(".android-relay-"), FileManager.default.fileExists(atPath: staging.path) {
                    try FileManager.default.removeItem(at: staging)
                }
                try FileManager.default.removeItem(at: file); count += 1
            }
        }
        return count
    }
}
