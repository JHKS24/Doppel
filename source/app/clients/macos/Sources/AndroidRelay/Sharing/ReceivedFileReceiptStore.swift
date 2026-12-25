import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

struct ReceivedFileReceipt: Codable, Sendable {
    let deviceID: String
    let itemID: String
    let revision: String
    let sha256: String
    let url: URL
    let recorded: Date
    var metadata: ReceivedFileMetadata? = nil
    var changedMetadata: ReceivedFileMetadata? = nil
}
enum ReceivedFileReceiptState: Equatable, Sendable { case absent, missing, stale, available(URL) }

struct ReceivedFileMetadata: Codable, Equatable, Sendable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanos: Int64
    let changedSeconds: Int64
    let changedNanos: Int64
    static func read(_ url: URL) throws -> Self? {
        var value = stat()
        guard lstat(url.path, &value) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard value.st_mode & S_IFMT == S_IFREG else { throw BulkTransferError.sourceChanged }
        return Self(
            device: Int64(value.st_dev), inode: UInt64(value.st_ino), size: value.st_size,
            modifiedSeconds: Int64(value.st_mtimespec.tv_sec), modifiedNanos: Int64(value.st_mtimespec.tv_nsec),
            changedSeconds: Int64(value.st_ctimespec.tv_sec), changedNanos: Int64(value.st_ctimespec.tv_nsec))
    }
}

actor ReceivedFileReceiptStore {
    private let root: URL
    static var applicationRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(RelayIdentity.current.storageName)/Received Files", isDirectory: true)
    }
    private var access: DeviceStoreAccess { DeviceStoreAccess(root: root) }
    private var renamedRoot: URL? {
        guard root.lastPathComponent == "Received Files",
            root.deletingLastPathComponent().lastPathComponent == RelayIdentity.clone.storageName
        else { return nil }
        return root.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Doppel/Received Files", isDirectory: true)
    }
    private var roots: [URL] { [root] + (renamedRoot.map { [$0] } ?? []) }
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        try access.locked {
            if let renamedRoot { return try DeviceStoreAccess(root: renamedRoot).locked(body) }
            return try body()
        }
    }
    private func check(_ device: String) throws {
        for directory in roots { try DeviceStoreAccess(root: directory).check(device) }
    }
    private(set) var digestVerificationCount = 0
    init(root: URL = ReceivedFileReceiptStore.applicationRoot) { self.root = root }
    private func verifiedMetadata(_ url: URL, sha256: String) throws -> ReceivedFileMetadata {
        guard let before = try ReceivedFileMetadata.read(url) else { throw BulkTransferError.sourceChanged }
        digestVerificationCount += 1
        guard try FileDigest.read(url).sha256 == sha256, try ReceivedFileMetadata.read(url) == before else {
            throw BulkTransferError.sourceChanged
        }
        return before
    }
    func record(deviceID: String, itemID: String, revision: String, sha256: String, url: URL) throws {
        try locked {
            try check(deviceID)
            guard !revision.isEmpty else { throw BulkTransferError.sourceChanged }
            let metadata = try verifiedMetadata(url, sha256: sha256)
            try FileManager.default.createDirectory(
                at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let receipt = ReceivedFileReceipt(
                deviceID: deviceID, itemID: itemID, revision: revision, sha256: sha256, url: url, recorded: Date(),
                metadata: metadata)
            try FileTransferJournal.atomic(JSONEncoder().encode(receipt), to: path(deviceID, itemID))
            if let renamedRoot {
                let old = renamedRoot.appendingPathComponent(path(deviceID, itemID).lastPathComponent)
                if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
            }
            let files = try FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.contentModificationDateKey]
            )
            .filter { $0.pathExtension == "json" }
            guard files.count > 4096 else { return }
            let oldest = files.sorted {
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    < (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
            }
            for file in oldest.dropLast(4096) { try FileManager.default.removeItem(at: file) }
        }
    }
    func lookup(deviceID: String, itemID: String, revision: String, sha256: String? = nil) throws
        -> ReceivedFileReceiptState
    {
        try locked {
            do { try check(deviceID) } catch DeviceStoreAccessError.removed { return .absent }
            let file = path(deviceID, itemID)
            var selected: (URL, ReceivedFileReceipt)?
            for directory in roots {
                let candidate = directory.appendingPathComponent(file.lastPathComponent)
                guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
                let value = try JSONDecoder().decode(ReceivedFileReceipt.self, from: Data(contentsOf: candidate))
                guard value.deviceID == deviceID, value.itemID == itemID else { return .stale }
                if selected == nil || value.recorded > selected!.1.recorded { selected = (candidate, value) }
            }
            guard let (source, receipt) = selected else { return .absent }
            var value = receipt
            guard value.revision == revision, sha256 == nil || sha256 == value.sha256 else { return .stale }
            do {
                guard let current = try ReceivedFileMetadata.read(value.url) else { return .missing }
                var persist = source != file
                if current != value.metadata {
                    if current == value.changedMetadata { return .stale }
                    do {
                        value.metadata = try verifiedMetadata(value.url, sha256: value.sha256)
                        value.changedMetadata = nil
                    } catch BulkTransferError.sourceChanged {
                        value.changedMetadata = current
                        try? FileTransferJournal.atomic(JSONEncoder().encode(value), to: source)
                        return .stale
                    }
                    persist = true
                }
                if persist {
                    try FileManager.default.createDirectory(
                        at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try FileTransferJournal.atomic(JSONEncoder().encode(value), to: file)
                    if source != file { try FileManager.default.removeItem(at: source) }
                }
            } catch BulkTransferError.sourceChanged { return .stale }
            return .available(value.url)
        }
    }
    func quiesce(deviceID: String) async throws {
        for directory in roots { try await DeviceStoreAccess(root: directory).fenceAndDrain(deviceID) }
    }
    func resumeAfterPairing(deviceID: String) throws {
        try locked { for directory in roots { try DeviceStoreAccess(root: directory).resumeAfterPairing(deviceID) } }
    }
    @discardableResult func remove(deviceID: String) throws -> (removed: Int64, unscoped: Int) {
        struct Owner: Decodable { let deviceID: String }
        return try locked {
            var count: Int64 = 0
            var unscoped = 0
            for directory in roots where FileManager.default.fileExists(atPath: directory.path) {
                for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where file.pathExtension == "json" {
                    let owner: Owner
                    do {
                        owner = try JSONDecoder().decode(Owner.self, from: Data(contentsOf: file))
                    } catch is DecodingError {
                        unscoped += 1
                        continue
                    }
                    if owner.deviceID.isEmpty {
                        unscoped += 1
                    } else if owner.deviceID == deviceID {
                        try FileManager.default.removeItem(at: file)
                        count += 1
                    }
                }
            }
            return (count, unscoped)
        }
    }
    private func path(_ device: String, _ item: String) -> URL {
        let hash = V2Bytes.hex(Data(SHA256.hash(data: Data((device + "\u{0}" + item).utf8))))
        return root.appendingPathComponent(hash + ".json")
    }
}
