import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

enum NotificationArchiveDeliveryState: String, Codable, Sendable {
    case unknown, delivered, permissionUnavailable, notRepeated, unavailable, notSubmitted, withdrawn
}

struct ArchivedPhoneNotification: Codable, Equatable, Identifiable, Sendable {
    let deviceID: String
    let sourceProfileID: String
    let archiveEpoch: String
    let item: NotificationRetentionPage.Item
    var nativeDeliveryHash: String? = nil
    var nativeDeliveryState: NotificationArchiveDeliveryState? = nil
    var id: String { deviceID + "/" + sourceProfileID + "/" + archiveEpoch + "/" + item.retainedID }
    fileprivate var decodedSnapshot: AndroidNotificationSnapshot? = nil
    init(
        deviceID: String, sourceProfileID: String, archiveEpoch: String, item: NotificationRetentionPage.Item,
        nativeDeliveryHash: String? = nil, nativeDeliveryState: NotificationArchiveDeliveryState? = nil
    ) {
        self.deviceID = deviceID
        self.sourceProfileID = sourceProfileID
        self.archiveEpoch = archiveEpoch
        self.item = item
        self.nativeDeliveryHash = nativeDeliveryHash
        self.nativeDeliveryState = nativeDeliveryState
    }
    static func validated(_ page: NotificationRetentionPage, device: String, profile: String, epoch: String) throws
        -> [Self]
    {
        let snapshots = try page.validate(profile: profile, epoch: epoch)
        return zip(page.items, snapshots).map { item, snapshot in
            var row = Self(deviceID: device, sourceProfileID: profile, archiveEpoch: epoch, item: item)
            row.decodedSnapshot = snapshot
            return row
        }
    }
    typealias DeliveryPlan = (previousHash: String?, first: Bool)
    fileprivate mutating func reserveDelivery() -> DeliveryPlan? {
        guard nativeDeliveryState != nil || !item.acknowledged else { return nil }
        let withdrawn = nativeDeliveryState == .withdrawn
        let retry = withdrawn || nativeDeliveryState == .notSubmitted || nativeDeliveryState == .permissionUnavailable
        guard nativeDeliveryHash != item.contentSHA256 || retry else { return nil }
        let previous = retry ? nil : nativeDeliveryHash
        nativeDeliveryHash = item.contentSHA256
        nativeDeliveryState = .unknown
        return (previous, !withdrawn && previous == nil && !item.acknowledged)
    }
    var awaitsDelivery: Bool {
        var copy = self
        return copy.reserveDelivery() != nil
    }
    private enum CodingKeys: String, CodingKey {
        case deviceID, sourceProfileID, archiveEpoch, item, nativeDeliveryHash, nativeDeliveryState
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.deviceID == rhs.deviceID && lhs.sourceProfileID == rhs.sourceProfileID
            && lhs.archiveEpoch == rhs.archiveEpoch && lhs.item == rhs.item
            && lhs.nativeDeliveryHash == rhs.nativeDeliveryHash && lhs.nativeDeliveryState == rhs.nativeDeliveryState
    }
    func snapshot() throws -> AndroidNotificationSnapshot {
        if let decodedSnapshot { return decodedSnapshot }
        return try item.snapshot()
    }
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
    init(
        directory: URL = defaultURL, maximumBytes: Int = 64 * 1024 * 1024,
        maximumRecords: Int = NotificationRetentionContract.maximumRecords,
        key: @escaping @Sendable () throws -> SymmetricKey = {
            try RelayConfigurationKeychain().historyEncryptionKey()
        },
        flush: @escaping @Sendable (Int32) throws -> Void = {
            guard fsync($0) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    ) {
        self.directory = directory.resolvingSymlinksInPath().standardizedFileURL
        self.keyProvider = key
        self.flush = flush
        self.access = DeviceStoreAccess(root: self.directory)
        self.maximumBytes = maximumBytes
        self.maximumRecords = maximumRecords
    }
    private func key() throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        let k = try keyProvider()
        cachedKey = k
        return k
    }
    private func file(_ identity: String, suffix: String) -> URL {
        directory.appendingPathComponent(NotificationRetentionContract.hash(identity) + suffix)
    }
    private struct OlderItems: Codable {
        let device: String, id: UUID, items: [DoppNotice]
        var sorted: [DoppSortedNotice]? = nil
        var read: [String]? = nil
    }
    private var older: (page: OlderItems, stamp: ReceivedFileMetadata)?
    private func pageURL(_ device: String, _ id: UUID) -> URL {
        file(device, suffix: ".\(id.uuidString).older")
    }

    func doppRules(device: String) throws -> DoppRuleBook {
        let path = file(device, suffix: ".dopp")
        older = nil
        guard var book: DoppRuleBook = try read(path) else { return DoppRuleBook(device: device) }
        if let id = book.olderItems {
            let page = pageURL(device, id)
            guard let stamp = try ReceivedFileMetadata.read(page),
                let saved: OlderItems = try read(page), saved.device == device, saved.id == id
            else { throw V2Error.invalid }
            older = (saved, stamp)
            book.items.append(contentsOf: saved.items)
            if var auto = book.auto {
                auto.sorted = ChangedRows.merged(saved.sorted ?? [], changed: auto.sorted, gone: book.olderGone ?? [])
                auto.read = (saved.read ?? []).suffix(book.olderRead ?? 0) + auto.read
                book.auto = auto
            }
            book.olderItems = nil
            book.olderGone = nil
            book.olderRead = nil
        }
        return book
    }

    func setAsideDoppRules(device: String) throws {
        try access.write(device) {
            let head = file(device, suffix: ".dopp")
            let prefix = head.deletingPathExtension().lastPathComponent + "."
            let pages = try files().filter { $0.pathExtension == "older" && $0.lastPathComponent.hasPrefix(prefix) }
            let suffix = "preserved-" + UUID().uuidString
            older = nil
            accounting = nil
            for url in pages + [head] {
                try FileManager.default.moveItem(at: url, to: url.appendingPathExtension(suffix))
            }
            try syncDirectory()
        }
    }

    private func head(of book: DoppRuleBook, over page: OlderItems) -> DoppRuleBook? {
        let added = book.items.count - page.items.count
        guard (0..<64).contains(added), book.items.suffix(page.items.count).elementsEqual(page.items) else {
            return nil
        }
        var head = book
        head.items = Array(book.items.prefix(added))
        head.olderItems = page.id
        guard let auto = book.auto else { return head }
        let read = page.read ?? []
        let kept = read.last.flatMap { auto.read.lastIndex(of: $0) }.map { $0 + 1 } ?? 0
        guard let rows = ChangedRows.between(page.sorted ?? [], auto.sorted), rows.changed.count < 48,
            rows.gone.count < 150,
            auto.read.count - kept < 150, auto.read.prefix(kept).elementsEqual(read.suffix(kept))
        else { return nil }
        head.auto?.sorted = rows.changed
        head.olderGone = rows.gone
        head.auto?.read = Array(auto.read.dropFirst(kept))
        head.olderRead = kept
        return head
    }

    func saveDoppRules(_ book: DoppRuleBook) throws {
        try access.write(book.device) {
            let path = file(book.device, suffix: ".dopp")
            if let older, older.page.device == book.device, let head = head(of: book, over: older.page),
                try ReceivedFileMetadata.read(pageURL(book.device, older.page.id)) == older.stamp
            {
                try write(head, to: path)
                return
            }
            let small = book.items.count < 128 && (book.auto?.sorted.count ?? 0) < 64
            let budget = try currentAccounting()
            if small, budget.counts["older"] == nil {
                try write(book, to: path)
                return
            }
            let prefix = path.deletingPathExtension().lastPathComponent + "."
            let prior = budget.sizes.filter { name, _ in
                name.hasPrefix(prefix) && name.hasSuffix(".older")
                    && UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(6))) != nil
            }
            if small && prior.isEmpty {
                try write(book, to: path)
                return
            }
            let page =
                small
                ? nil
                : OlderItems(
                    device: book.device, id: UUID(), items: book.items, sorted: book.auto?.sorted, read: book.auto?.read
                )
            let head = page.flatMap { self.head(of: book, over: $0) } ?? book
            let main = try encode(head, for: path)
            let body = try page.map { try encode($0, for: pageURL($0.device, $0.id)) }
            let size = main.count + (body?.count ?? 0)
            let used =
                budget.bytes[.dopp, default: 0] - (budget.sizes[path.lastPathComponent] ?? 0)
                - prior.values.reduce(0, +)
            guard used + size <= maximumBytes,
                budget.sizes[path.lastPathComponent] != nil || budget.counts["dopp", default: 0] < 1024
            else { throw V2Error.size }
            older = nil
            accounting = nil
            if let page, let body { try commit(body, to: pageURL(page.device, page.id)) }
            try commit(main, to: path)
            for name in prior.keys {
                try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
            if !prior.isEmpty { try syncDirectory() }
            if let page, let stamp = try ReceivedFileMetadata.read(pageURL(page.device, page.id)) {
                older = (page, stamp)
            }
        }
    }

    private struct Verified {
        let stamp: ReceivedFileMetadata
        let row: ArchivedPhoneNotification
    }
    private var verified = [URL: Verified]()
    private var rowURLs: (stamp: String, files: [URL])?

    private func cached(_ url: URL) throws -> Verified? {
        guard let hit = verified[url] else { return nil }
        if try ReceivedFileMetadata.read(url) == hit.stamp { return hit }
        verified[url] = nil
        return nil
    }

    @discardableResult func put(_ incoming: ArchivedPhoneNotification, reserveDelivery: Bool = false) throws
        -> ArchivedPhoneNotification.DeliveryPlan?
    {
        let url = file(incoming.id, suffix: ".row")
        let hit = try cached(url)?.row
        if let hit, hit.item == incoming.item, hit.deviceID == incoming.deviceID,
            hit.sourceProfileID == incoming.sourceProfileID, hit.archiveEpoch == incoming.archiveEpoch
        {
            if !reserveDelivery { return nil }
            var saved = hit
            guard let plan = saved.reserveDelivery() else { return nil }
            try access.write(incoming.deviceID) { try write(saved, to: url) }
            return plan
        }
        var row = incoming
        let snapshot = try row.snapshot()
        guard snapshot.sourceProfileID == row.sourceProfileID, snapshot.sourceIsCurrentProfile == true,
            NotificationRetentionContract.uuid(row.archiveEpoch), !row.deviceID.isEmpty
        else { throw V2Error.invalid }
        let old: ArchivedPhoneNotification?
        do { old = try hit ?? read(url) } catch {
            guard !(error is CocoaError) else { throw error }
            _ = try key()
            old = nil
        }
        if let old {
            guard old.id == row.id, old.item.recordRevision == row.item.recordRevision,
                old.item.sequence == row.item.sequence, old.item.logicalRevision == row.item.logicalRevision
            else { throw V2Error.sourceChanged }
            row.nativeDeliveryHash = old.nativeDeliveryHash
            row.nativeDeliveryState = old.nativeDeliveryState
        }
        let plan = reserveDelivery ? row.reserveDelivery() : nil
        if old != row { try access.write(row.deviceID) { try write(row, to: url) } }
        return plan
    }
    func rows(device: String, profile: String? = nil) throws -> [ArchivedPhoneNotification] {
        let stamp = try directoryStamp()
        if rowURLs?.stamp != stamp {
            rowURLs = (stamp, try files().filter { $0.pathExtension == "row" })
        }
        var rows: [ArchivedPhoneNotification] = []
        var reusable = [URL: Verified]()
        var budget = 4 * 1024 * 1024
        var damaged: Error?
        for url in rowURLs?.files ?? [] {
            do {
                let record: Verified
                if let hit = try cached(url) {
                    record = hit
                } else {
                    guard let before = try ReceivedFileMetadata.read(url),
                        var row: ArchivedPhoneNotification = try read(url),
                        file(row.id, suffix: ".row").standardizedFileURL.path == url.standardizedFileURL.path,
                        try ReceivedFileMetadata.read(url) == before
                    else { throw V2Error.invalid }
                    row.decodedSnapshot = try row.item.snapshot()
                    record = Verified(stamp: before, row: row)
                }
                let row = record.row
                if row.deviceID == device && (profile == nil || row.sourceProfileID == profile) {
                    rows.append(row)
                    if record.stamp.size <= budget {
                        reusable[url] = record
                        budget -= Int(record.stamp.size)
                    }
                }
            } catch { damaged = error }
        }
        verified = reusable
        if rows.isEmpty, let damaged { throw damaged }
        return rows.sorted { $0.item.retainedAtMs > $1.item.retainedAtMs }
    }
    func setDisplayPermission(device: String, allowed: Bool) throws {
        guard !device.isEmpty else { throw V2Error.invalid }
        let url = file(device, suffix: ".access")
        if !allowed {
            verified.removeAll()
            older = nil
        }
        try access.write(device) {
            if allowed {
                try write(DisplayGrant(deviceID: device), to: url)
            } else if unlink(url.path) == 0 {
                try syncDirectory()
            } else if errno != ENOENT {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }
    func permitsOfflineDisplay(device: String) throws -> Bool {
        guard let grant: DisplayGrant = try read(file(device, suffix: ".access")) else { return false }
        guard grant.deviceID == device else { throw V2Error.invalid }
        return true
    }
    func intent(device: String, profile: String, package: String) throws -> PolicyIntent? {
        let result: PolicyIntent? = try read(file(device + "\0" + profile + "\0" + package, suffix: ".policy"))
        guard
            result == nil
                || (result?.deviceID == device && result?.sourceProfileID == profile && result?.packageName == package)
        else { throw V2Error.invalid }
        return result
    }
    func hasForeignIntent(device: String, profile: String, package: String) throws -> Bool {
        for url in try files() where url.pathExtension == "policy" {
            guard let saved: PolicyIntent = try read(url),
                file(saved.deviceID + "\0" + saved.sourceProfileID + "\0" + saved.packageName, suffix: ".policy")
                    .standardizedFileURL.path == url.standardizedFileURL.path
            else { throw V2Error.invalid }
            if saved.packageName == package && (saved.deviceID != device || saved.sourceProfileID != profile) {
                return true
            }
        }
        return false
    }
    func putIntent(_ intent: PolicyIntent) throws {
        guard AndroidPackageName.isNotificationSource(intent.packageName), !intent.deviceID.isEmpty,
            !intent.sourceProfileID.isEmpty,
            ["macOnly", "both", "phoneOnly"].contains(intent.mode),
            NotificationRetentionContract.uuid(intent.activationID),
            NotificationRetentionContract.uuid(intent.requestID),
            NotificationRetentionContract.decimal(intent.expectedRevision),
            intent.confirmedRevision.map(NotificationRetentionContract.decimal) ?? true
        else { throw V2Error.invalid }
        try access.write(intent.deviceID) {
            try write(
                intent,
                to: file(intent.deviceID + "\0" + intent.sourceProfileID + "\0" + intent.packageName, suffix: ".policy")
            )
        }
    }
    func prepareNativeDelivery(_ row: ArchivedPhoneNotification) throws -> ArchivedPhoneNotification.DeliveryPlan? {
        let url = file(row.id, suffix: ".row")
        guard var saved: ArchivedPhoneNotification = try cached(url)?.row ?? read(url),
            saved.item.contentSHA256 == row.item.contentSHA256
        else { throw V2Error.sourceChanged }
        guard let plan = saved.reserveDelivery() else { return nil }
        try access.write(row.deviceID) { try write(saved, to: url) }
        return plan
    }
    func completeNativeDelivery(_ row: ArchivedPhoneNotification, state: NotificationArchiveDeliveryState) throws {
        let url = file(row.id, suffix: ".row")
        guard var saved: ArchivedPhoneNotification = try read(url),
            saved.nativeDeliveryHash == row.item.contentSHA256
        else { throw V2Error.sourceChanged }
        guard saved.nativeDeliveryState != state else { return }
        saved.nativeDeliveryState = state
        try access.write(row.deviceID) { try write(saved, to: url) }
    }
    func quiesce(device: String) async throws {
        guard !device.isEmpty else { throw V2Error.invalid }
        verified.removeAll()
        older = nil
        try await access.fenceAndDrain(device)
    }
    func resumeAfterPairing(device: String) throws { try access.resumeAfterPairing(device) }

    func remove(device: String) throws -> Int {
        guard !device.isEmpty else { throw V2Error.invalid }
        verified.removeAll()
        older = nil
        return try access.locked {
            _ = try directoryStamp()
            var owned: [URL] = []
            for url in try files(includeUncommitted: true) {
                let owner: String
                let expected: URL
                switch url.pathExtension {
                case "tmp":
                    owned.append(url)
                    continue
                case let kind where kind.hasPrefix("preserved-"):
                    if url.lastPathComponent.hasPrefix(NotificationRetentionContract.hash(device) + ".") {
                        owned.append(url)
                    }
                    continue
                case "row":
                    guard let row: ArchivedPhoneNotification = try read(url) else { throw V2Error.invalid }
                    owner = row.deviceID
                    expected = file(row.id, suffix: ".row")
                case "dopp":
                    guard let book: DoppRuleBook = try read(url) else { throw V2Error.invalid }
                    owner = book.device
                    expected = file(owner, suffix: ".dopp")
                case "older":
                    guard let page: OlderItems = try read(url) else { throw V2Error.invalid }
                    owner = page.device
                    expected = pageURL(owner, page.id)
                case "access":
                    guard let grant: DisplayGrant = try read(url) else { throw V2Error.invalid }
                    owner = grant.deviceID
                    expected = file(owner, suffix: ".access")
                case "policy":
                    guard let intent: PolicyIntent = try read(url) else { throw V2Error.invalid }
                    owner = intent.deviceID
                    expected = file(
                        owner + "\0" + intent.sourceProfileID + "\0" + intent.packageName, suffix: ".policy")
                default: throw V2Error.invalid
                }
                guard !owner.isEmpty, expected.standardizedFileURL.path == url.standardizedFileURL.path else {
                    throw V2Error.invalid
                }
                if owner == device { owned.append(url) }
            }
            defer { accounting = nil }
            var removed = 0
            for url in owned {
                if unlink(url.path) == 0 {
                    removed += 1
                } else if errno != ENOENT {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            if FileManager.default.fileExists(atPath: directory.path) { try syncDirectory() }
            return removed
        }
    }
    func delete(_ row: ArchivedPhoneNotification) throws {
        try access.write(row.deviceID) {
            let url = file(row.id, suffix: ".row")
            guard let stored: ArchivedPhoneNotification = try read(url) else { return }
            guard stored.id == row.id, stored.item.recordRevision == row.item.recordRevision,
                stored.item.contentSHA256 == row.item.contentSHA256
            else { throw V2Error.sourceChanged }
            guard unlink(url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            verified[url] = nil
            try syncDirectory()
        }
    }
    private func files(includeUncommitted: Bool = false) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let result = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [])
            .filter {
                $0.pathExtension == "row" || $0.pathExtension == "dopp" || $0.pathExtension == "older"
                    || $0.pathExtension == "policy" || $0.pathExtension == "access"
                    || (includeUncommitted && ($0.pathExtension == "tmp" || $0.pathExtension.hasPrefix("preserved-")))
            }
        guard result.filter({ $0.pathExtension == "row" }).count <= maximumRecords,
            result.filter({ $0.pathExtension == "policy" }).count <= 1024,
            result.filter({ $0.pathExtension == "access" }).count <= 1024
        else { throw V2Error.size }
        return result
    }
    private func recordLimit(_ url: URL) -> Int {
        ["dopp", "older"].contains(url.pathExtension) ? maximumBytes : 256 * 1024
    }
    private func read<T: Decodable>(_ url: URL) throws -> T? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadUnknown)
        }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
            metadata.st_size > 0, metadata.st_size <= recordLimit(url)
        else { throw V2Error.size }
        var data = Data(capacity: Int(metadata.st_size))
        var buffer = [UInt8](repeating: 0, count: min(Int(metadata.st_size) + 1, 65_536))
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { throw CocoaError(.fileReadUnknown) }
            if n == 0 { break }
            guard data.count + n <= recordLimit(url) else { throw V2Error.size }
            data.append(contentsOf: buffer.prefix(n))
        }
        guard data.starts(with: header) else { throw V2Error.invalid }
        let plain = try AES.GCM.open(
            AES.GCM.SealedBox(combined: data.dropFirst(header.count)), using: key(),
            authenticating: header + Data(url.lastPathComponent.utf8))
        return try JSONDecoder().decode(T.self, from: plain)
    }
    private(set) var accountingReconciliations = 0
    private enum StorageArea {
        case notifications, dopp, metadata
        init(_ url: URL) {
            switch url.pathExtension {
            case "row": self = .notifications
            case "dopp", "older": self = .dopp
            default: self = .metadata
            }
        }
    }
    private struct Accounting {
        var sizes: [String: Int]
        var bytes: [StorageArea: Int]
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
        guard value.st_mode & S_IFMT == S_IFDIR, value.st_uid == getuid(), value.st_mode & 0o077 == 0 else {
            throw V2Error.invalid
        }
        return
            "\(value.st_dev):\(value.st_ino):\(value.st_mtimespec.tv_sec):\(value.st_mtimespec.tv_nsec):\(value.st_ctimespec.tv_sec):\(value.st_ctimespec.tv_nsec)"
    }
    private func currentAccounting() throws -> Accounting {
        let stamp = try directoryStamp()
        if let accounting, accounting.stamp == stamp { return accounting }
        accountingReconciliations += 1
        var sizes: [String: Int] = [:]
        var bytes: [StorageArea: Int] = [:]
        var counts: [String: Int] = [:]
        for file in try files() {
            var metadata = stat()
            guard lstat(file.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                metadata.st_size >= 0, metadata.st_size <= maximumBytes
            else { throw V2Error.size }
            sizes[file.lastPathComponent] = Int(metadata.st_size)
            bytes[StorageArea(file), default: 0] += Int(metadata.st_size)
            counts[file.pathExtension, default: 0] += 1
        }
        let value = Accounting(sizes: sizes, bytes: bytes, counts: counts, stamp: stamp)
        accounting = value
        return value
    }
    private func encode<T: Encodable>(_ value: T, for url: URL) throws -> Data {
        let plain = try JSONEncoder().encode(value)
        return header
            + (try AES.GCM.seal(
                plain, using: key(),
                authenticating: header + Data(url.lastPathComponent.utf8)
            ).combined!)
    }
    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        var budget = try currentAccounting()
        let previousSize = budget.sizes[url.lastPathComponent]
        let area = StorageArea(url)
        let total = budget.bytes[area, default: 0] - (previousSize ?? 0)
        if previousSize == nil {
            let count = budget.counts[url.pathExtension, default: 0]
            guard count < (url.pathExtension == "row" ? maximumRecords : 1024) else { throw V2Error.size }
        }
        let data = try encode(value, for: url)
        guard data.count <= recordLimit(url), total + data.count <= maximumBytes else { throw V2Error.size }
        accounting = nil
        try commit(data, to: url)
        budget.sizes[url.lastPathComponent] = data.count
        budget.bytes[area] = total + data.count
        if previousSize == nil { budget.counts[url.pathExtension, default: 0] += 1 }
        budget.stamp = try directoryStamp()
        accounting = budget
    }
    private func commit(_ data: Data, to url: URL) throws {
        try prepareDirectory()
        let temp = directory.appendingPathComponent(UUID().uuidString + ".tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: temp)
        }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw CocoaError(.fileWriteUnknown) }
                offset += n
            }
        }
        try flush(fd)
        guard rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        try syncDirectory()
    }
    private func prepareDirectory() throws {
        var missing: [URL] = []
        var cursor = directory
        while !FileManager.default.fileExists(atPath: cursor.path) {
            missing.append(cursor)
            let parent = cursor.deletingLastPathComponent()
            guard parent.path != cursor.path else { throw CocoaError(.fileWriteUnknown) }
            cursor = parent
        }
        for child in missing.reversed() {
            try FileManager.default.createDirectory(
                at: child, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try syncDirectory(child.deletingLastPathComponent())
        }
    }
    private func syncDirectory() throws { try syncDirectory(directory) }
    private func syncDirectory(_ directory: URL) throws {
        let fd = open(directory.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        try flush(fd)
    }
}
