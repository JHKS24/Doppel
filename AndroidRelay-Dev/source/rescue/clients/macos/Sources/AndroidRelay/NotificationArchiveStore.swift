import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

enum NotificationArchiveDeliveryState: String, Codable, Sendable { case unknown, delivered, permissionUnavailable, notRepeated, unavailable, notSubmitted }

struct ArchivedPhoneNotification: Codable, Equatable, Identifiable, Sendable {
  let deviceID: String
  let sourceProfileID: String
  let archiveEpoch: String
  let item: NotificationRetentionPage.Item
  var nativeDeliveryHash: String? = nil
  var nativeDeliveryState: NotificationArchiveDeliveryState? = nil
  var id: String { deviceID + "/" + sourceProfileID + "/" + archiveEpoch + "/" + item.retainedID }
  fileprivate var decodedSnapshot: AndroidNotificationSnapshot? = nil
  init(deviceID: String, sourceProfileID: String, archiveEpoch: String, item: NotificationRetentionPage.Item,
       nativeDeliveryHash: String? = nil, nativeDeliveryState: NotificationArchiveDeliveryState? = nil) {
    self.deviceID = deviceID; self.sourceProfileID = sourceProfileID; self.archiveEpoch = archiveEpoch
    self.item = item; self.nativeDeliveryHash = nativeDeliveryHash; self.nativeDeliveryState = nativeDeliveryState
  }
  private enum CodingKeys: String, CodingKey {
    case deviceID, sourceProfileID, archiveEpoch, item, nativeDeliveryHash, nativeDeliveryState
  }
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.deviceID == rhs.deviceID && lhs.sourceProfileID == rhs.sourceProfileID && lhs.archiveEpoch == rhs.archiveEpoch &&
      lhs.item == rhs.item && lhs.nativeDeliveryHash == rhs.nativeDeliveryHash && lhs.nativeDeliveryState == rhs.nativeDeliveryState
  }
  func snapshot() throws -> AndroidNotificationSnapshot { if let decodedSnapshot { return decodedSnapshot }; return try item.snapshot() }
}

actor NotificationArchiveStore {
  private struct DisplayGrant: Codable { let deviceID: String }
  struct PolicyIntent: Codable, Equatable, Sendable {
    let deviceID: String
    let sourceProfileID: String
    let packageName: String
    let mode: String
    let expectedRevision: String
    let activationID: String
    let requestID: String
    var confirmedRevision: String?
  }
  static let defaultURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("\(RelayIdentity.current.storageName)/Notification Archive/v1", isDirectory: true)
  private let directory: URL
  private let access: DeviceStoreAccess
  private let keyProvider: @Sendable () throws -> SymmetricKey
  private let flush: @Sendable (Int32) throws -> Void
  private var cachedKey: SymmetricKey?
  private let maximumBytes: Int
  private let maximumRecords: Int
  private let header = Data("ARNOTIFY1\n".utf8)
  init(directory: URL = defaultURL, maximumBytes: Int = 64 * 1024 * 1024, maximumRecords: Int = 10_000,
    key: @escaping @Sendable () throws -> SymmetricKey = { try RelayConfigurationKeychain().historyEncryptionKey() },
    flush: @escaping @Sendable (Int32) throws -> Void = { guard fsync($0) == 0 else { throw CocoaError(.fileWriteUnknown) } }) {
    self.directory = directory.resolvingSymlinksInPath().standardizedFileURL; self.keyProvider = key; self.flush = flush
    self.access = DeviceStoreAccess(root: self.directory)
    self.maximumBytes = maximumBytes; self.maximumRecords = maximumRecords
  }
  private func key() throws -> SymmetricKey {
    if let cachedKey { return cachedKey }
    let k = try keyProvider(); cachedKey = k; return k
  }
  private func file(_ identity: String, suffix: String) -> URL {
    directory.appendingPathComponent(NotificationRetentionContract.hash(identity) + suffix)
  }
  func put(_ incoming: ArchivedPhoneNotification) throws {
    var row = incoming
    let snapshot = try row.item.snapshot()
    guard snapshot.sourceProfileID == row.sourceProfileID, snapshot.sourceIsCurrentProfile == true,
      NotificationRetentionContract.uuid(row.archiveEpoch), !row.deviceID.isEmpty else { throw V2Error.invalid }
    let url = file(row.id, suffix: ".row")
    if let old: ArchivedPhoneNotification = try read(url) {
      guard old.id == row.id, old.item.recordRevision == row.item.recordRevision,
        old.item.sequence == row.item.sequence, old.item.logicalRevision == row.item.logicalRevision else { throw V2Error.sourceChanged }
      row.nativeDeliveryHash = old.nativeDeliveryHash; row.nativeDeliveryState = old.nativeDeliveryState
      if old == row { return }
    }
    try access.write(row.deviceID) { try write(row, to: url) }
  }
  func rows(device: String, profile: String? = nil) throws -> [ArchivedPhoneNotification] {
    let urls = try files()
    var rows: [ArchivedPhoneNotification] = []
    var damaged: Error?
    for url in urls where url.pathExtension == "row" {
      do {
      guard var row: ArchivedPhoneNotification = try read(url) else { throw V2Error.invalid }
      row.decodedSnapshot = try row.item.snapshot()
      guard file(row.id, suffix: ".row").standardizedFileURL.path == url.standardizedFileURL.path else { throw V2Error.invalid }
      if row.deviceID == device && (profile == nil || row.sourceProfileID == profile) { rows.append(row) }
      } catch { damaged = error }
    }
    if rows.isEmpty, let damaged { throw damaged }
    return rows.sorted { $0.item.retainedAtMs > $1.item.retainedAtMs }
  }
  func setDisplayPermission(device: String, allowed: Bool) throws {
    guard !device.isEmpty else { throw V2Error.invalid }
    let url = file(device, suffix: ".access")
    try access.write(device) {
      if allowed { try write(DisplayGrant(deviceID: device), to: url) }
      else if unlink(url.path) == 0 { try syncDirectory() }
      else if errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
    }
  }
  func permitsOfflineDisplay(device: String) throws -> Bool {
    guard let grant: DisplayGrant = try read(file(device, suffix: ".access")) else { return false }
    guard grant.deviceID == device else { throw V2Error.invalid }
    return true
  }
  func intent(device: String, profile: String, package: String) throws -> PolicyIntent? {
    let result: PolicyIntent? = try read(file(device + "\0" + profile + "\0" + package, suffix: ".policy"))
    guard result == nil || (result?.deviceID == device && result?.sourceProfileID == profile && result?.packageName == package) else { throw V2Error.invalid }
    return result
  }
  func hasForeignIntent(device: String, profile: String, package: String) throws -> Bool {
    for url in try files() where url.pathExtension == "policy" {
      guard let saved: PolicyIntent = try read(url),
        file(saved.deviceID + "\0" + saved.sourceProfileID + "\0" + saved.packageName, suffix: ".policy").standardizedFileURL.path == url.standardizedFileURL.path else { throw V2Error.invalid }
      if saved.packageName == package && (saved.deviceID != device || saved.sourceProfileID != profile) { return true }
    }
    return false
  }
  func putIntent(_ intent: PolicyIntent) throws {
    guard AndroidPackageName.isValid(intent.packageName), !intent.deviceID.isEmpty, !intent.sourceProfileID.isEmpty,
      ["macOnly", "both", "phoneOnly"].contains(intent.mode), NotificationRetentionContract.uuid(intent.activationID),
      NotificationRetentionContract.uuid(intent.requestID), NotificationRetentionContract.decimal(intent.expectedRevision),
      intent.confirmedRevision.map(NotificationRetentionContract.decimal) ?? true else { throw V2Error.invalid }
    try access.write(intent.deviceID) {
      try write(intent, to: file(intent.deviceID + "\0" + intent.sourceProfileID + "\0" + intent.packageName, suffix: ".policy"))
    }
  }
  func prepareNativeDelivery(_ row: ArchivedPhoneNotification) throws -> (previousHash: String?, first: Bool)? {
    let url = file(row.id, suffix: ".row")
    guard var saved: ArchivedPhoneNotification = try read(url),
      saved.item.contentSHA256 == row.item.contentSHA256 else { throw V2Error.sourceChanged }
    let wasNotSubmitted = saved.nativeDeliveryState == .notSubmitted || saved.nativeDeliveryState == .permissionUnavailable
    guard saved.nativeDeliveryHash != row.item.contentSHA256 || wasNotSubmitted else { return nil }
    let previous = wasNotSubmitted ? nil : saved.nativeDeliveryHash
    saved.nativeDeliveryHash = row.item.contentSHA256; saved.nativeDeliveryState = .unknown
    try access.write(row.deviceID) { try write(saved, to: url) }
    return (previous, previous == nil && !row.item.acknowledged)
  }
  func completeNativeDelivery(_ row: ArchivedPhoneNotification, state: NotificationArchiveDeliveryState) throws {
    let url = file(row.id, suffix: ".row")
    guard var saved: ArchivedPhoneNotification = try read(url),
      saved.nativeDeliveryHash == row.item.contentSHA256 else { throw V2Error.sourceChanged }
    saved.nativeDeliveryState = state
    try access.write(row.deviceID) { try write(saved, to: url) }
  }
  func quiesce(device: String) async throws {
    guard !device.isEmpty else { throw V2Error.invalid }
    try await access.fenceAndDrain(device)
  }
  func resumeAfterPairing(device: String) throws { try access.resumeAfterPairing(device) }

  func remove(device: String) throws -> Int {
    guard !device.isEmpty else { throw V2Error.invalid }
    return try access.locked {
      _ = try directoryStamp()
      var owned: [URL] = []
      for url in try files(includeUncommitted: true) {
        let owner: String, expected: URL
        switch url.pathExtension {
        case "tmp":
          owned.append(url); continue
        case "row":
          guard let row: ArchivedPhoneNotification = try read(url) else { throw V2Error.invalid }
          owner = row.deviceID; expected = file(row.id, suffix: ".row")
        case "access":
          guard let grant: DisplayGrant = try read(url) else { throw V2Error.invalid }
          owner = grant.deviceID; expected = file(owner, suffix: ".access")
        case "policy":
          guard let intent: PolicyIntent = try read(url) else { throw V2Error.invalid }
          owner = intent.deviceID
          expected = file(owner + "\0" + intent.sourceProfileID + "\0" + intent.packageName, suffix: ".policy")
        default: throw V2Error.invalid
        }
        guard !owner.isEmpty, expected.standardizedFileURL.path == url.standardizedFileURL.path else { throw V2Error.invalid }
        if owner == device { owned.append(url) }
      }
      defer { accounting = nil }
      var removed = 0
      for url in owned {
        if unlink(url.path) == 0 { removed += 1 }
        else if errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
      }
      if FileManager.default.fileExists(atPath: directory.path) { try syncDirectory() }
      return removed
    }
  }
  func delete(_ row: ArchivedPhoneNotification) throws {
    let url = file(row.id, suffix: ".row")
    guard let stored: ArchivedPhoneNotification = try read(url) else { return }
    guard stored.id == row.id, stored.item == row.item else { throw V2Error.sourceChanged }
    guard unlink(url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    try syncDirectory()
  }
  private func files(includeUncommitted: Bool = false) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    let result = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
      .filter {
        $0.pathExtension == "row" || $0.pathExtension == "policy" || $0.pathExtension == "access" ||
          (includeUncommitted && $0.pathExtension == "tmp")
      }
    guard result.filter({ $0.pathExtension == "row" }).count <= maximumRecords,
      result.filter({ $0.pathExtension == "policy" }).count <= 1024,
      result.filter({ $0.pathExtension == "access" }).count <= 1024 else { throw V2Error.size }
    return result
  }
  private func read<T: Decodable>(_ url: URL) throws -> T? {
    let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 { if errno == ENOENT { return nil }; throw CocoaError(.fileReadUnknown) }
    defer { close(fd) }
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
      metadata.st_size > 0, metadata.st_size <= 256 * 1024 else { throw V2Error.size }
    var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let n = Darwin.read(fd, &buffer, buffer.count)
      if n < 0 && errno == EINTR { continue }
      guard n >= 0 else { throw CocoaError(.fileReadUnknown) }
      if n == 0 { break }
      guard data.count + n <= 256 * 1024 else { throw V2Error.size }
      data.append(contentsOf: buffer.prefix(n))
    }
    guard data.starts(with: header) else { throw V2Error.invalid }
    let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data.dropFirst(header.count)), using: key(),
      authenticating: header + Data(url.lastPathComponent.utf8))
    return try JSONDecoder().decode(T.self, from: plain)
  }
  private(set) var accountingReconciliations = 0
  private struct Accounting {
    var sizes: [String: Int]
    var totalBytes: Int
    var metadataBytes: Int
    var counts: [String: Int]
    var stamp: String
  }
  private var accounting: Accounting?
  private func directoryStamp() throws -> String {
    var value = stat()
    guard lstat(directory.path, &value) == 0 else {
      if errno == ENOENT { return "missing" }
      throw CocoaError(.fileReadUnknown)
    }
    guard value.st_mode & S_IFMT == S_IFDIR, value.st_uid == getuid(), value.st_mode & 0o077 == 0 else { throw V2Error.invalid }
    return "\(value.st_dev):\(value.st_ino):\(value.st_mtimespec.tv_sec):\(value.st_mtimespec.tv_nsec):\(value.st_ctimespec.tv_sec):\(value.st_ctimespec.tv_nsec)"
  }
  private func currentAccounting() throws -> Accounting {
    let stamp = try directoryStamp()
    if let accounting, accounting.stamp == stamp { return accounting }
    accountingReconciliations += 1
    var sizes: [String: Int] = [:]
    var totalBytes = 0, metadataBytes = 0, counts: [String: Int] = [:]
    for file in try files() {
      var metadata = stat()
      guard lstat(file.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
        metadata.st_size >= 0, metadata.st_size <= maximumBytes else { throw V2Error.size }
      sizes[file.lastPathComponent] = Int(metadata.st_size)
      if file.pathExtension == "row" { totalBytes += Int(metadata.st_size) }
      else { metadataBytes += Int(metadata.st_size) }
      counts[file.pathExtension, default: 0] += 1
    }
    let value = Accounting(sizes: sizes, totalBytes: totalBytes, metadataBytes: metadataBytes, counts: counts, stamp: stamp)
    accounting = value
    return value
  }
  private func write<T: Encodable>(_ value: T, to url: URL) throws {
    var budget = try currentAccounting()
    let previousSize = budget.sizes[url.lastPathComponent]
    let isHistory = url.pathExtension == "row"
    let total = (isHistory ? budget.totalBytes : budget.metadataBytes) - (previousSize ?? 0)
    if previousSize == nil {
      let count = budget.counts[url.pathExtension, default: 0]
      guard count < (url.pathExtension == "row" ? maximumRecords : 1024) else { throw V2Error.size }
    }
    var committed = false
    defer { if !committed { accounting = nil } }
    let plain = try JSONEncoder().encode(value)
    let data = header + (try AES.GCM.seal(plain, using: key(),
      authenticating: header + Data(url.lastPathComponent.utf8)).combined!)
    guard data.count <= 256 * 1024, total + data.count <= maximumBytes else { throw V2Error.size }
    try prepareDirectory()
    accounting = nil
    let temp = directory.appendingPathComponent(UUID().uuidString + ".tmp")
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { close(fd); try? FileManager.default.removeItem(at: temp) }
    try data.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw CocoaError(.fileWriteUnknown) }; offset += n
      }
    }
    try flush(fd)
    guard rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    try syncDirectory()
    budget.sizes[url.lastPathComponent] = data.count
    if isHistory { budget.totalBytes = total + data.count }
    else { budget.metadataBytes = total + data.count }
    if previousSize == nil { budget.counts[url.pathExtension, default: 0] += 1 }
    budget.stamp = try directoryStamp()
    accounting = budget; committed = true
  }
  private func prepareDirectory() throws {
    var missing: [URL] = [], cursor = directory
    while !FileManager.default.fileExists(atPath: cursor.path) {
      missing.append(cursor)
      let parent = cursor.deletingLastPathComponent()
      guard parent.path != cursor.path else { throw CocoaError(.fileWriteUnknown) }
      cursor = parent
    }
    for child in missing.reversed() {
      try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      try syncDirectory(child.deletingLastPathComponent())
    }
  }
  private func syncDirectory() throws { try syncDirectory(directory) }
  private func syncDirectory(_ directory: URL) throws {
    let fd = open(directory.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { close(fd) }; try flush(fd)
  }
}
