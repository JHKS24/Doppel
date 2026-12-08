import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

enum ContentDownloadExecution {
  @TaskLocal static var userInitiated = false
}

enum ContentDownloadPolicy {
  enum Decision: Equatable { case allowed, disabled, disconnected, cellular, metered, unknown }
  static func decision(policy: ProductPolicy, connected: Bool, internet: Bool,
    phoneNetwork: ProductNetworkKind?, phoneMetered: Bool?, macExpensive: Bool) -> Decision {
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
struct OfflineContentSnapshot: Codable, Equatable, Sendable {
  var version = 1
  var phone = OfflinePhoneContent()
  var recent: [String: OfflineRecentContent] = [:]
  var updatedAt: Date = Date()
}

actor OfflineContentStore {
  let root: URL
  private let keyProvider: @Sendable () throws -> SymmetricKey
  private var cachedKey: SymmetricKey?
  private let write: @Sendable (Data, URL) throws -> Void
  private let now: @Sendable () -> Date
  private struct Fingerprint: Equatable {
    let size: Int64, inode: UInt64, device: Int32
    let modifiedSeconds: Int, modifiedNanoseconds: Int, changedSeconds: Int, changedNanoseconds: Int
  }
  private struct Memory { let device: String; let stamp: Fingerprint; let snapshot: OfflineContentSnapshot; let bytes: Int }
  private var memory: Memory?
  var memoryCacheBytes: Int { memory?.bytes ?? 0 }
  var memoryCacheDevice: String? { memory?.device }
  private(set) var authenticatedReadCount = 0
  private var blocked = Set<String>()
  static let maximumBytes = 48 * 1024 * 1024
  init(root: URL, key: @escaping @Sendable () throws -> SymmetricKey,
    now: @escaping @Sendable () -> Date = { Date() },
    write: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
    self.root = root; keyProvider = key; self.now = now; self.write = write
  }
  static func production() -> OfflineContentStore {
    OfflineContentStore(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("\(RelayIdentity.current.storageName)/Offline Content", isDirectory: true),
      key: { try RelayConfigurationKeychain().historyEncryptionKey() })
  }
  private func key() throws -> SymmetricKey {
    if let cachedKey { return cachedKey }; let next = try keyProvider(); cachedKey = next; return next
  }
  private func url(_ device: String) -> URL {
    let name = SHA256.hash(data: Data(device.utf8)).map { String(format: "%02x", $0) }.joined()
    return root.appendingPathComponent(name + ".sealed")
  }
  private func aad(_ device: String) -> Data { Data(("AndroidRelay.OfflineContent.v1\0" + device).utf8) }
  private func fingerprint(_ path: URL) throws -> Fingerprint? {
    var info = stat()
    guard lstat(path.path, &info) == 0 else { if errno == ENOENT { return nil }; throw ProductError.invalidFile }
    guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else { throw ProductError.invalidFile }
    guard info.st_size <= Self.maximumBytes else { throw ProductError.remote("size") }
    return .init(size: info.st_size, inode: info.st_ino, device: info.st_dev,
      modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec,
      changedSeconds: info.st_ctimespec.tv_sec, changedNanoseconds: info.st_ctimespec.tv_nsec)
  }
  private func remember(device: String, snapshot: OfflineContentSnapshot, stamp: Fingerprint, bytes: Int) {
    memory = bytes <= 4 * 1024 * 1024 ? .init(device: device, stamp: stamp, snapshot: snapshot, bytes: bytes) : nil
  }
  func load(device: String) throws -> OfflineContentSnapshot? {
    if memory?.device != device { memory = nil }
    guard !blocked.contains(device) else { memory = nil; return nil }
    let path = url(device)
    let stamp: Fingerprint
    do { guard let next = try fingerprint(path) else { memory = nil; return nil }; stamp = next }
    catch { memory = nil; throw error }
    if let memory, memory.device == device, memory.stamp == stamp { return memory.snapshot }
    memory = nil
    let bytes = try Data(contentsOf: path)
    let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key(), authenticating: aad(device))
    authenticatedReadCount += 1
    let snapshot = try JSONDecoder().decode(OfflineContentSnapshot.self, from: plain)
    guard snapshot.version == 1, try fingerprint(path) == stamp else { throw ProductError.invalidFile }
    remember(device: device, snapshot: snapshot, stamp: stamp, bytes: plain.count)
    return snapshot
  }
  func merge(device: String, phone: OfflinePhoneContent? = nil, recent: [String: OfflineRecentContent]? = nil) throws -> Date? {
    if memory?.device != device { memory = nil }
    guard !blocked.contains(device) else { return nil }
    let previous = try load(device: device)
    var snapshot = previous ?? OfflineContentSnapshot()
    if let phone {
      if let threads = phone.threads {
        snapshot.phone.threads = threads
        let ids = Set(threads.map(\.id))
        snapshot.phone.histories = snapshot.phone.histories.filter { ids.contains($0.key) }
      }
      if let calls = phone.calls { snapshot.phone.calls = calls }
      if let contacts = phone.contacts { snapshot.phone.contacts = contacts }
      if phone.historiesAreAuthoritative != false {
        snapshot.phone.histories = phone.histories
        snapshot.phone.historiesAreAuthoritative = true
      }
      if let threads = phone.threads {
        let ids = Set(threads.map(\.id)); snapshot.phone.histories = snapshot.phone.histories.filter { ids.contains($0.key) }
      }
    }
    if let recent { snapshot.recent = recent }
    if let previous, snapshot.phone == previous.phone, snapshot.recent == previous.recent { return previous.updatedAt }
    if previous == nil, snapshot.phone == OfflinePhoneContent(), snapshot.recent.isEmpty { return nil }
    snapshot.updatedAt = now()
    let data = try JSONEncoder().encode(snapshot)
    guard data.count <= Self.maximumBytes - 28 else { throw ProductError.remote("size") }
    let encrypted = try AES.GCM.seal(data, using: key(), authenticating: aad(device)).combined!
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    do {
      try write(encrypted, url(device))
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(device).path)
      guard let stamp = try fingerprint(url(device)) else { throw ProductError.invalidFile }
      remember(device: device, snapshot: snapshot, stamp: stamp, bytes: data.count)
    } catch { memory = nil; throw error }
    return snapshot.updatedAt
  }
  func remove(device: String) throws {
    blocked.insert(device)
    if memory?.device == device { memory = nil }
    let path = url(device)
    if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
  }
  func resume(device: String) { blocked.remove(device) }
  func clear() throws {
    memory = nil
    if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
  }
}
