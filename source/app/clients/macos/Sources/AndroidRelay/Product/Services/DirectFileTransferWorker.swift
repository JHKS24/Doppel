import AndroidRelayCore
import CryptoKit
import Foundation

struct DirectFileTransferPeer: Equatable, Sendable {
    let generation: UUID
    let profileID: String
    let deviceID: String
    var pairingID: String? = nil
}

struct DirectFileTransferEndpoint: Sendable {
    var bulkValidatesPeer = false
    var bulkConnect: (@Sendable (String, DirectFileTransferPeer) async throws -> BulkTransferConnection?)? = nil
    var transferState: @Sendable (String, FileTransferPhase) async -> Void = { _, _ in }
    let request: @Sendable (ProductRequest, DirectFileTransferPeer) async throws -> ProductReply
    let validatePeer: @Sendable (DirectFileTransferPeer) async throws -> Void
    let publishReceivedFile:
        @Sendable (
            URL, URL, String, DirectFileTransferPeer
        ) async throws -> URL
    var validatePublishedOwner: (@Sendable (DirectFileTransferPeer) async throws -> Void)? = nil
    func openBulk(_ id: String, peer: DirectFileTransferPeer) async throws -> BulkTransferConnection? {
        try await validatePeer(peer)
        guard let base = try await bulkConnect?(id, peer) else { return nil }
        if bulkValidatesPeer { return base }
        return BulkTransferConnection(
            transport: base.transport, inbox: base.inbox,
            send: { bytes, kind in
                try await validatePeer(peer)
                try await base.send(bytes, kind)
                try await validatePeer(peer)
            }, close: base.close)
    }

}

struct DirectFileTransferProgressUpdate: Equatable, Sendable {
    enum Direction: Equatable, Sendable { case upload, download }

    let direction: Direction
    let fileName: String
    let completedBytes: Int64
    let totalBytes: Int64
}

struct DirectFileTransferMetrics: Equatable, Sendable {
    var protocolRequestCount = 0
    var payloadReadOperationCount = 0
    var payloadWriteOperationCount = 0
    var payloadReadBytes: Int64 = 0
    var payloadWriteBytes: Int64 = 0
    var chunkHashCount = 0
    var sourceDigestPassCount = 0
    var sourceDigestReadBytes: Int64 = 0
    var streamingVerificationBytes: Int64 = 0
    var finalVerificationDiskReadBytes: Int64 = 0
    var progressUpdateCount = 0
    var maximumBinaryBufferLimit = 0
}

struct DirectFileReceiveResult: Equatable, Sendable {
    let savedURL: URL
    let metrics: DirectFileTransferMetrics
    let cleanupPending: Bool
    init(savedURL: URL, metrics: DirectFileTransferMetrics, cleanupPending: Bool = false) {
        self.savedURL = savedURL
        self.metrics = metrics
        self.cleanupPending = cleanupPending
    }
}

actor DirectFileTransferWorker {
    private let bulk: BulkFileTransferWorker
    private let journal: FileTransferJournal
    init(journal: FileTransferJournal = .application) {
        self.journal = journal
        bulk = BulkFileTransferWorker(journal: journal)
    }
    func recoverDamagedMetadata() async throws -> Int { try await bulk.recoverDamagedMetadata() }
    typealias ProgressHandler = @Sendable (DirectFileTransferProgressUpdate) async -> Void

    func startNewUpload(
        source: URL, folderToken: String? = nil, peer: DirectFileTransferPeer, endpoint: DirectFileTransferEndpoint
    ) async throws {
        try await endpoint.validatePeer(peer)
        try journal.startNewUpload(
            device: peer.pairingID ?? (peer.profileID + ":" + peer.deviceID), source: source, folderToken: folderToken)
    }

    func reconcileFileTransfer(
        id: String, cancel: Bool, feature: ProductFeature = .files, peer: DirectFileTransferPeer,
        endpoint: DirectFileTransferEndpoint
    ) async throws -> FileTransferPhase {
        guard endpoint.bulkConnect != nil else { throw BulkTransferError.remote(.capability_required) }
        let phase = try await bulk.reconcile(
            id: id, device: peer.pairingID ?? (peer.profileID + ":" + peer.deviceID), cancel: cancel, feature: feature,
            connect: { id in try await endpoint.openBulk(id, peer: peer) }, state: endpoint.transferState)
        try await endpoint.validatePeer(peer)
        return phase
    }

    func sendFile(
        _ url: URL, folderToken: String? = nil,
        peer: DirectFileTransferPeer,
        endpoint: DirectFileTransferEndpoint,
        onProgress: @escaping ProgressHandler = { _ in }
    ) async throws -> DirectFileTransferMetrics {
        let device = peer.pairingID ?? (peer.profileID + ":" + peer.deviceID)
        let writer = try journal.access.begin(device)
        defer { journal.access.end(device, token: writer) }
        try Task.checkCancellation()
        try await endpoint.validatePeer(peer)
        if endpoint.bulkConnect != nil,
            let result = try await bulk.upload(
                url,
                device: peer.pairingID ?? (peer.profileID + ":" + peer.deviceID),
                connect: { id in try await endpoint.openBulk(id, peer: peer) }, folderToken: folderToken,
                state: endpoint.transferState,
                progress: { bytes, total in
                    await onProgress(
                        DirectFileTransferProgressUpdate(
                            direction: .upload, fileName: url.lastPathComponent, completedBytes: bytes,
                            totalBytes: total))
                })
        {
            try journal.access.check(device)
            try await (endpoint.validatePublishedOwner ?? endpoint.validatePeer)(peer)
            return result
        }
        guard url.isFileURL else { throw ProductError.invalidFile }
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw TransferContractError.notRegularFile
        }

        var metrics = DirectFileTransferMetrics()
        var progressGate = DirectFileTransferProgressGate()
        let transferName = try SharingContract.transferName(url.lastPathComponent)
        let digest = try FileDigest.read(url)
        metrics.sourceDigestPassCount = 1
        metrics.sourceDigestReadBytes = digest.byteCount
        metrics.maximumBinaryBufferLimit = Int(
            min(
                Int64(FileDigest.readChunkByteCount), digest.byteCount
            ))
        try Task.checkCancellation()
        try await endpoint.validatePeer(peer)

        let transferID = UUID().uuidString.lowercased()
        metrics.protocolRequestCount += 1
        var fields = [
            "id": transferID, "name": transferName, "size": String(digest.byteCount),
            "sha256": digest.sha256, "mime": FileTransferMetadata.mimeType(for: url),
        ]
        fields["folderToken"] = folderToken
        let offer: ProductReceipt = try await request(
            action: folderToken == nil ? "offer" : "offerInFolder",
            parameters: fields,
            peer: peer,
            endpoint: endpoint
        )
        var progress = try ProductTransferProgress(
            uploadID: transferID, totalBytes: digest.byteCount, offer: offer)

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: progress.validatedFileOffset())
        while !progress.isComplete {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: progress.nextChunkByteCount) ?? Data()
            guard !data.isEmpty else { throw ProductError.invalidFile }
            metrics.payloadReadOperationCount += 1
            metrics.payloadReadBytes += Int64(data.count)
            metrics.maximumBinaryBufferLimit = max(metrics.maximumBinaryBufferLimit, data.count)

            let checksum = SHA256.hash(data: data)
                .map { String(format: "%02x", $0) }
                .joined()
            metrics.chunkHashCount += 1
            metrics.protocolRequestCount += 1
            let receipt: ProductReceipt = try await request(
                action: "put",
                parameters: [
                    "id": transferID,
                    "offset": String(progress.offset),
                    "data": data.base64EncodedString(),
                    "sha256": checksum,
                ],
                peer: peer,
                endpoint: endpoint
            )
            try progress.acceptUploadReceipt(receipt, sentByteCount: data.count)
            if progressGate.shouldPublish(completedBytes: progress.offset, totalBytes: progress.totalBytes) {
                metrics.progressUpdateCount += 1
                await onProgress(
                    DirectFileTransferProgressUpdate(
                        direction: .upload,
                        fileName: url.lastPathComponent,
                        completedBytes: progress.offset,
                        totalBytes: progress.totalBytes
                    ))
            }
        }

        metrics.protocolRequestCount += 1
        await endpoint.transferState(transferID, .checking)
        let finished: ProductReceipt
        do {
            finished = try await request(
                action: "finish", parameters: ["id": transferID], peer: peer, endpoint: endpoint)
        } catch {
            do { finished = try await legacyStatus(transferID, peer: peer, endpoint: endpoint) } catch {
                throw BulkTransferError.checking(transferID)
            }
        }
        do { try progress.validateFinishedReceipt(finished) } catch { throw BulkTransferError.checking(transferID) }
        await endpoint.transferState(transferID, .completed)
        if progressGate.shouldPublish(completedBytes: progress.offset, totalBytes: progress.totalBytes) {
            metrics.progressUpdateCount += 1
            await onProgress(
                DirectFileTransferProgressUpdate(
                    direction: .upload,
                    fileName: url.lastPathComponent,
                    completedBytes: progress.offset,
                    totalBytes: progress.totalBytes
                ))
        }
        try await (endpoint.validatePublishedOwner ?? endpoint.validatePeer)(peer)
        return metrics
    }

    func receiveFile(
        _ file: ProductFile,
        into directory: URL,
        feature: ProductFeature = .files,
        peer: DirectFileTransferPeer,
        endpoint: DirectFileTransferEndpoint,
        onProgress: @escaping ProgressHandler = { _ in }
    ) async throws -> DirectFileReceiveResult {
        let device = peer.pairingID ?? (peer.profileID + ":" + peer.deviceID)
        let writer = try journal.access.begin(device)
        defer { journal.access.end(device, token: writer) }
        try Task.checkCancellation()
        try await endpoint.validatePeer(peer)
        if endpoint.bulkConnect != nil,
            let result = try await bulk.download(
                file, into: directory,
                device: peer.pairingID ?? (peer.profileID + ":" + peer.deviceID), feature: feature,
                connect: { id in try await endpoint.openBulk(id, peer: peer) },
                publish: { staged, destination, name in
                    try await endpoint.publishReceivedFile(staged, destination, name, peer)
                }, state: endpoint.transferState,
                progress: { bytes, total in
                    await onProgress(
                        DirectFileTransferProgressUpdate(
                            direction: .download, fileName: file.name, completedBytes: bytes, totalBytes: total))
                })
        {
            try journal.access.check(device)
            return result
        }
        var progress = try ProductTransferProgress(downloadID: file.id, totalBytes: file.size)
        var metrics = DirectFileTransferMetrics()
        var progressGate = DirectFileTransferProgressGate()
        let scope = directory.startAccessingSecurityScopedResource()
        defer { if scope { directory.stopAccessingSecurityScopedResource() } }

        try ReceivedFileCommit.preflight(directory: directory)
        let staging = directory.appendingPathComponent(".android-relay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: staging,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: staging) }
        let partial = staging.appendingPathComponent("body.part")
        guard
            FileManager.default.createFile(
                atPath: partial.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        else { throw ProductError.invalidFile }

        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        var wholeFileHash = SHA256()
        while !progress.isComplete {
            try Task.checkCancellation()
            let length = progress.nextChunkByteCount
            metrics.protocolRequestCount += 1
            let chunk: ProductChunk = try await request(
                action: "get",
                parameters: [
                    "id": file.id,
                    "offset": String(progress.offset),
                    "length": String(length),
                ],
                peer: peer,
                endpoint: endpoint
            )
            try progress.acceptDownloadChunk(chunk, requestedByteCount: length)
            metrics.chunkHashCount += 1
            metrics.maximumBinaryBufferLimit = max(
                metrics.maximumBinaryBufferLimit,
                chunk.data.count
            )

            wholeFileHash.update(data: chunk.data)
            metrics.streamingVerificationBytes += Int64(chunk.data.count)
            try handle.write(contentsOf: chunk.data)
            metrics.payloadWriteOperationCount += 1
            metrics.payloadWriteBytes += Int64(chunk.data.count)
            if progressGate.shouldPublish(completedBytes: progress.offset, totalBytes: progress.totalBytes) {
                metrics.progressUpdateCount += 1
                await onProgress(
                    DirectFileTransferProgressUpdate(
                        direction: .download,
                        fileName: file.name,
                        completedBytes: progress.offset,
                        totalBytes: progress.totalBytes
                    ))
            }
        }
        try handle.synchronize()
        try handle.close()

        let stored = try partial.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
        ])
        guard stored.isRegularFile == true,
            stored.isSymbolicLink != true,
            stored.fileSize.flatMap({ Int64(exactly: $0) }) == file.size
        else { throw ProductError.hashMismatch }

        let digest = wholeFileHash.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
        guard progress.isComplete, digest == file.sha256 else { throw ProductError.hashMismatch }
        try Task.checkCancellation()
        let savedURL = try await endpoint.publishReceivedFile(
            partial, directory, file.name, peer
        )

        metrics.protocolRequestCount += 1
        var cleanupPending = false
        do {
            let acknowledgement: ProductReceipt = try await request(
                action: "ackFile", parameters: ["id": file.id], peer: peer, endpoint: endpoint)
            try progress.validateAcknowledgement(acknowledgement)
        } catch { cleanupPending = true }
        if progressGate.shouldPublish(completedBytes: progress.offset, totalBytes: progress.totalBytes) {
            metrics.progressUpdateCount += 1
            await onProgress(
                DirectFileTransferProgressUpdate(
                    direction: .download,
                    fileName: file.name,
                    completedBytes: progress.offset,
                    totalBytes: progress.totalBytes
                ))
        }
        try await (endpoint.validatePublishedOwner ?? endpoint.validatePeer)(peer)
        return DirectFileReceiveResult(savedURL: savedURL, metrics: metrics, cleanupPending: cleanupPending)
    }

    func legacyStatus(_ transferID: String, peer: DirectFileTransferPeer, endpoint: DirectFileTransferEndpoint)
        async throws -> ProductReceipt
    {
        let value: ProductReceipt = try await request(
            action: "transferStatus", parameters: ["id": transferID], peer: peer, endpoint: endpoint)
        guard value.id == transferID else { throw ProductTransferProgressError.invalidReceipt }
        return value
    }

    private func request<T: Decodable & Sendable>(
        action: String,
        parameters: [String: String],
        peer: DirectFileTransferPeer,
        endpoint: DirectFileTransferEndpoint,
        as type: T.Type = T.self
    ) async throws -> T {
        try Task.checkCancellation()
        let reply = try await endpoint.request(
            ProductRequest(
                action: action,
                parameters: parameters,
                target: peer.deviceID
            ), peer)
        try Task.checkCancellation()
        return try reply.decode(type)
    }
}

private struct DirectFileTransferProgressGate: Sendable {
    static let minimumByteStep: Int64 = 256 * 1_024
    private var lastPublishedBytes: Int64?

    mutating func shouldPublish(completedBytes: Int64, totalBytes: Int64) -> Bool {
        guard completedBytes >= 0, completedBytes <= totalBytes else { return false }
        guard completedBytes != lastPublishedBytes else { return false }
        let shouldPublish =
            lastPublishedBytes == nil || completedBytes == totalBytes
            || completedBytes - (lastPublishedBytes ?? 0) >= Self.minimumByteStep
        if shouldPublish { lastPublishedBytes = completedBytes }
        return shouldPublish
    }
}
