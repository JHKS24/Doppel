import AndroidRelayCore
import Foundation

enum FileTransferRecoveryFailure: Error, Equatable {
    case unknownTransport, unavailable, changedDevice, invalidCheckpoint, refused(FileTransferIssue)
}
struct RestoredFileTransferResult {
    var phase: FileTransferPhase
    var url: URL? = nil
    var registration: SavedMediaRegistration? = nil
}

struct FileTransferRestoration {
    let checkpoint: FileTransferCheckpoint
    var feature: ProductFeature { checkpoint.effectiveFeature }
    var receiving: Bool { checkpoint.stagingURL != nil }
    var source: URL { URL(fileURLWithPath: checkpoint.source) }
    var directory: URL? { checkpoint.stagingURL?.deletingLastPathComponent() }
    var file: ProductFile {
        ProductFile(
            id: checkpoint.id, name: checkpoint.name, size: checkpoint.size,
            sha256: checkpoint.sha256, mime: checkpoint.mime)
    }

    static func recoveryRoute(saved: V2Transport?, current: ProductConnectionMode) throws -> ProductConnectionMode {
        guard saved != nil else { throw FileTransferRecoveryFailure.unknownTransport }
        return current
    }
    @MainActor static func row(_ row: FileTransferWork) -> FileReceiveTransfer? {
        guard let checkpoint = row.checkpoint else { return nil }
        let plan = Self(checkpoint: checkpoint)
        var value = FileReceiveTransfer(
            id: row.id, itemID: "", name: checkpoint.name,
            totalBytes: checkpoint.size, destination: plan.receiving ? plan.directory : plan.source)
        value.direction = plan.receiving ? .receive : .send
        value.deviceID = row.deviceID
        value.completedBytes = row.confirmedBytes
        value.status = FileTransferRowStatus.current(
            phase: row.displayedPhase, resolved: true, reconciling: false,
            moving: row.phase == .transferring, confirming: false, total: row.preparedBytes,
            confirmed: row.confirmedBytes,
            issue: row.recoveryFailure == .unknownTransport
                ? .missingRoute : issue(row.failure, direction: value.direction))
        value.state = FileReceiveTransfer.state(value.status)
        if case .refused(let reason) = row.recoveryFailure { value.recoveryIssue = reason }
        if row.recoveryFailure == .changedDevice { value.recoveryIssue = .connectionChanged }
        if row.recoveryFailure == .unavailable { value.recoveryIssue = .stalled }
        value.savedURL = row.result ?? checkpoint.savedURL
        value.resumable = checkpoint.transport != nil
        value.running = row.displayedPhase == .transferring
        value.waiting = row.displayedPhase == .preparing
        value.updatedAt = row.updated
        value.registration = row.registration
        return value
    }
    private static func issue(_ failure: FileTransferWork.Failure?, direction: FileTransferDirection)
        -> FileTransferIssue?
    {
        switch failure {
        case nil: nil
        case .provider: .provider
        case .sourceChanged: .sourceChanged
        case .storage: direction == .send ? .phoneStorage : .stagingSpace
        case .expired: .expired
        case .permission: .permission
        case .corrupt: .verification
        case .notFound: .notFound
        case .busy: .busy
        case .transport: .other
        }
    }
}

extension InternetFileTransferService {
    func recover(
        _ row: FileTransferWork, cancel: Bool,
        progress: @escaping DirectFileTransferWorker.ProgressHandler,
        state: @escaping BulkFileTransferWorker.State
    ) async throws -> RestoredFileTransferResult {
        guard let checkpoint = row.checkpoint else { throw FileTransferRecoveryFailure.invalidCheckpoint }
        let plan = FileTransferRestoration(checkpoint: checkpoint)
        let session = try await session(row.deviceID, feature: plan.feature)
        guard session.peer.pairingID == checkpoint.device else { throw FileTransferRecoveryFailure.changedDevice }
        if cancel || row.phase == .cancelling || (row.phase == .checking && !plan.receiving) {
            let phase = try await session.reconcile(
                id: checkpoint.id, cancel: cancel || row.phase == .cancelling, feature: plan.feature)
            try await session.endpoint.validatePeer(session.peer)
            return .init(phase: phase)
        }
        if let directory = plan.directory {
            let result = try await session.receive(
                plan.file, into: directory, feature: plan.feature, progress: progress, state: state)
            return .init(phase: .completed, url: result.savedURL)
        }
        try await session.send(plan.source, folderToken: checkpoint.folderToken, progress: progress, state: state)
        return .init(phase: .completed)
    }
}

extension ProductRoot {
    func restoreFileTransfers() async {
        do {
            let devices = try pairings.value.devices.reduce(into: [String: String]()) { values, device in
                guard let id = device.deviceID, device.cleanupPending != true else { return }
                values[try RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID] = id
            }
            await transferQueue.restore(journal: .application, devices: devices)
            await reconcileFileCleanup(reload: false)
        } catch { transferQueue.failRestoration(.invalidPairing) }
    }

    func reconcileFileCleanup(reload: Bool = true) async {
        guard let device = service.mainDeviceID else { return }
        guard service.isConnected, let context = service.session else {
            transferQueue.reconcileCleanup(device: device, connection: nil)
            return
        }
        if reload {
            await transferQueue.restore(journal: .application, devices: [context.credentials.pairingID: device])
        }
        guard service.mainDeviceID == device, service.session === context, service.isConnected else { return }
        transferQueue.reconcileCleanup(device: device, connection: context.owner)
    }

    func restoreFileTransfer(_ row: FileTransferWork, cancel: Bool) async throws -> RestoredFileTransferResult {
        guard let checkpoint = row.checkpoint else { throw FileTransferRecoveryFailure.invalidCheckpoint }
        let transport = try FileTransferRestoration.recoveryRoute(
            saved: checkpoint.transport, current: service.activeTransport)
        guard service.status?.deviceID == row.deviceID, let device = pairings.main,
            try RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID == checkpoint.device
        else { throw FileTransferRecoveryFailure.changedDevice }
        let plan = FileTransferRestoration(checkpoint: checkpoint)
        guard (plan.feature == .files || plan.feature == .photos), service.allows(plan.feature) else {
            throw SharingError.disabled
        }
        let epoch = service.identityEpoch
        let profileID = device.id
        func validateOwner() throws {
            try Task.checkCancellation()
            guard service.identityEpoch == epoch, service.mainDeviceID == row.deviceID,
                let current = pairings.main, current.id == profileID, current.cleanupPending != true,
                try RelayPairingCredentials(device: current, commitFloor: { _ in }).pairingID == checkpoint.device
            else { throw FileTransferRecoveryFailure.changedDevice }
            guard service.allows(plan.feature) else { throw SharingError.disabled }
        }
        var result: RestoredFileTransferResult
        if checkpoint.needsRemoteCleanup {
            guard !cancel, let context = service.session, let directory = plan.directory else {
                throw FileTransferRecoveryFailure.unavailable
            }
            let worker = BulkFileTransferWorker.cleanup
            guard
                let received = try await worker.download(
                    plan.file, into: directory, device: checkpoint.device, feature: plan.feature,
                    connect: { try context.bulkConnection($0) },
                    publish: { _, _, _ in throw FileTransferRecoveryFailure.invalidCheckpoint })
            else { throw FileTransferRecoveryFailure.unavailable }
            result = .init(phase: received.cleanupPending ? .checking : .completed, url: received.savedURL)
        } else if transport == .local {
            guard service.activeTransport == .local, let sharing else { throw FileTransferRecoveryFailure.unavailable }
            if cancel || row.phase == .cancelling || (row.phase == .checking && !plan.receiving) {
                result = .init(
                    phase: try await sharing.reconcileFileTransfer(
                        id: checkpoint.id, cancel: cancel || row.phase == .cancelling, feature: plan.feature))
            } else if let directory = plan.directory {
                result = .init(
                    phase: .completed,
                    url: try await sharing.receivePrepared(
                        plan.file, into: directory, feature: plan.feature,
                        onProgress: { bytes in
                            self.transferQueue.recoveryProgress(row.id, bytes: bytes, total: checkpoint.size)
                        }))
            } else {
                try await sharing.sendFilesAndWait(
                    [plan.source], folderToken: checkpoint.folderToken, onFile: { _ in },
                    onProgress: { bytes, total in
                        await self.transferQueue.recoveryProgress(row.id, bytes: bytes, total: total)
                    })
                result = .init(phase: .completed)
            }
        } else {
            guard service.activeTransport == .mobileData else { throw FileTransferRecoveryFailure.unavailable }
            result = try await internetFiles.recover(
                row, cancel: cancel,
                progress: { update in
                    await self.transferQueue.recoveryProgress(
                        row.id, bytes: update.completedBytes, total: update.totalBytes)
                }, state: { _, _ in })
        }
        try validateOwner()
        if let url = result.url, checkpoint.mime.isPhotoOrVideoMIMEType {
            result.registration = await savedPhotos.recordAndWait(url, mime: checkpoint.mime, deviceID: row.deviceID)
        }
        try validateOwner()
        if !checkpoint.needsRemoteCleanup, let url = result.url, let origin = checkpoint.origin {
            recentContent.receiveQueue.receipts.recorded(
                FileReceiptKey(deviceID: row.deviceID, itemID: origin.item),
                revision: origin.revision, sha256: checkpoint.sha256, url: url)
        }
        if !plan.receiving, result.phase == .completed { recentContent.fileWasSent(plan.source, device: row.deviceID) }
        return result
    }
}
