import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

enum FileTransferPhase: String, Codable, Sendable {
    case preparing, transferring, paused, checking, completed, cancelling, cancelled, failed
}
struct FileTransferOrigin: Codable, Equatable, Sendable {
    let item: String
    let revision: String?
    @TaskLocal static var current: FileTransferOrigin?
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
    var folderToken: String? = nil
    var cleanupPending: Bool? = nil
    var needsRemoteCleanup: Bool {
        phase == .completed && savedURL != nil
            && (cleanupPending ?? stagingURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
    }
    var feature: ProductFeature? = nil
    var origin: FileTransferOrigin? = nil
    var effectiveFeature: ProductFeature { feature ?? .files }
    fileprivate var partialDownload: Bool {
        source == id && savedURL == nil && [.preparing, .transferring, .paused].contains(phase)
    }
    fileprivate var supersedesPartialDownload: Bool {
        phase == .completed && savedURL != nil || source == id && [.cancelled, .cancelling, .checking].contains(phase)
    }
}

struct FileTransferJournal: Sendable {
    enum Failure: Error, Equatable { case damagedRecord }
    let root: URL
    var access: DeviceStoreAccess { DeviceStoreAccess(root: root) }
    private static let admission = NSRecursiveLock()
    static var application: FileTransferJournal {
        FileTransferJournal(
            root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("\(RelayIdentity.current.storageName)/Transfer State", isDirectory: true))
    }
    private static func decode(_ data: Data) throws -> FileTransferCheckpoint {
        do { return try JSONDecoder().decode(FileTransferCheckpoint.self, from: data) } catch is DecodingError {
            throw Failure.damagedRecord
        }
    }
    func key(device: String, source: String) -> String {
        V2Bytes.hex(Data(SHA256.hash(data: Data((device + "\u{0}" + source).utf8))))
    }
    func load(_ key: String, allowExpiredTerminal: Bool = false) throws -> FileTransferCheckpoint? {
        Self.admission.lock()
        defer { Self.admission.unlock() }
        let path = root.appendingPathComponent(key + ".json")
        try sweep(requiring: key)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let value = try Self.decode(Data(contentsOf: path))
        if !allowExpiredTerminal, value.phase == .failed, Date().timeIntervalSince(value.updated) > 86400 {
            throw BulkTransferError.remote(.expired)
        }
        return value
    }
    func admitDownload(_ value: FileTransferCheckpoint, key: String) throws {
        try Self.admission.withLock {
            if let staging = value.stagingURL, value.savedURL == nil {
                let directory = staging.deletingLastPathComponent()
                let capacity = try? directory.resourceValues(forKeys: [
                    .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
                ])
                if let plain = capacity?.volumeAvailableCapacity,
                    max(0, value.size - value.offset)
                        > max(Int64(plain), capacity?.volumeAvailableCapacityForImportantUsage ?? 0)
                {
                    throw POSIXError(.ENOSPC)
                }
            }
            try save(value, key: key)
        }
    }
    private func completedStaging(_ value: FileTransferCheckpoint) -> URL? {
        guard value.phase == .completed, let saved = value.savedURL, let staging = value.stagingURL,
            staging.lastPathComponent.hasPrefix(".android-relay-"),
            !saved.standardizedFileURL.path.hasPrefix(staging.standardizedFileURL.path + "/"),
            saved.standardizedFileURL != staging.standardizedFileURL,
            FileManager.default.fileExists(atPath: staging.path)
        else { return nil }
        return staging
    }
    func save(_ input: FileTransferCheckpoint, key: String) throws {
        var value = input
        let completed = completedStaging(value)
        if completed != nil, value.cleanupPending == nil { value.cleanupPending = true }
        Self.admission.lock()
        defer { Self.admission.unlock() }
        try access.write(value.device) {
            try FileManager.default.createDirectory(
                at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !FileManager.default.fileExists(atPath: root.appendingPathComponent(key + ".json").path) {
                let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
                if names.lazy.filter({ $0.hasSuffix(".json") }).count >= 4096 {
                    var count = 0
                    var oldest: (file: URL, updated: Date)?
                    try sweep { file, entry in
                        count += 1
                        if entry.phase == .completed, !entry.needsRemoteCleanup,
                            entry.purpose == nil || entry.purpose == .file,
                            entry.updated < (oldest?.updated ?? .distantFuture)
                        {
                            oldest = (file, entry.updated)
                        }
                    }
                    if count >= 4096 {
                        guard let oldest else { throw BulkTransferError.remote(.busy) }
                        try FileManager.default.removeItem(at: oldest.file)
                    }
                }
            }
            try Self.atomic(JSONEncoder().encode(value), to: root.appendingPathComponent(key + ".json"))
            if let completed { try FileManager.default.removeItem(at: completed) }
        }
    }
    func quarantineDamagedMetadata() throws -> Int {
        try Self.admission.withLock {
            try access.whileIdle {
                let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard parent >= 0 else {
                    if errno == ENOENT { return 0 }
                    throw POSIXError(.EIO)
                }
                defer { close(parent) }
                func ownedDirectory(_ fd: Int32) -> Bool {
                    var info = stat()
                    return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
                        && info.st_mode & 0o077 == 0
                }
                guard ownedDirectory(parent) else { throw Failure.damagedRecord }
                var count = 0
                for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name.hasSuffix(".json")
                {
                    var info = stat()
                    guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                        info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1
                    else { throw Failure.damagedRecord }
                    let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW)
                    guard fd >= 0 else { throw POSIXError(.EIO) }
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    defer { try? handle.close() }
                    var opened = stat()
                    guard fstat(fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
                        throw Failure.damagedRecord
                    }
                    if info.st_size <= 262_144 {
                        let bytes = try handle.readToEnd() ?? Data()
                        if (try? JSONDecoder().decode(FileTransferCheckpoint.self, from: bytes)) != nil { continue }
                    }
                    var current = stat()
                    guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                        current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                        current.st_size == info.st_size, current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                        current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
                    else { throw Failure.damagedRecord }
                    guard mkdirat(parent, ".quarantine", 0o700) == 0 || errno == EEXIST else { throw POSIXError(.EIO) }
                    let destination = openat(parent, ".quarantine", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard destination >= 0 else { throw Failure.damagedRecord }
                    defer { close(destination) }
                    guard ownedDirectory(destination) else { throw Failure.damagedRecord }
                    guard renameat(parent, name, destination, UUID().uuidString.lowercased() + ".json") == 0,
                        fsync(destination) == 0, fsync(parent) == 0
                    else { throw POSIXError(.EIO) }
                    count += 1
                }
                return count
            }
        }
    }
    func sweep(
        now: Date = Date(), requiring required: String? = nil,
        visit: (URL, FileTransferCheckpoint) throws -> Void = { _, _ in }
    ) throws {
        Self.admission.lock()
        defer { Self.admission.unlock() }
        let files: [URL]
        if let required {
            let file = root.appendingPathComponent(required + ".json")
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            files = [file]
        } else {
            guard FileManager.default.fileExists(atPath: root.path) else { return }
            files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        }
        for file in files where file.pathExtension == "json" {
            var value = try Self.decode(Data(contentsOf: file))
            let current = file.deletingPathExtension().lastPathComponent
            do {
                if completedStaging(value) != nil {
                    if value.cleanupPending == nil { value.cleanupPending = true }
                    try save(value, key: current)
                }
                let age = now.timeIntervalSince(value.updated)
                if age > 86400, value.phase != .checking, value.phase != .cancelling,
                    !value.needsRemoteCleanup || age > 8 * 86400
                {
                    let previousPhase = value.phase
                    if let staging = value.stagingURL, staging.lastPathComponent.hasPrefix(".android-relay-"),
                        FileManager.default.fileExists(atPath: staging.path)
                    {
                        try FileManager.default.removeItem(at: staging)
                    }
                    if value.phase != .completed && value.phase != .cancelled { value.phase = .failed }
                    if age > 8 * 86400 {
                        let parts = value.stagingURL?.pathComponents ?? []
                        if !parts.starts(with: ["/", "Volumes"]) || parts.count < 4
                            || FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
                        {
                            try FileManager.default.removeItem(at: file)
                            continue
                        }
                    }
                    if value.phase != previousPhase { try Self.atomic(JSONEncoder().encode(value), to: file) }
                }
            } catch {
                if current == required { throw error }
                ProductDiagnostics.shared.recordFailure(error)
            }
            try visit(file, value)
        }
    }
    static func atomic(_ bytes: Data, to target: URL) throws {
        let temporary = target.appendingPathExtension("tmp")
        try bytes.write(to: temporary)
        let handle = try FileHandle(forWritingTo: temporary)
        defer { try? handle.close() }
        try handle.synchronize()
        guard rename(temporary.path, target.path) == 0 else { throw POSIXError(.EIO) }
        let directory = open(target.deletingLastPathComponent().path, O_RDONLY)
        guard directory >= 0 else { throw POSIXError(.EIO) }
        defer { close(directory) }
        guard fsync(directory) == 0 else { throw POSIXError(.EIO) }
    }
    func find(device: String, transferID: String) throws -> (key: String, value: FileTransferCheckpoint)? {
        try Self.admission.withLock {
            guard FileManager.default.fileExists(atPath: root.path) else { return nil }
            var latest: (key: String, value: FileTransferCheckpoint)?
            for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.pathExtension == "json" {
                let value = try Self.decode(Data(contentsOf: file))
                guard value.device == device, value.id == transferID else { continue }
                let key = file.deletingPathExtension().lastPathComponent
                if value.source != value.id || value.supersedesPartialDownload { return (key, value) }
                if let prior = latest?.value,
                    prior.partialDownload == value.partialDownload
                        ? prior.updated >= value.updated : prior.partialDownload
                {
                    continue
                }
                latest = (key, value)
            }
            return latest
        }
    }
    func uploadKey(device: String, source: URL, purpose: V2TransferPurpose = .file, folderToken: String? = nil)
        -> String
    {
        let path = source.standardizedFileURL.path + (purpose == .file ? "" : "|" + purpose.rawValue)
        return key(device: device, source: path + (folderToken.map { "\u{0}" + $0 } ?? ""))
    }

    func startNewUpload(device: String, source: URL, purpose: V2TransferPurpose = .file, folderToken: String? = nil)
        throws
    {
        try Self.admission.withLock {
            try access.check(device)
            let key = uploadKey(device: device, source: source, purpose: purpose, folderToken: folderToken)
            let file = root.appendingPathComponent(key + ".json")
            try sweep(requiring: key)
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            let previous = try Self.decode(Data(contentsOf: file))
            guard [.completed, .cancelled, .failed].contains(previous.phase) else {
                throw BulkTransferError.checking(previous.id)
            }
            try FileManager.default.removeItem(at: root.appendingPathComponent(key + ".json"))
        }
    }
    func quiesce(device: String) async throws { try await access.fenceAndDrain(device) }

    func retireOtherDownloads(_ finished: FileTransferCheckpoint, keeping key: String) {
        do {
            try sweep { file, earlier in
                guard earlier.device == finished.device, earlier.id == finished.id, earlier.partialDownload,
                    let staging = earlier.stagingURL
                else { return }
                let oldKey = file.deletingPathExtension().lastPathComponent
                guard oldKey != key, staging.lastPathComponent == ".android-relay-" + oldKey,
                    oldKey
                        == self.key(
                            device: earlier.device,
                            source: earlier.id + staging.deletingLastPathComponent().standardizedFileURL.path)
                else { return }
                do {
                    if FileManager.default.fileExists(atPath: staging.path) {
                        try FileManager.default.removeItem(at: staging)
                    }
                    try FileManager.default.removeItem(at: file)
                } catch { ProductDiagnostics.shared.recordFailure(error) }
            }
        } catch { ProductDiagnostics.shared.recordFailure(error) }
    }

    func unresolved(device: String) throws -> [FileTransferCheckpoint] {
        try unresolved(devices: [device])
    }
    func unresolved(devices: Set<String>) throws -> [FileTransferCheckpoint] {
        guard !devices.isEmpty else { return [] }
        var pending: [FileTransferCheckpoint] = []
        var claimed: [String: Set<String>] = [:]
        try sweep { file, entry in
            guard devices.contains(entry.device), entry.purpose == nil || entry.purpose == .file else { return }
            if entry.supersedesPartialDownload {
                claimed[entry.device, default: []].insert(entry.id)
            }
            guard entry.needsRemoteCleanup || ![.completed, .cancelled, .failed].contains(entry.phase) else { return }
            if file.deletingPathExtension().lastPathComponent
                == key(
                    device: entry.device,
                    source: entry.source + "|companionUpdate")
            {
                return
            }
            if entry.transport == nil, [.preparing, .transferring, .paused].contains(entry.phase) {
                var stopped = entry
                stopped.phase = .failed
                try save(stopped, key: file.deletingPathExtension().lastPathComponent)
                pending.append(stopped)
            } else {
                pending.append(entry)
            }
        }
        pending.sort { $0.updated < $1.updated }
        return pending.reversed().filter {
            $0.source != $0.id || $0.supersedesPartialDownload || claimed[$0.device, default: []].insert($0.id).inserted
        }.reversed()
    }

    @discardableResult func remove(device: String) throws -> Int64 {
        Self.admission.lock()
        defer { Self.admission.unlock() }
        guard FileManager.default.fileExists(atPath: root.path) else { return 0 }
        var count: Int64 = 0
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
            let entry: FileTransferCheckpoint
            do { entry = try Self.decode(Data(contentsOf: file)) } catch Failure.damagedRecord { continue }
            if entry.device == device {
                if let staging = entry.stagingURL, staging.lastPathComponent.hasPrefix(".android-relay-"),
                    FileManager.default.fileExists(atPath: staging.path)
                {
                    try FileManager.default.removeItem(at: staging)
                }
                try FileManager.default.removeItem(at: file)
                count += 1
            }
        }
        return count
    }
}
