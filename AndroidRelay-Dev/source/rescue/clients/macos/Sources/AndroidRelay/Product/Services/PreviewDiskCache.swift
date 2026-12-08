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
  enum Failure: Error { case unsafeDirectory, removedDevice }
  private var directory: URL
  private var budget: Int
  private let maximumFiles: Int
  private var idleLifetime: TimeInterval
  private let now: @Sendable () -> Date
  private var automaticCleanup = true
  private let persistentPolicy: Bool
  private var locationUnavailable = false
  private var scopedURL: URL?
  private var loaded = false
  private var blocked = Set<String>()
  private var entries: [String: Entry] = [:]
  private var order: [String] = []
  private var bytes = 0
  private var lastClock: Date?
  private var expiryTask: Task<Void, Never>?
  private nonisolated let helperShellLocationLeases = PreviewHelperShellLocationLeases()
  private(set) var reconciliationCount = 0
  private(set) var storageFailed = false
  private struct Entry { let device: String; let size: Int; var used: Date; var persistedUse: Date; var digest: String; let revision: String }
  private struct Record: Codable {
    let device: String
    let namespace: String
    let id: String
    let revision: String
    let data: Data
  }
  init(directory: URL? = nil, budget: Int? = nil,
       maximumFiles: Int = 4096, idleLifetime: TimeInterval? = nil,
       now: @escaping @Sendable () -> Date = { Date() }) {
    self.persistentPolicy = directory == nil && budget == nil && idleLifetime == nil
    self.directory = directory ?? Self.defaultDirectory
    self.budget = max(0, budget ?? 128 * 1_024 * 1_024); self.maximumFiles = max(0, maximumFiles)
    self.idleLifetime = max(0, idleLifetime ?? 7 * 24 * 60 * 60); self.now = now
    if persistentPolicy {
      let defaults = UserDefaults.standard
      self.budget = StorageCachePolicy.limit(defaults) * 1_024 * 1_024
      self.idleLifetime = Double(StorageCachePolicy.days(defaults)) * 86_400
      self.automaticCleanup = StorageCachePolicy.automatic(defaults)
      if let bookmark = defaults.data(forKey: StorageCachePolicy.bookmarkKey) {
        if let root = PreviewCacheBookmark.resolve(bookmark, resolve: { data in
          var stale = false
          let root = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale)
          return (root, stale)
        }, access: { $0.startAccessingSecurityScopedResource() },
          renew: { try $0.bookmarkData(options: .withSecurityScope) },
          save: { defaults.set($0, forKey: StorageCachePolicy.bookmarkKey) },
          release: { $0.stopAccessingSecurityScopedResource() }) {
          self.scopedURL = root; self.directory = root.appendingPathComponent("\(RelayIdentity.current.storageName) Cache", isDirectory: true)
        } else { self.locationUnavailable = true }
      }
    }
  }
  static var defaultDirectory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("\(RelayIdentity.current.storageName)/Preview Cache", isDirectory: true) }
  func currentDirectory() throws -> URL { guard !locationUnavailable else { throw Failure.unsafeDirectory }; return directory }
  func acquireHelperShellLocationLease(expected: URL) throws -> UUID {
    guard !locationUnavailable, directory.standardizedFileURL == expected.standardizedFileURL else { throw Failure.unsafeDirectory }
    return helperShellLocationLeases.acquire()
  }
  nonisolated func releaseHelperShellLocationLease(_ token: UUID) { helperShellLocationLeases.release(token) }
  func configure(limitMiB: Int, automaticCleanup: Bool, retentionDays: Int) throws {
    guard (16...16384).contains(limitMiB), [1,7,30,90].contains(retentionDays) else { throw Failure.unsafeDirectory }
    try reconcile(); try verifyDirectory()
    let old = (budget, self.automaticCleanup, idleLifetime)
    budget = limitMiB * 1_024 * 1_024; self.automaticCleanup = automaticCleanup; idleLifetime = Double(retentionDays) * 86_400
    do { try trim() } catch { (budget, self.automaticCleanup, idleLifetime) = old; throw error }
    expiryTask?.cancel(); expiryTask = nil; scheduleExpiry()
  }
  func relocate(to target: URL, scope: URL? = nil, bookmark: Data? = nil) throws {
    guard helperShellLocationLeases.isEmpty else { throw Failure.unsafeDirectory }
    let unavailable = locationUnavailable || (scopedURL.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false)
    if !unavailable { try reconcile(); try verifyDirectory() }
    try Self.verifyPath(target)
    if directory.standardizedFileURL == target.standardizedFileURL {
      if persistentPolicy {
        if let bookmark { UserDefaults.standard.set(bookmark, forKey: StorageCachePolicy.bookmarkKey) }
        else { UserDefaults.standard.removeObject(forKey: StorageCachePolicy.bookmarkKey) }
      }
      scopedURL?.stopAccessingSecurityScopedResource(); scopedURL = scope
      locationUnavailable = false; storageFailed = false
      if unavailable { entries = [:]; order = []; bytes = 0; loaded = false }
      return
    }
    let old = directory
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Self.verifyPath(target)
    guard try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil).allSatisfy({ $0.pathExtension != "relaypreview" }) else { throw Failure.unsafeDirectory }
    var copied: [URL] = []
    do {
      for key in unavailable ? [] : order {
        let source = old.appendingPathComponent(key), dest = target.appendingPathComponent(key)
        guard !FileManager.default.fileExists(atPath: dest.path), try decode(source) != nil else { throw Failure.unsafeDirectory }
        try FileManager.default.copyItem(at: source, to: dest); copied.append(dest)
        guard try Data(contentsOf: source) == Data(contentsOf: dest) else { throw Failure.unsafeDirectory }
      }
      if persistentPolicy {
        if let bookmark { UserDefaults.standard.set(bookmark, forKey: StorageCachePolicy.bookmarkKey) }
        else { UserDefaults.standard.removeObject(forKey: StorageCachePolicy.bookmarkKey) }
      }
      directory = target; locationUnavailable = false
      if unavailable { entries = [:]; order = []; bytes = 0; loaded = false }
      storageFailed = false
      scopedURL?.stopAccessingSecurityScopedResource(); scopedURL = scope
      for key in order { try? FileManager.default.removeItem(at: old.appendingPathComponent(key)) }
      scheduleExpiry()
    } catch { for file in copied { try? FileManager.default.removeItem(at: file) }; throw error }
  }
  func resetLocation() throws {
    guard helperShellLocationLeases.isEmpty else { throw Failure.unsafeDirectory }
    if locationUnavailable || (scopedURL != nil && !FileManager.default.fileExists(atPath: scopedURL!.path)) {
      directory = Self.defaultDirectory; locationUnavailable = false; entries = [:]; order = []; bytes = 0; loaded = false
      scopedURL?.stopAccessingSecurityScopedResource(); scopedURL = nil
      if persistentPolicy { UserDefaults.standard.removeObject(forKey: StorageCachePolicy.bookmarkKey) }
      try maintain()
    } else { try relocate(to: Self.defaultDirectory) }
  }
  static func isSystemDirectoryAlias(path: String, destination: String) -> Bool {
    let aliases = ["/var": "/private/var", "/tmp": "/private/tmp", "/etc": "/private/etc"]
    guard let expected = aliases[path] else { return false }
    return destination == expected || destination == String(expected.dropFirst())
  }
  private static func verifyPath(_ url: URL) throws {
    guard url.isFileURL else { throw Failure.unsafeDirectory }
    var part = url.standardizedFileURL
    while part.path != "/" {
      var info = stat()
      if lstat(part.path, &info) == 0 {
        if (info.st_mode & S_IFMT) == S_IFLNK {
          let destination = try FileManager.default.destinationOfSymbolicLink(atPath: part.path)
          guard Self.isSystemDirectoryAlias(path: part.path, destination: destination) else { throw Failure.unsafeDirectory }
        } else { guard (info.st_mode & S_IFMT) == S_IFDIR else { throw Failure.unsafeDirectory } }
      }
      else if errno != ENOENT { throw Failure.unsafeDirectory }
      part.deleteLastPathComponent()
    }
  }

  func read(device: String, namespace: String, id: String, revision: String) -> Data? {
    guard !blocked.contains(device) else { return nil }
    do {
      try reconcile(); try verifyDirectory(); try trim()
      let file = location(device: device, namespace: namespace, id: id)
      guard entries[file.lastPathComponent] != nil, let record = try decode(file),
        record.device == device, record.namespace == namespace, record.id == id, record.revision == revision else { return nil }
      let date = now()
      try touch(file.lastPathComponent, at: date)
      scheduleExpiry(); storageFailed = false
      return record.data
    } catch { storageFailed = true; return nil }
  }
  func write(_ data: Data, device: String, namespace: String, id: String, revision: String) throws {
    guard !blocked.contains(device) else { throw Failure.removedDevice }
    guard !device.isEmpty, !id.isEmpty, !data.isEmpty, data.count <= 32_768 else { return }
    do {
      try reconcile(); try verifyDirectory()
      let file = location(device: device, namespace: namespace, id: id), key = file.lastPathComponent
      let digest = Self.digest(data)
      if FileManager.default.fileExists(atPath: file.path) {
        let flags = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard flags.isRegularFile == true, flags.isSymbolicLink != true else { throw Failure.unsafeDirectory }
      }
      if let entry = entries[key], entry.digest == digest, entry.revision == revision,
        FileManager.default.fileExists(atPath: file.path) {
        try touch(key, at: now(), persist: false); scheduleExpiry(); storageFailed = false; return
      }
      let encoded = try JSONEncoder().encode(Record(device: device, namespace: namespace, id: id, revision: revision, data: data))
      guard encoded.count <= 100_000, encoded.count <= budget else { return }
      try encoded.write(to: file, options: .atomic)
      let date = now()
      try FileManager.default.setAttributes([.posixPermissions: 0o600, .modificationDate: date], ofItemAtPath: file.path)
      bytes -= entries[key]?.size ?? 0
      entries[key] = Entry(device: device, size: encoded.count, used: date, persistedUse: date, digest: digest, revision: revision); bytes += encoded.count
      order.removeAll { $0 == key }; order.append(key)
      try trim(); scheduleExpiry(); storageFailed = false
    } catch { storageFailed = true; throw error }
  }
  func quiesce(device: String) { blocked.insert(device) }
  func resume(device: String) { blocked.remove(device) }
  @discardableResult func remove(device: String) throws -> Int {
    try reconcile(); try verifyDirectory()
    let keys = order.filter { entries[$0]?.device == device }
    for key in keys { try erase(key) }
    scheduleExpiry(); return keys.count
  }
  func invalidate(device: String, namespace: String, id: String) throws {
    try reconcile(); try verifyDirectory()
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
    entries = [:]; order = []; bytes = 0; loaded = false; storageFailed = false
    expiryTask?.cancel(); expiryTask = nil
  }
  private static func ownsFilename(_ file: URL) -> Bool {
    let stem = file.deletingPathExtension().lastPathComponent
    return file.pathExtension == "relaypreview" && stem.utf8.count == 64 && stem.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  func maintain() throws {
    do { try reconcile(); try verifyDirectory(); try trim(); scheduleExpiry(); storageFailed = false }
    catch { storageFailed = true; throw error }
  }
  var count: Int { entries.count }
  var byteCount: Int { bytes }
  private func verifyDirectory() throws {
    guard !locationUnavailable else { throw Failure.unsafeDirectory }
    if let scopedURL, !FileManager.default.fileExists(atPath: scopedURL.path) { throw Failure.unsafeDirectory }
    try Self.verifyPath(directory)
    var info = stat()
    if lstat(directory.path, &info) != 0 {
      guard errno == ENOENT else { throw Failure.unsafeDirectory }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard lstat(directory.path, &info) == 0 else { throw Failure.unsafeDirectory }
    }
    guard (info.st_mode & S_IFMT) == S_IFDIR else { throw Failure.unsafeDirectory }
  }
  private func reconcile() throws {
    guard !loaded else { return }
    try verifyDirectory()
    entries = [:]; order = []; bytes = 0
    reconciliationCount += 1
    for file in try FileManager.default.contentsOfDirectory(at: directory,
      includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) where Self.ownsFilename(file) {
      let safe = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
      guard safe.isSymbolicLink != true, safe.isRegularFile == true else { throw Failure.unsafeDirectory }
      guard let record = try? decode(file), location(device: record.device, namespace: record.namespace, id: record.id).lastPathComponent == file.lastPathComponent else {
        continue
      }
      let v = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
      let size = v.fileSize ?? 0
      entries[file.lastPathComponent] = Entry(device: record.device, size: size, used: v.contentModificationDate ?? .distantPast, persistedUse: v.contentModificationDate ?? .distantPast, digest: Self.digest(record.data), revision: record.revision)
      bytes += size
    }
    order = entries.keys.sorted { entries[$0]!.used < entries[$1]!.used }
    try trim(); loaded = true; scheduleExpiry()
  }
  private func decode(_ file: URL) throws -> Record? {
    let v = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? Int.max) <= 100_000 else { return nil }
    guard let r = try? JSONDecoder().decode(Record.self, from: Data(contentsOf: file)),
      !r.data.isEmpty, r.data.count <= 32_768 else { return nil }
    return r
  }
  private func trim() throws {
    let date = now()
    if lastClock == nil || date < lastClock! {
      for key in order where entries[key]!.used > date { try erase(key) }
    }
    lastClock = date
    while let key = order.first, let entry = entries[key] {
      guard (automaticCleanup && date.timeIntervalSince(entry.used) >= idleLifetime) || entries.count > maximumFiles || bytes > budget else { break }
      try erase(key)
    }
  }
  private func erase(_ key: String) throws {
    let file = directory.appendingPathComponent(key)
    if FileManager.default.fileExists(atPath: file.path) {
      let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
      guard values.isSymbolicLink != true, values.isRegularFile == true else { throw Failure.unsafeDirectory }
    }
    do { try FileManager.default.removeItem(at: file) }
    catch let error as CocoaError where error.code == .fileNoSuchFile { }
    bytes -= entries.removeValue(forKey: key)?.size ?? 0; order.removeAll { $0 == key }
  }
  private func scheduleExpiry() {
    guard expiryTask == nil, automaticCleanup else { return }
    guard let first = order.first, let oldest = entries[first]?.used else { return }
    let delay = max(0.01, oldest.addingTimeInterval(idleLifetime).timeIntervalSince(now()))
    expiryTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)); try await self?.expiryFired() }
      catch is CancellationError { } catch { await self?.markStorageFailure() }
    }
  }
  private func expiryFired() throws { expiryTask = nil; try maintain() }
  private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
  private func touch(_ key: String, at date: Date, persist: Bool = true) throws {
    guard let entry = entries[key] else { return }
    if persist && (date.timeIntervalSince(entry.persistedUse) >= 60 || date < entry.persistedUse) {
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: directory.appendingPathComponent(key).path)
      entries[key]?.persistedUse = date
    }
    entries[key]?.used = date; order.removeAll { $0 == key }; order.append(key)
  }
  private func markStorageFailure() { storageFailed = true }
  private func location(device: String, namespace: String, id: String) -> URL {
    let hash = SHA256.hash(data: Data((device + "\n" + namespace + "\n" + id).utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appendingPathComponent(hash).appendingPathExtension("relaypreview")
  }
}

enum PreviewCacheBookmark {
  static func resolve(_ data: Data, resolve: (Data) throws -> (URL, Bool),
    access: (URL) -> Bool, renew: (URL) throws -> Data, save: (Data) -> Void,
    release: (URL) -> Void) -> URL? {
    guard let (url, stale) = try? resolve(data), access(url) else { return nil }
    if stale {
      do { save(try renew(url)) } catch { release(url); return nil }
    }
    return url
  }
}
