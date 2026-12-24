import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

struct NotificationReplyOperation: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable { case queued, submitting, submitted, failed, unknown }
    let id: String
    let deviceID: String
    let notificationID: String
    let actionID: String
    var logicalRevision: String?
    var sourceEpoch: String?
    var text: String
    var state: State
    let createdAt: Date
    var terminalAt: Date? = nil
    var transportRequestID: String? = nil
    var packageName: String? = nil
    var title: String? = nil
}

package actor NotificationReplyStore {
    static let maximumRecords = 256
    static let maximumTerminalRecords = 128
    static let terminalRetention: TimeInterval = 7 * 86_400
    static let defaultURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(RelayIdentity.current.storageName)/Notification Replies/operations-v1.json")
    private let url: URL
    private let now: @Sendable () -> Date
    private static let header = Data("ARREPLY2\n".utf8)
    private static let maximumPlaintextBytes = 4 * 1024 * 1024
    private let keyProvider: @Sendable () throws -> SymmetricKey
    private var cachedKey: SymmetricKey?
    private func key() throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        let value = try keyProvider()
        cachedKey = value
        return value
    }
    private var generations: [String: Int] = [:]
    private var quiescedDevices = Set<String>()
    private var liveSubmissions = Set<String>()
    init(
        url: URL = NotificationReplyStore.defaultURL,
        now: @escaping @Sendable () -> Date = Date.init,
        encryptionKey: @escaping @Sendable () throws -> SymmetricKey = {
            try RelayConfigurationKeychain().historyEncryptionKey()
        }
    ) {
        self.url = url
        self.now = now
        self.keyProvider = encryptionKey
    }
    package init(
        storageURL: URL, now: @escaping @Sendable () -> Date,
        encryptionKey: @escaping @Sendable () throws -> SymmetricKey
    ) {
        self.init(url: storageURL, now: now, encryptionKey: encryptionKey)
    }
    func all(device: String) throws -> [NotificationReplyOperation] {
        guard !quiescedDevices.contains(device) else { throw V2Error.sourceChanged }
        let values = try read()
        let retained = retain(values)
        if values != retained { try write(retained) }
        return retained.filter { $0.deviceID == device }.map {
            var value = $0
            if value.state == .submitting && !liveSubmissions.contains(value.id) { value.state = .unknown }
            return value
        }
    }
    func generation(device: String) -> Int { generations[device, default: 0] }
    func finishSubmission(_ id: String) { liveSubmissions.remove(id) }
    func quiesce(device: String) {
        guard quiescedDevices.insert(device).inserted else { return }
        generations[device, default: 0] += 1
    }
    func resumeAfterPairing(device: String) { quiescedDevices.remove(device) }
    @discardableResult func forget(device: String) throws -> Int {
        quiesce(device: device)
        let values = try read()
        let retained = values.filter { $0.deviceID != device }
        try write(retained)
        liveSubmissions.subtract(values.filter { $0.deviceID == device }.map(\.id))
        return values.count - retained.count
    }
    func put(_ operation: NotificationReplyOperation, generation: Int? = nil) throws {
        guard !quiescedDevices.contains(operation.deviceID) else { throw V2Error.sourceChanged }
        if let generation, generation != generations[operation.deviceID, default: 0] { throw V2Error.sourceChanged }
        var values = try read()
        var operation = operation
        let previous = values.first { $0.id == operation.id }
        if operation.state == .submitted || operation.state == .failed {
            operation.terminalAt = previous?.terminalAt ?? now()
        } else {
            operation.terminalAt = nil
        }
        if operation.state == .submitted { operation.text = "" }
        values.removeAll { $0.id == operation.id }
        values.append(operation)
        values = retain(values)
        guard values.count <= Self.maximumRecords, values.last?.id == operation.id else { throw V2Error.busy }
        try write(values)
        if operation.state == .submitting {
            liveSubmissions.insert(operation.id)
        } else {
            liveSubmissions.remove(operation.id)
        }
    }
    private func retain(_ values: [NotificationReplyOperation]) -> [NotificationReplyOperation] {
        let cutoff = now().addingTimeInterval(-Self.terminalRetention)
        let pending = values.filter { $0.state != .submitted && $0.state != .failed }
        let terminal = values.filter {
            ($0.state == .submitted || $0.state == .failed) && ($0.terminalAt ?? $0.createdAt) > cutoff
        }
        .sorted { ($0.terminalAt ?? $0.createdAt) > ($1.terminalAt ?? $1.createdAt) }
        let allowed = min(Self.maximumTerminalRecords, max(0, Self.maximumRecords - pending.count))
        let ids = Set(pending.map(\.id) + terminal.prefix(allowed).map(\.id))
        return values.filter { ids.contains($0.id) }
    }
    func remove(_ id: String) throws {
        try write(read().filter { $0.id != id })
        liveSubmissions.remove(id)
    }
    private func read() throws -> [NotificationReplyOperation] {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return [] }
            throw CocoaError(.fileReadUnknown)
        }
        defer { Darwin.close(fd) }
        var metadata = stat()
        let limit = Self.maximumPlaintextBytes + 128
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
            metadata.st_size >= 0, metadata.st_size <= limit
        else { throw V2Error.size }
        var bytes = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw CocoaError(.fileReadUnknown) }
            if count == 0 { break }
            guard count <= limit - bytes.count else { throw V2Error.size }
            bytes.append(contentsOf: chunk.prefix(count))
        }
        let encrypted = bytes.starts(with: Self.header)
        let plaintext =
            encrypted
            ? try AES.GCM.open(
                AES.GCM.SealedBox(combined: bytes.dropFirst(Self.header.count)),
                using: key(), authenticating: Self.header)
            : bytes
        guard plaintext.count <= Self.maximumPlaintextBytes else { throw V2Error.size }
        let values = try JSONDecoder().decode([NotificationReplyOperation].self, from: plaintext)
        guard values.count <= Self.maximumRecords else { throw V2Error.size }
        if !encrypted { try write(values) }
        return values
    }
    private func write(_ values: [NotificationReplyOperation]) throws {
        let plaintext = try JSONEncoder().encode(values)
        guard plaintext.count <= Self.maximumPlaintextBytes else { throw V2Error.size }
        let data = Self.header + (try AES.GCM.seal(plaintext, using: key(), authenticating: Self.header).combined!)
        try writeAtomically(data)
    }
    private func writeAtomically(_ data: Data) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: temporary)
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw CocoaError(.fileWriteUnknown) }
                offset += count
            }
        }
        guard fsync(fd) == 0, rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let directory = open(folder.path, O_RDONLY)
        guard directory >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(directory) }
        guard fsync(directory) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
