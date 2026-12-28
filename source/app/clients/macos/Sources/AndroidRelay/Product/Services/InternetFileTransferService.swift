import AndroidRelayCore
import Foundation

@MainActor final class InternetFileTransferService {
    typealias Acquire = @MainActor (String, ProductFeature) async throws -> QueuedFileTransferSession
    private let acquire: Acquire
    init(acquire: @escaping Acquire) { self.acquire = acquire }
    init(acquire: @escaping @MainActor (String) async throws -> QueuedFileTransferSession) {
        self.acquire = { device, _ in try await acquire(device) }
    }

    func send(
        _ source: URL, device: String, newSend: Bool = false, folderToken: String? = nil,
        progress: @escaping DirectFileTransferWorker.ProgressHandler = { _ in },
        state: @escaping BulkFileTransferWorker.State = { _, _ in }
    ) async throws {
        let session = try await session(device)
        try await FileTransferSession.upload(
            newSend: newSend,
            startNew: {
                try await session.startNewUpload(source: source, folderToken: folderToken)
            }
        ) {
            try await session.send(source, folderToken: folderToken, progress: progress, state: state)
        }
    }
    func receive(
        _ file: ProductFile, into directory: URL, device: String, feature: ProductFeature = .files,
        progress: @escaping DirectFileTransferWorker.ProgressHandler = { _ in },
        state: @escaping BulkFileTransferWorker.State = { _, _ in }
    ) async throws -> DirectFileReceiveResult {
        let session = try await session(device, feature: feature)
        let result = try await session.receive(
            file, into: directory, feature: feature, progress: progress, state: state)
        if let owner = session.endpoint.validatePublishedOwner {
            try await owner(session.peer)
        } else {
            try await session.endpoint.validatePeer(session.peer)
        }
        return result
    }
    func reconcile(id: String, device: String, cancel: Bool, feature: ProductFeature = .files) async throws
        -> FileTransferPhase
    {
        let session = try await session(device, feature: feature)
        let phase = try await session.reconcile(id: id, cancel: cancel, feature: feature)
        try await session.endpoint.validatePeer(session.peer)
        return phase
    }
    func session(_ device: String, feature: ProductFeature = .files) async throws -> QueuedFileTransferSession {
        let value = try await acquire(device, feature)
        guard value.peer.deviceID == device else { throw ProductError.changedDevice }
        try await value.endpoint.validatePeer(value.peer)
        return value
    }
}

extension FileTransferSession {
    private func internetState(_ attempt: FileTransferAttempt, generation: UUID) -> BulkFileTransferWorker.State {
        { id, phase in
            await MainActor.run {
                if phase == .paused && attempt.backendID == id {
                    guard (try? self.validatePublishedOwner()) != nil else { return }
                } else {
                    guard (try? self.validate()) != nil, self.root.mobileData.connectionGeneration == generation else {
                        return
                    }
                }
                attempt.observed(id: id, phase: phase)
            }
        }
    }

    func sendInternet(_ url: URL, attempt: FileTransferAttempt) async throws {
        try validate()
        let generation = root.mobileData.connectionGeneration
        try await root.internetFiles.send(
            url, device: peer.deviceID, newSend: attempt.backendID == nil, folderToken: folderToken,
            progress: { update in
                await MainActor.run {
                    guard (try? self.validate()) != nil, self.root.mobileData.connectionGeneration == generation else {
                        return
                    }
                    attempt.sent(update.completedBytes, of: update.totalBytes)
                }
            },
            state: internetState(attempt, generation: generation))
        try validatePublishedOwner()
    }
    func receiveInternet(_ file: ProductFile, into directory: URL, attempt: FileTransferAttempt) async throws -> URL {
        try validate()
        let generation = root.mobileData.connectionGeneration
        let result = try await root.internetFiles.receive(
            file, into: directory, device: peer.deviceID, feature: feature,
            progress: { update in
                await MainActor.run {
                    guard (try? self.validate()) != nil, self.root.mobileData.connectionGeneration == generation else {
                        return
                    }
                    attempt.progress(update.completedBytes)
                }
            },
            state: internetState(attempt, generation: generation))
        try validatePublishedOwner()
        if file.mime.isPhotoOrVideoMIMEType {
            attempt.registration = await root.savedPhotos.recordAndWait(
                result.savedURL, mime: file.mime, deviceID: peer.deviceID)
        }
        try validatePublishedOwner()
        return result.savedURL
    }

    private func validatePublishedOwner() throws {
        try Task.checkCancellation()
        guard root.service.identityEpoch == identityEpoch,
            root.service.mainDeviceID == peer.deviceID, let device = root.pairings.main,
            device.id == peer.profileID, device.cleanupPending != true
        else { throw ProductError.changedDevice }
        let policy = root.service.preferences.policy
        guard policy.connectionPermitted, policy.permits(feature) else { throw ProductError.remote("disabled") }
    }
}
