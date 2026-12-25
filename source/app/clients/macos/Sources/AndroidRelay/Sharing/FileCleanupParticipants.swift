import AndroidRelayCore
import Foundation

struct FileCleanupIdentity: Sendable {
    let pairingID: String
    let deviceID: String?
    let profileID: String
    var transferKeys: Set<String> {
        var keys: Set<String> = [pairingID]
        if let deviceID {
            keys.insert(deviceID)
            keys.insert(profileID + ":" + deviceID)
        }
        return keys
    }
}

@MainActor final class TransferCleanupParticipant: V2DeviceCleanupParticipant {
    nonisolated let owner = V2CleanupOwner.transfers
    private let journal: FileTransferJournal
    private let queue: FileTransferWorkQueue
    private let resolve: @MainActor (V2CleanupRequest) -> FileCleanupIdentity?
    private let stopInstaller: @MainActor (String) async throws -> Void
    private let eraseInstaller: @MainActor (String) async throws -> Void
    private var quiesced: [String: FileCleanupIdentity] = [:]
    init(
        journal: FileTransferJournal, queue: FileTransferWorkQueue,
        resolve: @escaping @MainActor (V2CleanupRequest) -> FileCleanupIdentity?,
        stopInstaller: @escaping @MainActor (String) async throws -> Void = { _ in },
        eraseInstaller: @escaping @MainActor (String) async throws -> Void = { _ in }
    ) {
        self.journal = journal
        self.queue = queue
        self.resolve = resolve
        self.stopInstaller = stopInstaller
        self.eraseInstaller = eraseInstaller
    }
    func quiesce(_ request: V2CleanupRequest) async throws {
        try request.validate()
        guard let identity = resolve(request) else { throw V2Error.invalid }
        for key in identity.transferKeys { try journal.access.fence(key) }
        if let device = identity.deviceID {
            await queue.quiesce(deviceID: device)
            try await stopInstaller(device)
        }
        for key in identity.transferKeys { try await journal.quiesce(device: key) }
        quiesced[request.generation] = identity
    }
    func removeDerivedData(_ request: V2CleanupRequest) async throws -> V2CleanupReceipt {
        guard let identity = quiesced[request.generation] else { throw V2Error.invalid }
        let journal = journal
        let count = try await Task.detached {
            try identity.transferKeys.reduce(Int64(0)) { try $0 + journal.remove(device: $1) }
        }.value
        if let device = identity.deviceID { try await eraseInstaller(device) }
        return try V2CleanupReceipt(
            generation: request.generation, owner: owner, result: .complete, removedCount: count)
    }
}

@MainActor final class ReceiptCleanupParticipant: V2DeviceCleanupParticipant {
    nonisolated let owner = V2CleanupOwner.receipts
    private let store: ReceivedFileReceiptStore
    private let library: SavedPhotoLibrary
    private let resolve: @MainActor (V2CleanupRequest) -> FileCleanupIdentity?
    private var quiesced: [String: FileCleanupIdentity] = [:]
    init(
        store: ReceivedFileReceiptStore, library: SavedPhotoLibrary,
        resolve: @escaping @MainActor (V2CleanupRequest) -> FileCleanupIdentity?
    ) {
        self.store = store
        self.library = library
        self.resolve = resolve
    }
    func quiesce(_ request: V2CleanupRequest) async throws {
        try request.validate()
        guard let identity = resolve(request) else { throw V2Error.invalid }
        if let device = identity.deviceID {
            try await store.quiesce(deviceID: device)
            await library.quiesce(device: device)
        }
        quiesced[request.generation] = identity
    }
    func removeDerivedData(_ request: V2CleanupRequest) async throws -> V2CleanupReceipt {
        guard let identity = quiesced[request.generation] else { throw V2Error.invalid }
        var count: Int64 = 0
        var unscoped = 0
        if let device = identity.deviceID {
            count = Int64(try await library.removeMetadata(device: device))
            let receipts = try await store.remove(deviceID: device)
            count += receipts.removed
            unscoped = receipts.unscoped
        }
        return try V2CleanupReceipt(
            generation: request.generation, owner: owner,
            result: library.unscopedRecordCount + unscoped == 0 ? .complete : .blocked, removedCount: count)
    }
    func resumeAfterPairing(deviceID: String) async throws {
        try await store.resumeAfterPairing(deviceID: deviceID)
        await library.resume(device: deviceID)
    }
}
