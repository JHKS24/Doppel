import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

private final class PreviewHelperShellLocationLeases: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens = Set<UUID>()

    func acquire() -> UUID {
        lock.withLock {
            let token = UUID()
            tokens.insert(token)
            return token
        }
    }

    func release(_ token: UUID) { _ = lock.withLock { tokens.remove(token) } }
    var isEmpty: Bool { lock.withLock { tokens.isEmpty } }
}

actor PreviewDiskCache {
    static let shared = PreviewDiskCache()
    enum Failure: Error { case unsafeDirectory, removedDevice, occupied }
    private var directory: URL {
        didSet {
            directoryPaths = nil
            warm.removeAllObjects()
        }
    }
    private var directoryPaths: [String]?
    private var budget: Int
    private let maximumFiles: Int
    private var idleLifetime: TimeInterval
    private let now: @Sendable () -> Date
    private var automaticCleanup = true
    private let persistentPolicy: Bool
    private var unresolvedRoot: (@Sendable () -> URL?)?
    private var scopedURL: URL?
    private var loaded = false
    private var blocked = Set<String>()
    private var entries: [String: Entry] = [:]
    private var oldest: String?, newest: String?
    private final class Hit {
        let stamp: ReceivedFileMetadata
        let record: Record
        init(_ stamp: ReceivedFileMetadata, _ record: Record) {
            self.stamp = stamp
            self.record = record
        }
    }
    private let warm = NSCache<NSString, Hit>()
    private var bytes = 0
    private var lastClock: Date?
    private var expiryTask: Task<Void, Never>?
    private nonisolated let helperShellLocationLeases = PreviewHelperShellLocationLeases()
    private(set) var reconciliationCount = 0
    private(set) var storageFailed = false
    private struct Entry {
        let device: String, size: Int
        var used: Date, persistedUse: Date
        let digest: String, revision: String
        var stamp: ReceivedFileMetadata?
        var older: String?, newer: String?
    }
    private struct Record: Codable {
        let device: String
        let namespace: String
        let id: String
        let revision: String
        let data: Data
    }
    init(
        directory: URL? = nil, budget: Int? = nil,
        maximumFiles: Int = 4096, idleLifetime: TimeInterval? = nil,
        resolveRoot: (@Sendable () -> URL?)? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        var savedRoot = resolveRoot
        self.persistentPolicy = directory == nil && budget == nil && idleLifetime == nil
        self.directory = directory ?? Self.defaultDirectory
        self.budget = max(0, budget ?? 128 * 1_024 * 1_024)
        self.maximumFiles = max(0, maximumFiles)
        self.idleLifetime = max(0, idleLifetime ?? 7 * 24 * 60 * 60)
        self.now = now
        warm.countLimit = 64
        if persistentPolicy {
            let defaults = UserDefaults.standard
            self.budget = StorageCachePolicy.limit(defaults) * 1_024 * 1_024
            self.idleLifetime = Double(StorageCachePolicy.days(defaults)) * 86_400
            self.automaticCleanup = StorageCachePolicy.automatic(defaults)
            if let bookmark = defaults.data(forKey: StorageCachePolicy.bookmarkKey) {
                savedRoot = { PreviewCacheBookmark.open(bookmark) }
            }
        }
        if let savedRoot {
            if let root = savedRoot() {
                self.scopedURL = root
                self.directory = root.appendingPathComponent(
                    "\(RelayIdentity.current.storageName) Cache", isDirectory: true)
            } else {
                self.unresolvedRoot = savedRoot
            }
        }
    }
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
            "\(RelayIdentity.current.storageName)/Preview Cache", isDirectory: true)
    }
    func currentDirectory() throws -> URL {
        if let resolve = unresolvedRoot {
            guard let root = resolve() else { throw Failure.unsafeDirectory }
            scopedURL = root
            directory = root.appendingPathComponent("\(RelayIdentity.current.storageName) Cache", isDirectory: true)
            unresolvedRoot = nil
            storageFailed = false
        }
        if let scopedURL, !FileManager.default.fileExists(atPath: scopedURL.path) { throw Failure.unsafeDirectory }
        return directory
    }
    func acquireHelperShellLocationLease(expected: URL) throws -> UUID {
        guard try currentDirectory().standardizedFileURL == expected.standardizedFileURL else {
            throw Failure.unsafeDirectory
        }
        return helperShellLocationLeases.acquire()
    }
    nonisolated func releaseHelperShellLocationLease(_ token: UUID) { helperShellLocationLeases.release(token) }
    func configure(limitMiB: Int, automaticCleanup: Bool, retentionDays: Int) throws {
        guard (16...16384).contains(limitMiB), [1, 7, 30, 90].contains(retentionDays) else {
            throw Failure.unsafeDirectory
        }
        try reconcile()
        try verifyDirectory()
        let old = (budget, self.automaticCleanup, idleLifetime)
        budget = limitMiB * 1_024 * 1_024
        self.automaticCleanup = automaticCleanup
        idleLifetime = Double(retentionDays) * 86_400
        do { try trim() } catch {
            (budget, self.automaticCleanup, idleLifetime) = old
            throw error
        }
        expiryTask?.cancel()
        expiryTask = nil
        scheduleExpiry()
    }
    @discardableResult func relocate(to target: URL, scope: URL? = nil, bookmark: Data? = nil) throws -> Int {
        guard helperShellLocationLeases.isEmpty else { throw Failure.unsafeDirectory }
        let unavailable = (try? currentDirectory()) == nil
        if !unavailable {
            try reconcile()
            try verifyDirectory()
        }
        try Self.verifyPath(Self.parents(target))
        if directory.standardizedFileURL == target.standardizedFileURL {
            if persistentPolicy {
                if let bookmark {
                    UserDefaults.standard.set(bookmark, forKey: StorageCachePolicy.bookmarkKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: StorageCachePolicy.bookmarkKey)
                }
            }
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = scope
            unresolvedRoot = nil
            storageFailed = false
            if unavailable { resetIndex() }
            return 0
        }
        let old = directory
        try FileManager.default.createDirectory(
            at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.verifyPath(Self.parents(target))
        guard
            try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil).allSatisfy({
                $0.pathExtension != "relaypreview"
            })
        else { throw Failure.occupied }
        var copied: [URL] = []
        var stamps: [String: ReceivedFileMetadata] = [:]
        do {
            for key in entries.keys where !unavailable {
                let source = old.appendingPathComponent(key)
                let dest = target.appendingPathComponent(key)
                guard !FileManager.default.fileExists(atPath: dest.path), try decode(source) != nil else {
                    throw Failure.unsafeDirectory
                }
                try FileManager.default.copyItem(at: source, to: dest)
                copied.append(dest)
                guard try Data(contentsOf: source) == Data(contentsOf: dest) else { throw Failure.unsafeDirectory }
                stamps[key] = try ReceivedFileMetadata.read(dest)
            }
            if persistentPolicy {
                if let bookmark {
                    UserDefaults.standard.set(bookmark, forKey: StorageCachePolicy.bookmarkKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: StorageCachePolicy.bookmarkKey)
                }
            }
            directory = target
            unresolvedRoot = nil
            for (key, stamp) in stamps { entries[key]?.stamp = stamp }
            if unavailable { resetIndex() }
            storageFailed = false
            var remaining = 0
            for key in entries.keys {
                do { try FileManager.default.removeItem(at: old.appendingPathComponent(key)) } catch CocoaError
                    .fileNoSuchFile
                {} catch { remaining += 1 }
            }
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = scope
            scheduleExpiry()
            return remaining
        } catch {
            for file in copied { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }
    @discardableResult func resetLocation() throws -> Int {
        guard helperShellLocationLeases.isEmpty else { throw Failure.unsafeDirectory }
        if (try? currentDirectory()) == nil {
            directory = Self.defaultDirectory
            unresolvedRoot = nil
            resetIndex()
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = nil
            if persistentPolicy { UserDefaults.standard.removeObject(forKey: StorageCachePolicy.bookmarkKey) }
            try maintain()
            return 0
        } else {
            return try relocate(to: Self.defaultDirectory)
        }
    }
    static func isSystemDirectoryAlias(path: String, destination: String) -> Bool {
        let aliases = ["/var": "/private/var", "/tmp": "/private/tmp", "/etc": "/private/etc"]
        guard let expected = aliases[path] else { return false }
        return destination == expected || destination == String(expected.dropFirst())
    }
    private static func parents(_ url: URL) throws -> [String] {
        guard url.isFileURL else { throw Failure.unsafeDirectory }
        var part = url.standardizedFileURL
        var paths = [String]()
        while part.path != "/" {
            paths.append(part.path)
            part.deleteLastPathComponent()
        }
        return paths
    }
    private static func verifyPath(_ paths: [String]) throws {
        for path in paths {
            var info = stat()
            if lstat(path, &info) == 0 {
                if info.st_mode & S_IFMT == S_IFLNK {
                    let destination = try FileManager.default.destinationOfSymbolicLink(atPath: path)
                    guard isSystemDirectoryAlias(path: path, destination: destination) else {
                        throw Failure.unsafeDirectory
                    }
                } else {
                    guard info.st_mode & S_IFMT == S_IFDIR else { throw Failure.unsafeDirectory }
                }
            } else if errno != ENOENT {
                throw Failure.unsafeDirectory
            }
        }
    }

    func read(device: String, namespace: String, id: String, revision: String) -> Data? {
        read(device: device, namespace: namespace, id: id, matching: revision)
    }

    func lastIcon(device: String, id: String) -> Data? {
        read(device: device, namespace: "icon", id: id, matching: nil)
    }

    private func read(device: String, namespace: String, id: String, matching revision: String?) -> Data? {
        guard !blocked.contains(device) else { return nil }
        do {
            try reconcile()
            try verifyDirectory()
            try trim()
            guard
                let revision = revision
                    ?? entries[location(device: device, namespace: namespace, id: id).lastPathComponent]?.revision
            else { return nil }
            let data = try readChecked(device: device, namespace: namespace, id: id, revision: revision)
            if data != nil {
                scheduleExpiry()
                storageFailed = false
            }
            return data
        } catch {
            storageFailed = true
            return nil
        }
    }

    func has(device: String, namespace: String, id: String, revision: String) -> Bool {
        guard !blocked.contains(device), (try? reconcile()) != nil else { return false }
        let file = location(device: device, namespace: namespace, id: id)
        let key = file.lastPathComponent
        guard entries[key]?.revision == revision, (try? ReceivedFileMetadata.read(file)) != nil else { return false }
        try? touch(key, at: now())
        return true
    }

    func readBatch(device: String, namespace: String, items: [(id: String, revision: String)]) -> [String: Data] {
        guard !items.isEmpty, !blocked.contains(device) else { return [:] }
        do {
            try reconcile()
            try verifyDirectory()
            try trim()
        } catch {
            storageFailed = true
            return [:]
        }
        var found: [String: Data] = [:]
        var failed = false
        for item in items {
            do {
                found[item.id] = try readChecked(
                    device: device, namespace: namespace, id: item.id, revision: item.revision)
            } catch { failed = true }
        }
        if failed || !found.isEmpty { storageFailed = failed }
        if !found.isEmpty { scheduleExpiry() }
        return found
    }

    private func readChecked(device: String, namespace: String, id: String, revision: String) throws -> Data? {
        let file = location(device: device, namespace: namespace, id: id)
        let key = file.lastPathComponent
        guard entries[key] != nil, let stamp = try ReceivedFileMetadata.read(file) else { return nil }
        let record: Record
        if let hit = warm.object(forKey: key as NSString), hit.stamp == stamp {
            record = hit.record
        } else {
            guard let decoded = try decode(file), try ReceivedFileMetadata.read(file) == stamp else { return nil }
            record = decoded
            warm.setObject(Hit(stamp, record), forKey: key as NSString)
        }
        guard record.device == device, record.namespace == namespace, record.id == id, record.revision == revision
        else { return nil }
        try touch(key, at: now())
        return record.data
    }
    func write(_ data: Data, device: String, namespace: String, id: String, revision: String) throws {
        guard !blocked.contains(device) else { throw Failure.removedDevice }
        guard !device.isEmpty, !id.isEmpty, !data.isEmpty, data.count <= 32_768 else { return }
        do {
            try reconcile()
            try verifyDirectory()
            let file = location(device: device, namespace: namespace, id: id)
            let key = file.lastPathComponent
            let stamp: ReceivedFileMetadata?
            do { stamp = try ReceivedFileMetadata.read(file) } catch BulkTransferError.sourceChanged {
                throw Failure.unsafeDirectory
            }
            if let stamp, let entry = entries[key], entry.revision == revision, entry.stamp == stamp {
                let hit = warm.object(forKey: key as NSString)
                let same = hit?.stamp == stamp ? hit?.record.data == data : entry.digest == Self.digest(data)
                if same {
                    try touch(key, at: now(), persist: false)
                    scheduleExpiry()
                    storageFailed = false
                    return
                }
            }
            let record = Record(device: device, namespace: namespace, id: id, revision: revision, data: data)
            let encoded = try JSONEncoder().encode(record)
            guard encoded.count <= 100_000, encoded.count <= budget else { return }
            try encoded.write(to: file, options: .atomic)
            let date = now()
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600, .modificationDate: date], ofItemAtPath: file.path)
            let written = try ReceivedFileMetadata.read(file)
            bytes -= entries[key]?.size ?? 0
            unlink(key)
            if let written { warm.setObject(Hit(written, record), forKey: key as NSString) }
            entries[key] = Entry(
                device: device, size: encoded.count, used: date, persistedUse: date, digest: Self.digest(data),
                revision: revision, stamp: written)
            bytes += encoded.count
            appendNewest(key)
            try trim()
            scheduleExpiry()
            storageFailed = false
        } catch {
            storageFailed = true
            throw error
        }
    }
    func quiesce(device: String) { blocked.insert(device) }
    func resume(device: String) { blocked.remove(device) }
    @discardableResult func remove(device: String) throws -> Int {
        try reconcile()
        try verifyDirectory()
        let keys = entries.keys.filter { entries[$0]?.device == device }
        for key in keys { try erase(key) }
        scheduleExpiry()
        return keys.count
    }
    func invalidate(device: String, namespace: String, id: String) throws {
        try reconcile()
        try verifyDirectory()
        try erase(location(device: device, namespace: namespace, id: id).lastPathComponent)
    }
    func clear() throws {
        try verifyDirectory()
        let owned = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { Self.ownsFilename($0) }
        for file in owned {
            let value = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard value.isRegularFile == true, value.isSymbolicLink != true else { throw Failure.unsafeDirectory }
        }
        for file in owned { try FileManager.default.removeItem(at: file) }
        resetIndex()
        storageFailed = false
        expiryTask?.cancel()
        expiryTask = nil
    }
    private static func ownsFilename(_ file: URL) -> Bool {
        let stem = file.deletingPathExtension().lastPathComponent
        return file.pathExtension == "relaypreview" && stem.utf8.count == 64
            && stem.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func maintain() throws {
        do {
            try reconcile()
            try verifyDirectory()
            try trim()
            scheduleExpiry()
            storageFailed = false
        } catch {
            storageFailed = true
            throw error
        }
    }
    var count: Int { entries.count }
    var byteCount: Int { bytes }
    private func verifyDirectory() throws {
        let directory = try currentDirectory()
        let paths = try directoryPaths ?? Self.parents(directory)
        try Self.verifyPath(paths)
        directoryPaths = paths
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            guard errno == ENOENT else { throw Failure.unsafeDirectory }
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard lstat(directory.path, &info) == 0 else { throw Failure.unsafeDirectory }
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw Failure.unsafeDirectory }
    }
    private func reconcile() throws {
        guard !loaded else { return }
        try verifyDirectory()
        resetIndex()
        reconciliationCount += 1
        for file in try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) where Self.ownsFilename(file)
        {
            let safe = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard safe.isSymbolicLink != true, safe.isRegularFile == true else { throw Failure.unsafeDirectory }
            guard let record = autoreleasepool(invoking: { try? decode(file) }),
                location(device: record.device, namespace: record.namespace, id: record.id).lastPathComponent
                    == file.lastPathComponent
            else {
                continue
            }
            let v = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let size = v.fileSize ?? 0
            entries[file.lastPathComponent] = Entry(
                device: record.device, size: size, used: v.contentModificationDate ?? .distantPast,
                persistedUse: v.contentModificationDate ?? .distantPast, digest: Self.digest(record.data),
                revision: record.revision, stamp: try ReceivedFileMetadata.read(file))
            bytes += size
        }
        for key in entries.keys.sorted(by: { entries[$0]!.used < entries[$1]!.used }) { appendNewest(key) }
        try trim()
        loaded = true
        scheduleExpiry()
    }
    private func decode(_ file: URL) throws -> Record? {
        let v = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? Int.max) <= 100_000 else { return nil }
        guard let r = try? JSONDecoder().decode(Record.self, from: Data(contentsOf: file)),
            !r.data.isEmpty, r.data.count <= 32_768
        else { return nil }
        return r
    }
    private func trim() throws {
        let date = now()
        if lastClock == nil || date < lastClock! {
            for key in entries.keys.filter({ entries[$0]!.used > date }) { try erase(key) }
        }
        lastClock = date
        while let key = oldest, let entry = entries[key] {
            guard
                (automaticCleanup && date.timeIntervalSince(entry.used) >= idleLifetime) || entries.count > maximumFiles
                    || bytes > budget
            else { break }
            try erase(key)
        }
    }
    private func erase(_ key: String) throws {
        let file = directory.appendingPathComponent(key)
        if FileManager.default.fileExists(atPath: file.path) {
            let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true else { throw Failure.unsafeDirectory }
        }
        do { try FileManager.default.removeItem(at: file) } catch let error as CocoaError
            where error.code == .fileNoSuchFile
        {}
        unlink(key)
        warm.removeObject(forKey: key as NSString)
        bytes -= entries.removeValue(forKey: key)?.size ?? 0
    }
    private func resetIndex() {
        oldest = nil
        newest = nil
        entries = [:]
        bytes = 0
        loaded = false
        warm.removeAllObjects()
    }
    private func unlink(_ key: String) {
        guard let entry = entries[key] else { return }
        if let older = entry.older { entries[older]?.newer = entry.newer } else { oldest = entry.newer }
        if let newer = entry.newer { entries[newer]?.older = entry.older } else { newest = entry.older }
    }
    private func appendNewest(_ key: String) {
        if let newest { entries[newest]?.newer = key } else { oldest = key }
        entries[key]?.older = newest
        entries[key]?.newer = nil
        newest = key
    }
    private func scheduleExpiry() {
        guard expiryTask == nil, automaticCleanup else { return }
        guard let first = oldest, let date = entries[first]?.used else { return }
        let delay = max(0.01, date.addingTimeInterval(idleLifetime).timeIntervalSince(now()))
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
                try await self?.expiryFired()
            } catch is CancellationError {} catch { await self?.markStorageFailure() }
        }
    }
    private func expiryFired() throws {
        expiryTask = nil
        try maintain()
    }
    private static func digest(_ data: Data) -> String { V2Bytes.hex(Data(SHA256.hash(data: data))) }
    private func touch(_ key: String, at date: Date, persist: Bool = true) throws {
        guard let entry = entries[key] else { return }
        if persist && (date.timeIntervalSince(entry.persistedUse) >= 60 || date < entry.persistedUse) {
            let path = directory.appendingPathComponent(key)
            let unchanged = try ReceivedFileMetadata.read(path) == entry.stamp
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path.path)
            entries[key]?.persistedUse = date
            if unchanged { entries[key]?.stamp = try ReceivedFileMetadata.read(path) }
        }
        entries[key]?.used = date
        if key != newest {
            unlink(key)
            appendNewest(key)
        }
    }
    private func markStorageFailure() { storageFailed = true }
    private func location(device: String, namespace: String, id: String) -> URL {
        let hash = V2Bytes.hex(Data(SHA256.hash(data: Data((device + "\n" + namespace + "\n" + id).utf8))))
        return directory.appendingPathComponent(hash).appendingPathExtension("relaypreview")
    }
}

enum PreviewCacheBookmark {
    static func open(_ bookmark: Data) -> URL? {
        resolve(
            bookmark,
            resolve: { data in
                var stale = false
                let root = try URL(
                    resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    bookmarkDataIsStale: &stale)
                return (root, stale)
            }, access: { $0.startAccessingSecurityScopedResource() },
            renew: { try $0.bookmarkData(options: .withSecurityScope) },
            save: { UserDefaults.standard.set($0, forKey: StorageCachePolicy.bookmarkKey) },
            release: { $0.stopAccessingSecurityScopedResource() })
    }

    static func resolve(
        _ data: Data, resolve: (Data) throws -> (URL, Bool),
        access: (URL) -> Bool, renew: (URL) throws -> Data, save: (Data) -> Void,
        release: (URL) -> Void
    ) -> URL? {
        guard let (url, stale) = try? resolve(data), access(url) else { return nil }
        if stale {
            do { save(try renew(url)) } catch {
                release(url)
                return nil
            }
        }
        return url
    }
}
