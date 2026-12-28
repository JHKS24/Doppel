import AndroidRelayCore
import CryptoKit
import Darwin
import Foundation

actor BulkFileTransferWorker {
    typealias Connect = @Sendable (String) async throws -> BulkTransferConnection?
    typealias State = @Sendable (String, FileTransferPhase) async -> Void
    private var active: Set<String> = []
    private let journal: FileTransferJournal
    static let cleanup = BulkFileTransferWorker()
    private let sweep: @Sendable () throws -> Void
    private var recovered = false
    private var recoveryError: (any Error)?
    init(journal: FileTransferJournal = .application, sweep: (@Sendable () throws -> Void)? = nil) {
        self.journal = journal
        self.sweep = sweep ?? { try journal.sweep() }
    }
    func recoverDamagedMetadata() throws -> Int {
        guard active.isEmpty else { throw BulkTransferError.remote(.busy) }
        let count = try journal.quarantineDamagedMetadata()
        try sweep()
        recoveryError = nil
        recovered = true
        return count
    }
    private func recoverOnce() {
        guard !recovered || recoveryError != nil else { return }
        recovered = true
        do {
            try sweep()
            recoveryError = nil
        } catch { recoveryError = error }
    }

    func reconcile(
        id: String, device: String, cancel: Bool, feature: ProductFeature = .files, connect: Connect,
        state: @escaping State = { _, _ in }
    ) async throws -> FileTransferPhase {
        recoverOnce()
        let writer = try journal.access.begin(device)
        defer { journal.access.end(device, token: writer) }
        if let recoveryError { throw recoveryError }
        guard let saved = try journal.find(device: device, transferID: id) else {
            throw BulkTransferError.remote(.not_found)
        }
        guard active.insert(saved.key).inserted else { throw BulkTransferError.remote(.busy) }
        defer { active.remove(saved.key) }
        var checkpoint = saved.value
        guard checkpoint.effectiveFeature == feature else { throw BulkTransferError.sourceChanged }
        if let url = checkpoint.savedURL, try FileDigest.read(url).sha256 == checkpoint.sha256 {
            return .completed
        }
        guard let connection = try await connect(id) else { throw BulkTransferError.remote(.capability_required) }
        defer { connection.close() }
        try journal.access.bind(device, token: writer) {
            connection.inbox.fail(DeviceStoreAccessError.removed)
            connection.close()
        }
        if cancel {
            checkpoint.phase = .cancelling
            try journal.save(checkpoint, key: saved.key)
            await state(id, .cancelling)
        }
        do {
            do {
                let status =
                    try await
                    (cancel
                    ? connection.status(V2TransferCancel(transferID: id))
                    : connection.status(V2TransferStatusRequest(transferID: id)))
                guard status.size == checkpoint.size, status.sha256 == checkpoint.sha256 else {
                    throw BulkTransferError.sourceChanged
                }
                switch status.state {
                case .completed: checkpoint.phase = checkpoint.stagingURL == nil ? .completed : .checking
                case .cancelled: checkpoint.phase = .cancelled
                case .expired, .failed: checkpoint.phase = .failed
                case .committing: checkpoint.phase = .checking
                case .offered, .receiving, .paused: checkpoint.phase = cancel ? .cancelling : .paused
                }
                checkpoint.offset = status.durableOffset
            } catch BulkTransferError.remote(.not_found) where cancel {
                checkpoint.phase = .cancelled
            }
            checkpoint.updated = Date()
            try journal.save(checkpoint, key: saved.key)
            if checkpoint.phase == .cancelled, let staging = checkpoint.stagingURL,
                FileManager.default.fileExists(atPath: staging.path)
            {
                try FileManager.default.removeItem(at: staging)
            }
            if checkpoint.phase == .cancelled, checkpoint.stagingURL != nil {
                journal.retireOtherDownloads(checkpoint, keeping: saved.key)
            }
            await state(id, checkpoint.phase)
            return checkpoint.phase
        } catch {
            if case BulkTransferError.remote(let code) = error, [.space, .name_taken, .folder_missing].contains(code),
                !cancel
            {
                checkpoint.phase = .failed
                try journal.save(checkpoint, key: saved.key)
                await state(id, .failed)
            }
            if cancel {
                await state(id, .cancelling)
                throw BulkTransferError.cancellationPending(id)
            }
            throw error
        }
    }

    func upload(
        _ url: URL, device: String, connect: Connect,
        purpose: V2TransferPurpose = .file, folderToken: String? = nil,
        resource: @escaping @Sendable (String) async throws -> Void = { _ in },
        state: @escaping State = { _, _ in },
        progress: @escaping @Sendable (Int64, Int64) async throws -> Void = { _, _ in }
    ) async throws -> DirectFileTransferMetrics? {
        recoverOnce()
        let writer = try journal.access.begin(device)
        defer { journal.access.end(device, token: writer) }
        let key = journal.uploadKey(device: device, source: url, purpose: purpose, folderToken: folderToken)
        guard active.insert(key).inserted else { throw BulkTransferError.remote(.busy) }
        defer { active.remove(key) }
        let previous = try journal.load(key)
        let id = previous?.id ?? UUID().uuidString.lowercased()
        try await resource(id)
        guard var connection = try await connect(id) else {
            if previous != nil { throw BulkTransferError.remote(.capability_required) }
            return nil
        }
        defer { connection.close() }
        if let recoveryError { throw recoveryError }
        func bind(_ connection: BulkTransferConnection) throws {
            try journal.access.bind(device, token: writer) {
                connection.inbox.fail(DeviceStoreAccessError.removed)
                connection.close()
            }
        }
        try bind(connection)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let transferName = try SharingContract.transferName(url.lastPathComponent)
        let digest: FileDigest
        do {
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
                throw TransferContractError.notRegularFile
            }
            await state(id, .preparing)
            digest = try FileDigest.read(url)
            if let previous, previous.sha256 != digest.sha256 || previous.size != digest.byteCount {
                throw BulkTransferError.sourceChanged
            }
        } catch {
            if var previous, [.preparing, .transferring, .paused].contains(previous.phase),
                !(error is CancellationError)
            {
                guard error as? BulkTransferError == .sourceChanged else {
                    if previous.phase == .transferring {
                        previous.phase = .paused
                        try journal.save(previous, key: key)
                    }
                    await state(id, .paused)
                    throw error
                }
                previous.phase = .failed
                try journal.save(previous, key: key)
                await state(id, .failed)
                _ = try? await connection.status(V2TransferCancel(transferID: id))
            }
            throw error
        }
        var checkpoint =
            previous
            ?? FileTransferCheckpoint(
                id: id, device: device, source: url.standardizedFileURL.path,
                name: transferName, size: digest.byteCount, sha256: digest.sha256,
                mime: FileTransferMetadata.mimeType(for: url))
        checkpoint.purpose = purpose
        checkpoint.folderToken = folderToken
        checkpoint.transport = connection.transport
        var metrics = DirectFileTransferMetrics()
        metrics.sourceDigestPassCount = 1
        metrics.sourceDigestReadBytes = digest.byteCount
        try journal.save(checkpoint, key: key)
        func rejected(_ reason: ProductDiagnostics.BulkReceiptRejection) -> BulkTransferError {
            ProductDiagnostics.shared.recordBulkReceiptRejection(reason)
            return .invalidAcknowledgement
        }
        func verified(_ status: V2TransferStatus) throws {
            guard status.transferID == id, status.size == checkpoint.size, status.sha256 == checkpoint.sha256
            else { throw rejected(.metadata) }
            guard status.windowBytes % 32768 == 0 else { throw rejected(.window) }
            guard status.durableOffset == status.size || status.durableOffset % 32768 == 0,
                status.state != .completed || status.durableOffset == checkpoint.size
            else { throw rejected(.offset) }
        }
        do {
            var status: V2TransferStatus
            if checkpoint.phase == .cancelling {
                let cancellation = try await connection.status(V2TransferCancel(transferID: id))
                try verified(cancellation)
                if cancellation.state == .completed {
                    checkpoint.phase = .completed
                } else if cancellation.state == .cancelled {
                    checkpoint.phase = .cancelled
                }
                try journal.save(checkpoint, key: key)
                await state(id, checkpoint.phase)
                if checkpoint.phase == .completed { return metrics }
                if checkpoint.phase == .cancelled { throw BulkTransferError.cancelled }
                throw BulkTransferError.cancellationPending(id)
            }
            var existing: V2TransferStatus?
            if previous != nil {
                metrics.protocolRequestCount += 1
                do {
                    existing = try await connection.status(V2TransferStatusRequest(transferID: id))
                } catch BulkTransferError.remote(.not_found) where checkpoint.phase == .preparing {
                    connection.close()
                    guard let fresh = try await connect(id) else {
                        throw BulkTransferError.remote(.capability_required)
                    }
                    connection = fresh
                    try bind(connection)
                    checkpoint.transport = connection.transport
                }
            }
            if let existing {
                if [.completed, .cancelled].contains(existing.state) {
                    status = existing
                } else {
                    try verified(existing)
                    status = try await connection.status(
                        V2TransferResume(
                            transferID: id, size: checkpoint.size,
                            sha256: checkpoint.sha256, transport: connection.transport),
                        excludingBindingID: existing.bindingID)
                    metrics.protocolRequestCount += 1
                }
            } else {
                status = try await connection.status(
                    V2TransferOffer(
                        transferID: id, purpose: purpose,
                        size: checkpoint.size, sha256: checkpoint.sha256, chunkBytes: 32768, windowBytes: 262144,
                        transport: connection.transport, name: checkpoint.name, mime: checkpoint.mime,
                        folderToken: folderToken))
                metrics.protocolRequestCount += 1
            }
            try verified(status)
            if status.state == .cancelled {
                checkpoint.offset = status.durableOffset
                checkpoint.phase = .cancelled
                try journal.save(checkpoint, key: key)
                await state(id, .cancelled)
                throw BulkTransferError.cancelled
            }
            if status.state == .expired { throw BulkTransferError.remote(.expired) }
            if status.state == .failed { throw BulkTransferError.remote(.corrupt) }
            if status.state == .completed {
                checkpoint.offset = status.durableOffset
                checkpoint.phase = .completed
                try journal.save(checkpoint, key: key)
                try await progress(checkpoint.size, checkpoint.size)
                metrics.progressUpdateCount += 1
                await state(id, .completed)
                return metrics
            }
            guard status.state == .receiving, let binding = status.bindingID else {
                throw BulkTransferError.checking(id)
            }
            checkpoint.offset = status.durableOffset
            checkpoint.phase = .transferring
            try journal.save(checkpoint, key: key)
            await state(id, .transferring)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try await progress(checkpoint.offset, checkpoint.size)
            metrics.progressUpdateCount += 1
            var sent = checkpoint.offset
            try handle.seek(toOffset: UInt64(sent))
            var lastProgress = ContinuousClock.now
            var lastAdvance = ContinuousClock.now
            var lastJournalSave = ContinuousClock.now
            var lastJournalOffset = checkpoint.offset
            var supersededReceipts = 0
            func discardSupersededReceipt() throws {
                guard supersededReceipts < 24 else { throw rejected(.binding) }
                supersededReceipts += 1
            }
            while checkpoint.offset < checkpoint.size {
                let end = min(checkpoint.size, checkpoint.offset + status.windowBytes)
                while sent < end {
                    try Task.checkCancellation()
                    let count = Int(min(32768, end - sent))
                    let bytes = try handle.read(upToCount: count) ?? Data()
                    guard bytes.count == count else { throw CocoaError(.fileReadUnknown) }
                    let header = try V2BulkHeader(
                        transferID: id, offset: UInt64(sent), length: UInt32(count),
                        sha256: Data(SHA256.hash(data: bytes)))
                    try await connection.send(header.encodeRecord(payload: bytes), .bulk)
                    sent += Int64(count)
                    metrics.payloadReadBytes += Int64(count)
                    metrics.payloadReadOperationCount += 1
                    metrics.chunkHashCount += 1
                    metrics.maximumBinaryBufferLimit = max(
                        metrics.maximumBinaryBufferLimit, Int(sent - checkpoint.offset))
                }
                let ack: V2TransferAck
                let deadline = ContinuousClock.now.advanced(by: .seconds(10))
                do {
                    while true {
                        guard ContinuousClock.now < deadline else { throw BulkTransferError.timedOut }
                        let remaining = ContinuousClock.now.duration(to: deadline).components
                        let record = try await connection.inbox.next(
                            timeout: Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
                        if let receipt = record.message as? V2TransferAck {
                            guard receipt.transferID == id else { throw rejected(.metadata) }
                            if receipt.bindingID != binding {
                                try discardSupersededReceipt()
                                continue
                            }
                            ack = receipt
                            break
                        }
                        if let receipt = record.message as? V2TransferStatus {
                            guard receipt.transferID == id else { throw rejected(.metadata) }
                            if let old = receipt.bindingID, old != binding {
                                try discardSupersededReceipt()
                                continue
                            }
                            try verified(receipt)
                            guard receipt.windowBytes == status.windowBytes else { throw rejected(.window) }
                            guard receipt.durableOffset <= sent else { throw rejected(.offset) }
                            guard [.receiving, .paused].contains(receipt.state) else { throw rejected(.kind) }
                            try discardSupersededReceipt()
                            continue
                        }
                        throw rejected(.kind)
                    }
                } catch BulkTransferError.timedOut {
                    _ = try await connection.status(V2TransferStatusRequest(transferID: id))
                    throw BulkTransferError.paused
                }
                guard ack.durableOffset >= checkpoint.offset, ack.durableOffset <= sent,
                    ack.durableOffset <= checkpoint.size,
                    ack.durableOffset == checkpoint.size || ack.durableOffset % 32768 == 0
                else { throw rejected(.offset) }
                guard ack.windowBytes == status.windowBytes else { throw rejected(.window) }
                if ack.durableOffset > checkpoint.offset { lastAdvance = .now }
                guard lastAdvance.duration(to: .now) < .seconds(10) else { throw BulkTransferError.paused }
                checkpoint.offset = ack.durableOffset
                checkpoint.updated = Date()
                if checkpoint.offset - lastJournalOffset >= 4 * 1024 * 1024
                    || lastJournalSave.duration(to: .now) >= .seconds(1)
                {
                    try journal.save(checkpoint, key: key)
                    lastJournalOffset = checkpoint.offset
                    lastJournalSave = .now
                }
                if lastProgress.duration(to: .now) >= .milliseconds(100) || checkpoint.offset == checkpoint.size {
                    try await progress(checkpoint.offset, checkpoint.size)
                    metrics.progressUpdateCount += 1
                    lastProgress = .now
                }
            }
            checkpoint.phase = .checking
            try journal.save(checkpoint, key: key)
            await state(id, .checking)
            let completed: V2TransferStatus
            do {
                completed = try await connection.status(V2TransferCommit(transferID: id, bindingID: binding))
            } catch BulkTransferError.remote(let code) where code != .unavailable {
                throw BulkTransferError.remote(code)
            } catch {
                do {
                    completed = try await connection.status(V2TransferStatusRequest(transferID: id))
                } catch BulkTransferError.remote(let code) where [.space, .name_taken, .folder_missing].contains(code) {
                    throw BulkTransferError.remote(code)
                } catch { throw BulkTransferError.checking(id) }
            }
            try verified(completed)
            guard completed.state == .completed else { throw BulkTransferError.checking(id) }
            checkpoint.phase = .completed
            try journal.save(checkpoint, key: key)
            await state(id, .completed)
            return metrics
        } catch {
            if error is CancellationError || Task.isCancelled {
                checkpoint.phase = .cancelling
                try journal.save(checkpoint, key: key)
                let cancelled = await Task.detached { [connection] in
                    try? await connection.status(V2TransferCancel(transferID: id))
                }.value
                if cancelled?.state == .completed {
                    checkpoint.phase = .completed
                } else if cancelled?.state == .cancelled {
                    checkpoint.phase = .cancelled
                }
                try journal.save(checkpoint, key: key)
                await state(id, checkpoint.phase)
                if checkpoint.phase == .completed { return metrics }
                if checkpoint.phase == .cancelling { throw BulkTransferError.cancellationPending(id) }
                throw BulkTransferError.cancelled
            }
            if error as? BulkTransferError == .sourceChanged {
                checkpoint.phase = .failed
            } else if case BulkTransferError.remote(let code) = error, ![.unavailable, .busy].contains(code) {
                checkpoint.phase = .failed
            } else if ![.checking, .preparing, .cancelled, .cancelling].contains(checkpoint.phase) {
                checkpoint.phase = .paused
            }
            try journal.save(checkpoint, key: key)
            await state(id, checkpoint.phase)
            throw error
        }
    }

    func download(
        _ file: ProductFile, into directory: URL, device: String, feature: ProductFeature = .files, connect: Connect,
        publish: @Sendable (URL, URL, String) async throws -> URL,
        state: @escaping State = { _, _ in }, progress: @escaping @Sendable (Int64, Int64) async -> Void = { _, _ in }
    ) async throws -> DirectFileReceiveResult? {
        recoverOnce()
        let writer = try journal.access.begin(device)
        defer { journal.access.end(device, token: writer) }
        guard feature == .files || (feature == .photos && file.mime.isPhotoOrVideoMIMEType) else {
            throw BulkTransferError.remote(.permission)
        }
        let key = journal.key(device: device, source: file.id + directory.standardizedFileURL.path)
        let saved = try journal.load(key, allowExpiredTerminal: true)
        let previous = saved?.phase == .failed ? nil : saved
        if let previous { guard previous.effectiveFeature == feature else { throw BulkTransferError.sourceChanged } }
        guard let connection = try await connect(file.id) else {
            if previous != nil { throw BulkTransferError.remote(.capability_required) }
            return nil
        }
        if let recoveryError {
            connection.close()
            throw recoveryError
        }
        defer { connection.close() }
        try journal.access.bind(device, token: writer) {
            connection.inbox.fail(DeviceStoreAccessError.removed)
            connection.close()
        }
        var checkpoint =
            previous
            ?? FileTransferCheckpoint(
                id: file.id, device: device, source: file.id,
                name: file.name, size: file.size, sha256: file.sha256, mime: file.mime, feature: feature)
        checkpoint.origin = FileTransferOrigin.current ?? checkpoint.origin
        let staging = directory.appendingPathComponent(".android-relay-" + key, isDirectory: true)
        var metrics = DirectFileTransferMetrics()
        func receiveRemaining(_ bound: V2TransferStatus, binding: String, handle: FileHandle?) async throws {
            var accepted = bound.durableOffset
            var pending: [Int64: Int] = [:]
            var lastFlush = ContinuousClock.now
            var lastProgress = ContinuousClock.now
            func shouldPublishProgress() -> Bool {
                if handle != nil && (lastProgress.duration(to: .now) >= .milliseconds(100) || accepted == file.size) {
                    metrics.progressUpdateCount += 1
                    lastProgress = .now
                    return true
                }
                return false
            }
            var lastAdvance = ContinuousClock.now
            func flush() throws -> V2TransferAck? {
                var next = accepted
                while let length = pending[next] { next += Int64(length) }
                guard next > accepted else { return nil }
                if let handle {
                    try handle.synchronize()
                    checkpoint.offset = next
                    checkpoint.updated = Date()
                    try journal.save(checkpoint, key: key)
                }
                accepted = next
                pending = pending.filter { $0.key >= next }
                lastFlush = .now
                lastAdvance = .now
                return try V2TransferAck(
                    transferID: file.id, bindingID: binding, durableOffset: next, windowBytes: bound.windowBytes)
            }
            while accepted < file.size {
                try Task.checkCancellation()
                guard lastAdvance.duration(to: .now) < .seconds(10) else { throw BulkTransferError.paused }
                let record: V2OpenedRecord
                do {
                    record = try await connection.inbox.next(timeout: pending.isEmpty ? 10 : 0.1)
                } catch BulkTransferError.timedOut {
                    if !pending.isEmpty {
                        if let ack = try flush() {
                            try await connection.control(ack)
                            if shouldPublishProgress() { await progress(accepted, file.size) }
                        }
                        continue
                    }
                    _ = try await connection.status(V2TransferStatusRequest(transferID: file.id))
                    throw BulkTransferError.paused
                }
                guard record.kind == .bulk else { throw V2Error.invalid }
                let (header, bytes) = try V2BulkHeader.decodeRecord(record.plaintext)
                let offset = Int64(header.offset)
                guard header.transferID == file.id, offset % 32768 == 0,
                    offset < min(file.size, accepted + bound.windowBytes),
                    bytes.count == Int(min(32768, file.size - offset))
                else { throw V2Error.invalid }
                if let handle {
                    try handle.seek(toOffset: header.offset)
                    if offset < accepted || pending[offset] != nil {
                        guard try handle.read(upToCount: bytes.count) == bytes else { throw ProductError.hashMismatch }
                    } else {
                        try handle.write(contentsOf: bytes)
                        metrics.payloadWriteBytes += Int64(bytes.count)
                        metrics.payloadWriteOperationCount += 1
                        metrics.maximumBinaryBufferLimit = max(metrics.maximumBinaryBufferLimit, bytes.count)
                    }
                }
                if offset >= accepted { pending[offset] = bytes.count }
                if pending.count >= bound.windowBytes / 32768 || offset + Int64(bytes.count) == file.size
                    || lastFlush.duration(to: .now) >= .milliseconds(100)
                {
                    if let ack = try flush() {
                        try await connection.control(ack)
                        if shouldPublishProgress() { await progress(accepted, file.size) }
                    }
                }
            }
        }
        func finishSaved(_ saved: URL) async throws -> DirectFileReceiveResult {
            var cleanupPending = true
            do {
                let remote = try await connection.status(V2TransferStatusRequest(transferID: file.id))
                guard remote.transferID == file.id, remote.size == file.size, remote.sha256 == file.sha256 else {
                    throw BulkTransferError.sourceChanged
                }
                if remote.state == .completed {
                    cleanupPending = false
                } else {
                    let bound = try await connection.status(
                        V2TransferResume(
                            transferID: file.id, size: file.size,
                            sha256: file.sha256, transport: connection.transport))
                    if bound.state == .receiving, let binding = bound.bindingID {
                        try await receiveRemaining(bound, binding: binding, handle: nil)
                        cleanupPending =
                            try await connection.status(V2TransferCommit(transferID: file.id, bindingID: binding)).state
                            != .completed
                    }
                }
            } catch BulkTransferError.remote(.not_found) { cleanupPending = false } catch { cleanupPending = true }
            checkpoint.cleanupPending = cleanupPending
            try journal.save(checkpoint, key: key)
            journal.retireOtherDownloads(checkpoint, keeping: key)
            await state(file.id, .completed)
            return DirectFileReceiveResult(savedURL: saved, metrics: metrics, cleanupPending: cleanupPending)
        }
        guard checkpoint.sha256 == file.sha256, checkpoint.size == file.size else {
            throw BulkTransferError.sourceChanged
        }
        if checkpoint.phase == .completed, let saved = checkpoint.savedURL {
            return try await finishSaved(saved)
        }
        let scope = directory.startAccessingSecurityScopedResource()
        defer { if scope { directory.stopAccessingSecurityScopedResource() } }
        guard active.insert(key).inserted else { throw BulkTransferError.remote(.busy) }
        defer { active.remove(key) }
        guard checkpoint.effectiveFeature == feature else { throw BulkTransferError.sourceChanged }
        checkpoint.feature = feature
        checkpoint.stagingURL = staging
        checkpoint.transport = connection.transport
        checkpoint.updated = Date()
        let partial = staging.appendingPathComponent("body.part")
        if checkpoint.offset > 0, checkpoint.savedURL == nil {
            let size = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size < checkpoint.offset { checkpoint.offset = 0 }
        }
        func recordStorageStop(_ current: FileTransferCheckpoint) async throws {
            var checkpoint = current
            checkpoint.phase = checkpoint.offset > 0 ? .paused : .failed
            await state(file.id, checkpoint.phase)
            if checkpoint.phase == .failed, FileManager.default.fileExists(atPath: staging.path) {
                try FileManager.default.removeItem(at: staging)
            }
            try journal.save(checkpoint, key: key)
        }
        do {
            try ReceivedFileCommit.preflight(directory: directory)
            try journal.admitDownload(checkpoint, key: key)
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            if previous != nil, checkpoint.savedURL == nil,
                FileTransferIssue.classify(error, direction: .receive) == .macStorage
            {
                try await recordStorageStop(checkpoint)
            }
            throw error
        }
        do {
            await state(file.id, .preparing)
            if checkpoint.savedURL == nil {
                checkpoint.savedURL = try ReceivedFileCommit.recover(staged: partial, directory: directory)
            }
            if let saved = checkpoint.savedURL {
                guard try FileDigest.read(saved).sha256 == checkpoint.sha256 else {
                    throw BulkTransferError.sourceChanged
                }
                checkpoint.phase = .completed
                checkpoint.cleanupPending = true
                try journal.save(checkpoint, key: key)
                return try await finishSaved(saved)
            }
            if checkpoint.phase == .cancelling || checkpoint.phase == .cancelled {
                let result = try await connection.status(V2TransferCancel(transferID: file.id))
                if result.state == .cancelled {
                    checkpoint.phase = .cancelled
                    try journal.save(checkpoint, key: key)
                    try FileManager.default.removeItem(at: staging)
                }
                if checkpoint.phase == .cancelled { throw BulkTransferError.cancelled }
                throw BulkTransferError.cancellationPending(file.id)
            }
            let remote = try await connection.status(V2TransferStatusRequest(transferID: file.id))
            guard remote.transferID == file.id, remote.sha256 == file.sha256, remote.size == file.size else {
                throw BulkTransferError.sourceChanged
            }
            let restarting = remote.durableOffset > checkpoint.offset
            let bound = try await connection.status(
                V2TransferResume(
                    transferID: file.id, size: file.size,
                    sha256: file.sha256, transport: connection.transport, restart: restarting ? true : nil))
            if restarting, bound.durableOffset > checkpoint.offset { throw BulkTransferError.sourceChanged }
            guard bound.state == .receiving, let binding = bound.bindingID, bound.durableOffset <= checkpoint.offset,
                bound.windowBytes % 32768 == 0
            else { throw BulkTransferError.invalidAcknowledgement }
            if !FileManager.default.fileExists(atPath: partial.path) {
                guard bound.durableOffset == 0,
                    FileManager.default.createFile(
                        atPath: partial.path, contents: Data(), attributes: [.posixPermissions: 0o600])
                else { throw BulkTransferError.sourceChanged }
            }
            let descriptor = open(partial.path, O_RDWR | O_NOFOLLOW)
            guard descriptor >= 0 else { throw ProductError.invalidFile }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var inode = stat()
            guard fstat(descriptor, &inode) == 0, (inode.st_mode & S_IFMT) == S_IFREG else {
                throw ProductError.invalidFile
            }
            guard try handle.seekToEnd() >= UInt64(bound.durableOffset) else { throw BulkTransferError.sourceChanged }
            try handle.truncate(atOffset: UInt64(bound.durableOffset))
            checkpoint.offset = bound.durableOffset
            checkpoint.phase = .transferring
            try journal.save(checkpoint, key: key)
            await state(file.id, .transferring)
            await progress(checkpoint.offset, checkpoint.size)
            try await receiveRemaining(bound, binding: binding, handle: handle)
            try handle.synchronize()
            try handle.close()
            guard try FileDigest.read(partial).sha256 == file.sha256 else { throw ProductError.hashMismatch }
            metrics.finalVerificationDiskReadBytes = file.size
            try Task.checkCancellation()
            let saved = try await publish(partial, directory, file.name)
            checkpoint.savedURL = saved
            checkpoint.phase = .completed
            checkpoint.cleanupPending = true
            try? journal.save(checkpoint, key: key)
            await state(file.id, .completed)
            var cleanupPending = true
            do {
                let result = try await connection.status(V2TransferCommit(transferID: file.id, bindingID: binding))
                if result.state == .completed { cleanupPending = false }
            } catch {}
            checkpoint.cleanupPending = cleanupPending
            try? journal.save(checkpoint, key: key)
            if previous != nil || remote.state != .offered || restarting {
                journal.retireOtherDownloads(checkpoint, keeping: key)
            }
            return DirectFileReceiveResult(savedURL: saved, metrics: metrics, cleanupPending: cleanupPending)
        } catch {
            if error is CancellationError || Task.isCancelled {
                checkpoint.phase = .cancelling
                try journal.save(checkpoint, key: key)
                let result = await Task.detached { try? await connection.status(V2TransferCancel(transferID: file.id)) }
                    .value
                if result?.state == .cancelled {
                    checkpoint.phase = .cancelled
                    try FileManager.default.removeItem(at: staging)
                }
            } else if error as? BulkTransferError == .sourceChanged {
                checkpoint.phase = .failed
            } else if case ProductError.hashMismatch = error {
                checkpoint.phase = .failed
            } else if (error as? CocoaError)?.code == .fileWriteFileExists {
                checkpoint.phase = .failed
            } else if checkpoint.savedURL == nil, FileTransferIssue.classify(error, direction: .receive) == .macStorage
            {
                try await recordStorageStop(checkpoint)
                throw error
            } else if case BulkTransferError.remote(let code) = error, ![.unavailable, .busy].contains(code) {
                checkpoint.phase = .failed
            } else if ![.cancelling, .cancelled].contains(checkpoint.phase) {
                checkpoint.phase = .paused
            }
            if checkpoint.phase == .failed, FileManager.default.fileExists(atPath: staging.path) {
                try? FileManager.default.removeItem(at: staging)
            }
            try journal.save(checkpoint, key: key)
            await state(file.id, checkpoint.phase)
            if checkpoint.phase == .cancelling { throw BulkTransferError.cancellationPending(file.id) }
            if checkpoint.phase == .cancelled {
                journal.retireOtherDownloads(checkpoint, keeping: key)
                throw BulkTransferError.cancelled
            }
            throw error
        }
    }
}
