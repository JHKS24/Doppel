import AndroidRelayCore
import Foundation

@MainActor final class ClipboardCleanupParticipant: V2DeviceCleanupParticipant {
    nonisolated let owner = V2CleanupOwner.clipboard
    private let resolve: @MainActor (String) -> ClipboardHistoryStore?
    init(resolve: @escaping @MainActor (String) -> ClipboardHistoryStore? = { _ in nil }) { self.resolve = resolve }
    private var stores: [String: ClipboardHistoryStore] = [:]
    private var quiesced: [String: String] = [:]
    private var receipts: [String: V2CleanupReceipt] = [:]

    func bind(_ store: ClipboardHistoryStore) throws {
        guard let namespace = store.deviceNamespace, ClipboardHistoryStore.validNamespace(namespace),
            stores[namespace] == nil, quiesced[namespace] == nil
        else { throw V2Error.invalid }
        stores[namespace] = store
    }
    func quiesce(_ request: V2CleanupRequest) async throws {
        try request.validate()
        if stores[request.deviceNamespace] == nil { stores[request.deviceNamespace] = resolve(request.deviceNamespace) }
        guard let store = stores[request.deviceNamespace], store.deviceNamespace != nil else { throw V2Error.invalid }
        try await store.quiesceForRemoval()
        quiesced[request.deviceNamespace] = request.generation
    }
    func removeDerivedData(_ request: V2CleanupRequest) async throws -> V2CleanupReceipt {
        try request.validate()
        if let receipt = receipts[request.deviceNamespace], receipt.generation == request.generation { return receipt }
        guard quiesced[request.deviceNamespace] == request.generation,
            let store = stores[request.deviceNamespace]
        else {
            return try V2CleanupReceipt(generation: request.generation, owner: owner, result: .blocked, removedCount: 0)
        }
        do {
            let count = try await store.removeQuiescedDerivedData()
            let receipt = try V2CleanupReceipt(
                generation: request.generation, owner: owner, result: .complete, removedCount: Int64(count))
            receipts[request.deviceNamespace] = receipt
            return receipt
        } catch {
            return try V2CleanupReceipt(
                generation: request.generation, owner: owner, result: .retryable, removedCount: 0)
        }
    }
}
