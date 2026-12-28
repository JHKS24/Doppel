import AndroidRelayCore
import Foundation

struct QueuedFileTransferSession: Sendable {
    let peer: DirectFileTransferPeer
    let endpoint: DirectFileTransferEndpoint
    let worker: DirectFileTransferWorker

    func startNewUpload(source: URL, folderToken: String? = nil) async throws {
        try await worker.startNewUpload(source: source, folderToken: folderToken, peer: peer, endpoint: endpoint)
    }
    func send(
        _ source: URL, folderToken: String? = nil,
        progress: @escaping DirectFileTransferWorker.ProgressHandler = { _ in },
        state: @escaping BulkFileTransferWorker.State = { _, _ in }
    ) async throws {
        _ = try await worker.sendFile(
            source, folderToken: folderToken, peer: peer, endpoint: observing(state), onProgress: progress)
    }
    func receive(
        _ file: ProductFile, into directory: URL, feature: ProductFeature = .files,
        progress: @escaping DirectFileTransferWorker.ProgressHandler = { _ in },
        state: @escaping BulkFileTransferWorker.State = { _, _ in }
    ) async throws -> DirectFileReceiveResult {
        try await worker.receiveFile(
            file, into: directory, feature: feature, peer: peer, endpoint: observing(state), onProgress: progress)
    }
    func reconcile(id: String, cancel: Bool = false, feature: ProductFeature = .files) async throws -> FileTransferPhase
    {
        try await worker.reconcileFileTransfer(id: id, cancel: cancel, feature: feature, peer: peer, endpoint: endpoint)
    }
    private func observing(_ state: @escaping BulkFileTransferWorker.State) -> DirectFileTransferEndpoint {
        var result = endpoint
        result.transferState = { id, phase in
            if (try? await endpoint.validatePeer(peer)) != nil {
                await endpoint.transferState(id, phase)
            } else if phase != .paused {
                return
            }
            let validate = (phase == .paused ? endpoint.validatePublishedOwner : nil) ?? endpoint.validatePeer
            guard (try? await validate(peer)) != nil else { return }
            await state(id, phase)
        }
        return result
    }
}
