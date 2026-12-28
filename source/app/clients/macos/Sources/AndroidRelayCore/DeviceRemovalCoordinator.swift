import Foundation

public actor DeviceRemovalCoordinator: V2DeviceCleanupRegistration {
    public enum Failure: String, Codable, Sendable { case missingOwners, quiesce, erase, storage, busy }
    public struct Identity: Codable, Sendable, Equatable {
        public let request: V2CleanupRequest
        public let deviceID: String?
        public let pairingID: String
    }
    public struct Record: Codable, Sendable, Equatable {
        public let request: V2CleanupRequest
        public var profileID: String
        public var deviceID: String?
        public var pairingID: String
        public var receipts: [V2CleanupReceipt] = []
        public var failure: Failure?
        public var remoteRevocationConfirmed = false
        public var replaced: [Identity]?
        public var identities: [Identity] {
            [Identity(request: request, deviceID: deviceID, pairingID: pairingID)] + (replaced ?? [])
        }
        public var complete: Bool {
            failure == nil
                && Set(receipts.filter { $0.result == .complete }.map(\.owner))
                    == DeviceRemovalCoordinator.requiredOwners
        }
    }
    public static let requiredOwners: Set<V2CleanupOwner> = [
        .connections, .credentials, .previews, .clipboard, .drafts, .receipts, .diagnostics, .transfers,
    ]
    private let journalURL: URL
    private let quiesceTimeout: Duration
    private let eraseTimeout: Duration
    private var participants: [V2CleanupOwner: any V2DeviceCleanupParticipant] = [:]
    private var records: [Record] = []
    private var loaded = false
    private var running = Set<String>()
    private var inFlight = Set<String>()
    private var revoke: (@Sendable (V2CleanupRequest) async throws -> Bool)?

    public init(journalURL: URL, quiesceTimeout: Duration = .seconds(5), eraseTimeout: Duration = .seconds(10)) {
        self.journalURL = journalURL
        self.quiesceTimeout = quiesceTimeout
        self.eraseTimeout = eraseTimeout
    }
    public func register(_ participant: any V2DeviceCleanupParticipant) async throws {
        guard participants[participant.owner] == nil else { throw V2Error.invalid }
        participants[participant.owner] = participant
    }
    public var missingOwners: Set<V2CleanupOwner> { Self.requiredOwners.subtracting(participants.keys) }
    public func registerRevocationAttempt(_ attempt: @escaping @Sendable (V2CleanupRequest) async throws -> Bool) {
        revoke = attempt
    }

    public func prepare(
        profileID: String, deviceID: String?, pairingID: String,
        replaced: [PairedDevice.Identity] = []
    ) throws -> V2CleanupRequest {
        try load()
        if let old = records.first(where: { $0.profileID == profileID && $0.pairingID == pairingID }) {
            return old.request
        }
        if records.count >= 4096 {
            guard running.isEmpty else { throw V2Error.busy }
            records.removeAll { $0.complete }
        }
        guard records.count < 4096, profileID.utf8.count <= 256, (deviceID?.utf8.count ?? 0) <= 256,
            UUID(uuidString: pairingID) != nil,
            replaced.allSatisfy({ $0.deviceID.utf8.count <= 256 && UUID(uuidString: $0.pairingID) != nil })
        else { throw V2Error.invalid }
        let request = try Self.newRequest()
        let identities = try replaced.map {
            Identity(request: try Self.newRequest(), deviceID: $0.deviceID, pairingID: $0.pairingID)
        }
        records.append(
            Record(
                request: request, profileID: profileID, deviceID: deviceID, pairingID: pairingID,
                replaced: identities.isEmpty ? nil : identities))
        do { try persist() } catch {
            records.removeLast()
            throw error
        }
        return request
    }
    public func snapshot() throws -> [Record] {
        try load()
        return records
    }
    private static func newRequest() throws -> V2CleanupRequest {
        try V2CleanupRequest(
            deviceNamespace: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            generation: UUID().uuidString.lowercased())
    }

    public func removeDevice(_ request: V2CleanupRequest) async -> [V2CleanupReceipt] {
        do {
            try load()
            try request.validate()
        } catch { return [] }
        guard let index = records.firstIndex(where: { $0.request == request }) else { return [] }
        guard !Task.isCancelled else { return records[index].receipts }
        guard !records[index].complete, running.insert(request.deviceNamespace).inserted else {
            return records[index].receipts
        }
        defer { running.remove(request.deviceNamespace) }
        guard missingOwners.isEmpty else { return fail(.missingOwners, at: index) }
        if !records[index].remoteRevocationConfirmed, let revoke {
            records[index].remoteRevocationConfirmed =
                (try? await withOperationDeadline(timeout: .seconds(5)) {
                    try await revoke(request)
                }) == true
        }
        let ordered = Self.requiredOwners.sorted { $0.rawValue < $1.rawValue }
        let requests = records[index].identities.map(\.request)
        for owner in ordered {
            let participant = participants[owner]!
            for part in requests {
                let key = part.deviceNamespace + owner.rawValue
                guard inFlight.insert(key).inserted else { return fail(.busy, at: index) }
                do {
                    try await withOperationDeadline(timeout: quiesceTimeout, onExit: { await self.finished(key) }) {
                        try await participant.quiesce(part)
                    }
                } catch { return fail(.quiesce, at: index) }
            }
        }
        let eraseOrder = ordered.filter { $0 != .credentials } + [.credentials]
        for owner in eraseOrder
        where !records[index].receipts.contains(where: { $0.owner == owner && $0.result == .complete }) {
            let participant = participants[owner]!
            var result = V2CleanupResult.complete
            var removed: Int64 = 0
            for part in requests.reversed() {
                let key = part.deviceNamespace + owner.rawValue
                guard inFlight.insert(key).inserted else { return fail(.busy, at: index) }
                do {
                    let receipt = try await withOperationDeadline(
                        timeout: eraseTimeout, onExit: { await self.finished(key) }
                    ) {
                        try await participant.removeDerivedData(part)
                    }
                    try receipt.validate()
                    guard receipt.owner == owner, receipt.generation == part.generation else { throw V2Error.invalid }
                    if receipt.result != .complete { result = receipt.result }
                    removed += receipt.removedCount
                } catch { return fail(.erase, at: index) }
            }
            do {
                records[index].receipts.removeAll { $0.owner == owner }
                records[index].receipts.append(
                    try V2CleanupReceipt(
                        generation: request.generation, owner: owner,
                        result: result, removedCount: min(removed, 1_000_000)))
                try persist()
            } catch { return fail(.erase, at: index) }
        }
        records[index].failure =
            Set(records[index].receipts.filter { $0.result == .complete }.map(\.owner)) == Self.requiredOwners
            ? nil : .erase
        let completed = records[index]
        if records[index].complete {
            records[index].profileID = ""
            records[index].deviceID = nil
            records[index].pairingID = ""
            records[index].replaced = nil
        }
        do { try persist() } catch {
            records[index] = completed
            records[index].failure = .storage
        }
        return records[index].receipts
    }

    private func finished(_ key: String) { inFlight.remove(key) }
    private func fail(_ reason: Failure, at index: Int) -> [V2CleanupReceipt] {
        records[index].failure = reason
        do { try persist() } catch { records[index].failure = .storage }
        return records[index].receipts
    }
    private func load() throws {
        guard !loaded else { return }
        if FileManager.default.fileExists(atPath: journalURL.path) {
            let size = try journalURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard size.isRegularFile == true, size.isSymbolicLink != true, (size.fileSize ?? Int.max) <= 4_194_304
            else { throw V2Error.size }
            let next = try JSONDecoder().decode([Record].self, from: Data(contentsOf: journalURL))
            guard next.count <= 4096, Set(next.map { $0.request.deviceNamespace }).count == next.count else {
                throw V2Error.invalid
            }
            for entry in next {
                try entry.request.validate()
                guard Set(entry.receipts.map(\.owner)).count == entry.receipts.count else { throw V2Error.invalid }
                for receipt in entry.receipts {
                    try receipt.validate()
                    guard receipt.generation == entry.request.generation else { throw V2Error.invalid }
                }
            }
            records = next
        }
        loaded = true
    }
    private func persist() throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(records).write(to: journalURL, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journalURL.path)
    }
}
