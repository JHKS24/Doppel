import AndroidRelayCore
import Foundation

struct GatewayUpdateRoute: Sendable {
    let connection: GatewayConnection
    let bulk: BulkFileTransferWorker.Connect
}

actor GatewayCompanionUpdate {
    private let worker: BulkFileTransferWorker
    private let journal: FileTransferJournal
    private var resourceID: String?
    init(journal: FileTransferJournal = .application) {
        self.journal = journal
        worker = BulkFileTransferWorker(journal: journal)
    }
    private func offered(_ id: String) { resourceID = id.replacingOccurrences(of: "-", with: "") }
    func stage(
        _ artifact: CompanionUpdateArtifact, deviceID: String, route: GatewayUpdateRoute,
        offered: @escaping @Sendable (String) async throws -> Void = { _ in },
        progress: @escaping @Sendable (Int64, Int64) async throws -> Void = { _, _ in }
    ) async throws -> String {
        try artifact.manifest.validate()
        resourceID = nil
        let key = journal.key(device: deviceID, source: artifact.apkURL.standardizedFileURL.path + "|companionUpdate")
        if var previous = try journal.load(key, allowExpiredTerminal: true),
            ![.completed, .cancelled, .failed].contains(previous.phase),
            previous.sha256 != artifact.manifest.sha256 || previous.size != artifact.manifest.byteCount
        {
            let writer = try journal.access.begin(deviceID)
            defer { journal.access.end(deviceID, token: writer) }
            guard let connection = try await route.bulk(previous.id) else { throw V2Error.capabilityRequired }
            defer { connection.close() }
            try journal.access.bind(deviceID, token: writer) {
                connection.inbox.fail(DeviceStoreAccessError.removed)
                connection.close()
            }
            do {
                let status = try await connection.status(V2TransferCancel(transferID: previous.id))
                guard status.transferID == previous.id, status.size == previous.size,
                    status.sha256 == previous.sha256
                else { throw BulkTransferError.sourceChanged }
                switch status.state {
                case .completed: previous.phase = .completed
                case .cancelled: previous.phase = .cancelled
                case .expired, .failed: previous.phase = .failed
                default: throw BulkTransferError.checking(previous.id)
                }
            } catch BulkTransferError.remote(.not_found) {
                previous.phase = .cancelled
            }
            previous.updated = Date()
            try journal.save(previous, key: key)
        }
        if let previous = try journal.load(key, allowExpiredTerminal: true),
            [.completed, .cancelled, .failed].contains(previous.phase)
        {
            try journal.startNewUpload(device: deviceID, source: artifact.apkURL, purpose: .companionUpdate)
        }
        let resumingID = try journal.load(key)?.id
        do {
            try await upload(artifact, deviceID: deviceID, route: route, offered: offered, progress: progress)
        } catch BulkTransferError.cancelled {
            try Task.checkCancellation()
            guard let resumingID, let previous = try journal.load(key),
                previous.id == resumingID, previous.phase == .cancelled,
                previous.sha256 == artifact.manifest.sha256,
                previous.size == artifact.manifest.byteCount
            else { throw BulkTransferError.cancelled }
            try journal.startNewUpload(device: deviceID, source: artifact.apkURL, purpose: .companionUpdate)
            try await upload(artifact, deviceID: deviceID, route: route, offered: offered, progress: progress)
        } catch BulkTransferError.remote(.not_found) {
            guard let resumingID, let previous = try journal.load(key),
                previous.id == resumingID, previous.phase == .failed,
                previous.sha256 == artifact.manifest.sha256,
                previous.size == artifact.manifest.byteCount
            else { throw BulkTransferError.remote(.not_found) }
            try journal.startNewUpload(device: deviceID, source: artifact.apkURL, purpose: .companionUpdate)
            try await upload(artifact, deviceID: deviceID, route: route, offered: offered, progress: progress)
        }
        guard let resourceID else { throw V2Error.capabilityRequired }
        return resourceID
    }
    private func upload(
        _ artifact: CompanionUpdateArtifact, deviceID: String, route: GatewayUpdateRoute,
        offered: @escaping @Sendable (String) async throws -> Void,
        progress: @escaping @Sendable (Int64, Int64) async throws -> Void
    ) async throws {
        guard
            try await worker.upload(
                artifact.apkURL, device: deviceID, connect: route.bulk, purpose: .companionUpdate,
                resource: { id in
                    try await offered(id.replacingOccurrences(of: "-", with: ""))
                    await self.offered(id)
                }, progress: progress) != nil
        else { throw V2Error.capabilityRequired }
    }
}
