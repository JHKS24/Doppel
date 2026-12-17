import AndroidRelayCore
import AppKit
import Combine
import Foundation

extension ProductRoot {
    func fileReceiptKey(_ item: ProductRecentItem, kind: ProductRecentKind) -> FileReceiptKey {
        FileReceiptKey(deviceID: service.status?.deviceID ?? "", itemID: kind.rawValue + ":" + item.id)
    }

    static func fileRevision(_ item: ProductRecentItem) -> String { "\(item.modifiedAtMilliseconds):\(item.size)" }

    @discardableResult func enqueueReceive(
        _ item: ProductRecentItem, kind: ProductRecentKind,
        into destination: URL
    ) -> UUID? {
        guard !item.isDirectory, let target = service.status?.deviceID else { return nil }
        return recentContent.enqueueReceive(
            item, kind: kind, into: destination,
            ordinary: receiveJob(item, kind: kind, target: target, into: destination))
    }

    func receivePromise(_ item: ProductRecentItem, kind: ProductRecentKind, device: String, at url: URL) async throws {
        let directory = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard url.isFileURL, FileNamePolicy.issue(name) == nil else { throw ProductError.invalidFile }
        if let issue = await FileReceiveDestinationCheck.issue(directory) { throw FileReceiveBlocked(issue: issue) }
        guard service.status?.deviceID == device, service.isConnected else { throw ProductError.changedDevice }
        let job = receiveJob(item, kind: kind, target: device, into: directory, promisedName: name)
        guard let id = recentContent.enqueueReceive(item, kind: kind, into: directory, ordinary: job),
            let saved = await recentContent.receiveQueue.result(for: id)
        else { throw CocoaError(.fileWriteUnknown) }
        guard saved.lastPathComponent == name else { throw CocoaError(.fileWriteFileExists) }
    }

    @discardableResult func enqueueSharedFile(_ file: ProductFile, into destination: URL) -> UUID? {
        guard let target = service.status?.deviceID else { return nil }
        return recentContent.receiveQueue.enqueue(sharedFileJob(file, target: target, into: destination))
    }

    func receiveSharedFiles() async {
        guard service.isConnected, service.allows(.files), let target = service.status?.deviceID else { return }
        await ContentDownloadExecution.$userInitiated.withValue(true) {
            let request = ProductRequest(action: "files", target: target)
            guard
                let listed = try? await
                    (service.activeTransport == .mobileData
                    ? mobileData.request(request, as: ProductFiles.self)
                    : service.request("files", feature: .files, target: target, as: ProductFiles.self)),
                let directory = try? await ProductReceiveDestination.directoryAsync()
            else { return }
            let jobs = listed.files.filter { !sharedReceiving.contains($0.id) }.compactMap { file -> (String, UUID)? in
                guard let id = enqueueSharedFile(file, into: directory) else { return nil }
                sharedReceiving.insert(file.id)
                return (file.id, id)
            }
            let queue = recentContent.receiveQueue
            sharedPending += jobs.count
            for (fileID, id) in jobs {
                if let url = await queue.result(for: id) {
                    sharedSaved.append(url)
                } else if queue.transfers.first(where: { $0.id == id })?.state == .failed {
                    sharedReceiving.remove(fileID)
                }
                sharedPending -= 1
            }
            guard sharedPending == 0, !sharedSaved.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting(sharedSaved)
            sharedSaved = []
        }
    }

    func receiveAfterCheckingDestination(
        _ items: [ProductRecentItem], kind: ProductRecentKind,
        into directory: URL
    ) async -> Result<[UUID], FileReceiveBlocked> {
        if let issue = await FileReceiveDestinationCheck.issue(directory) {
            return .failure(FileReceiveBlocked(issue: issue))
        }
        return .success(items.compactMap { enqueueReceive($0, kind: kind, into: directory) })
    }

    func sendJob(_ url: URL, session: FileTransferSession) -> FileTransferJob {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        return FileTransferJob(
            direction: .send, name: url.lastPathComponent, deviceID: session.peer.deviceID, source: url,
            reconcile: { attempt, cancel in
                try await session.reconcile(attempt, cancel: cancel, expectedBytes: attempt.total ?? size)
            },
            again: { [weak self] _ in
                guard let self else { return nil }
                return self.sendJob(
                    url,
                    session: FileTransferSession(
                        root: self, target: session.peer.deviceID, feature: .files, folderToken: session.folderToken))
            }
        ) { attempt in
            let current = try session.attempt()
            await current.startNewUpload(url)
            try await current.send(url, attempt: attempt)
            return nil
        }
    }

    private func receiveJob(
        _ item: ProductRecentItem, kind: ProductRecentKind, target: String,
        into destination: URL, promisedName: String? = nil
    ) -> FileTransferJob {
        let session = FileTransferSession(root: self, target: target, feature: kind == .photos ? .photos : .files)
        return FileTransferJob(
            direction: .receive, name: promisedName ?? item.name, deviceID: target,
            receipt: FileReceiptKey(deviceID: target, itemID: kind.rawValue + ":" + item.id),
            revision: Self.fileRevision(item), destination: destination,
            reconcile: { attempt, cancel in
                try await session.reconcile(
                    attempt, cancel: cancel, expectedBytes: attempt.preparedFile?.size ?? attempt.total)
            },
            again: { [weak self] folder in
                self?.receiveJob(
                    item, kind: kind, target: target, into: folder ?? destination, promisedName: promisedName)
            }
        ) { [weak self] attempt in
            guard let self else { throw CancellationError() }
            let current = try session.attempt()
            let prepare = { () async throws -> ProductFile in
                let file: ProductFile = try await self.service.request(
                    "prepareRecent", parameters: ["kind": kind.rawValue, "id": item.id],
                    feature: current.feature, target: target)
                guard let promisedName, file.name != promisedName else { return file }
                return ProductFile(
                    id: file.id, name: promisedName, size: file.size, sha256: file.sha256, mime: file.mime)
            }
            let resumed = attempt.preparedFile
            let file: ProductFile
            if let resumed { file = resumed } else { file = try await prepare() }
            attempt.preparedFile = file
            attempt.prepared(total: file.size)
            do {
                return try await current.receive(file, into: destination, attempt: attempt)
            } catch BulkTransferError.sourceChanged where resumed != nil {
                let fresh = try await prepare()
                guard fresh.id != file.id, fresh.size == file.size, fresh.sha256 == file.sha256 else {
                    throw BulkTransferError.sourceChanged
                }
                attempt.preparedFile = fresh
                attempt.preparedFromStart(total: fresh.size)
                return try await current.receive(fresh, into: destination, attempt: attempt)
            }
        }
    }

    private func sharedFileJob(_ file: ProductFile, target: String, into destination: URL) -> FileTransferJob {
        let session = FileTransferSession(root: self, target: target, feature: .files)
        return FileTransferJob(
            direction: .receive, name: file.name, deviceID: target,
            receipt: FileReceiptKey(deviceID: target, itemID: "shared:" + file.id), revision: file.sha256,
            destination: destination, knownTotal: file.size,
            reconcile: { attempt, cancel in
                try await session.reconcile(
                    attempt, cancel: cancel, expectedBytes: attempt.preparedFile?.size ?? attempt.total)
            },
            again: { [weak self] folder in self?.sharedFileJob(file, target: target, into: folder ?? destination) }
        ) { attempt in
            let current = try session.attempt()
            attempt.preparedFile = file
            return try await current.receive(file, into: destination, attempt: attempt)
        }
    }
}

struct FileReceiveBlocked: Error { let issue: FileTransferIssue }

enum FileReceiveDestinationCheck {
    static func issue(_ directory: URL) async -> FileTransferIssue? {
        await Task.detached(priority: .userInitiated) { () -> FileTransferIssue? in
            let scoped = directory.startAccessingSecurityScopedResource()
            defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
            do {
                try ReceivedFileCommit.preflight(directory: directory)
                return nil
            } catch {
                return FileTransferIssue.classify(error, direction: .receive) == .macStorage
                    ? .macStorage : .destination
            }
        }.value
    }
}

@MainActor final class FileTransferSession {
    let root: ProductRoot
    let feature: ProductFeature
    let peer: DirectFileTransferPeer
    let transport: ProductConnectionMode
    let identityEpoch: Int
    let folderToken: String?
    private let worker = DirectFileTransferWorker()
    private var publishedURL: URL?
    private var attemptTransport: ProductConnectionMode

    init(root: ProductRoot, target: String, feature: ProductFeature, folderToken: String? = nil) {
        self.folderToken = folderToken
        self.root = root
        self.feature = feature
        peer = DirectFileTransferPeer(generation: UUID(), profileID: root.pairings.main?.id ?? "", deviceID: target)
        transport = root.service.activeTransport
        identityEpoch = root.service.identityEpoch
        attemptTransport = transport
    }

    private init(attemptOf origin: FileTransferSession) {
        folderToken = origin.folderToken
        root = origin.root
        feature = origin.feature
        peer = origin.peer
        identityEpoch = origin.identityEpoch
        transport = origin.root.service.activeTransport
        attemptTransport = transport
    }

    func attempt() throws -> FileTransferSession {
        try validatePeer()
        guard root.service.identityEpoch == identityEpoch else { throw ProductError.changedDevice }
        attemptTransport = root.service.activeTransport
        return attemptTransport == transport ? self : FileTransferSession(attemptOf: self)
    }

    func validate() throws {
        try validatePeer()
        guard root.service.identityEpoch == identityEpoch,
            root.service.activeTransport == transport
        else { throw ProductError.changedDevice }
    }

    func validatePeer() throws {
        try Task.checkCancellation()
        guard root.service.status?.deviceID == peer.deviceID,
            (root.pairings.main?.id ?? "") == peer.profileID
        else { throw ProductError.changedDevice }
        guard root.service.isConnected else { throw ProductError.notConnected }
        guard root.service.allows(feature) else { throw ProductError.remote("disabled") }
    }

    func receive(_ file: ProductFile, into directory: URL, attempt: FileTransferAttempt) async throws -> URL {
        if transport == .mobileData { return try await receiveInternet(file, into: directory, attempt: attempt) }
        try validate()
        try SharedFileManifest(
            transferID: file.id, name: file.name, byteCount: file.size,
            sha256: file.sha256, mimeType: file.mime
        ).validate()
        if root.mobileData.isBusy { try await awaitFileTransportIdle(root.mobileData.$isBusy) }
        try validate()
        let url: URL
        if transport == .local, let sharing = root.sharing {
            if sharing.isBusy { try await awaitFileTransportIdle(sharing.$isBusy) }
            try validate()
            url = try await observing(attempt, on: sharing) {
                try await sharing.receivePrepared(
                    file, into: directory, feature: self.feature, onProgress: { attempt.progress($0) })
            }
        } else {
            publishedURL = nil
            do {
                let result = try await worker.receiveFile(
                    file, into: directory, peer: peer, endpoint: endpoint(attempt),
                    onProgress: { update in await attempt.progress(update.completedBytes) })
                url = result.savedURL
            } catch {
                guard let saved = publishedURL else { throw error }
                url = saved
            }
        }
        if file.mime.hasPrefix("image/") || file.mime.hasPrefix("video/") {
            attempt.registration = await root.savedPhotos.recordAndWait(url, mime: file.mime, deviceID: peer.deviceID)
        }
        return url
    }

    func send(_ url: URL, attempt: FileTransferAttempt) async throws {
        if transport == .mobileData { return try await sendInternet(url, attempt: attempt) }
        try validate()
        if transport == .local, let sharing = root.sharing {
            if sharing.isBusy { try await awaitFileTransportIdle(sharing.$isBusy) }
            try validate()
            try await observing(attempt, on: sharing) {
                try await sharing.sendFilesAndWait(
                    [url], folderToken: folderToken, onFile: { _ in attempt.started() },
                    onProgress: { sent, total in await attempt.sent(sent, of: total) })
            }
        } else {
            if root.mobileData.isBusy { try await awaitFileTransportIdle(root.mobileData.$isBusy) }
            try validate()
            _ = try await worker.sendFile(
                url, folderToken: folderToken, peer: peer, endpoint: endpoint(attempt),
                onProgress: { update in
                    await attempt.sent(update.completedBytes, of: update.totalBytes)
                })
        }
    }

    func reconcile(_ attempt: FileTransferAttempt, cancel: Bool, expectedBytes: Int64?) async throws
        -> FileTransferPhase
    {
        try validatePeer()
        guard let id = attempt.backendID else { throw BulkTransferError.remote(.not_found) }
        if attempt.journaled {
            guard root.service.identityEpoch == identityEpoch else { throw ProductError.changedDevice }
            let route = root.service.activeTransport
            do {
                if route == .local, let sharing = root.sharing {
                    return try await observing(attempt, on: sharing) {
                        try await sharing.reconcileFileTransfer(id: id, cancel: cancel, feature: feature)
                    }
                }
                return try await root.mobileData.reconcileFileTransfer(id: id, cancel: cancel, feature: feature)
            } catch let error as BulkTransferError {
                if case .remote(.not_found) = error, route != attemptTransport { throw ProductError.changedDevice }
                throw error
            }
        }
        if cancel {
            let value = try await receipt("cancel", id)
            return value.state == "complete" ? .completed : value.state == "cancelled" ? .cancelled : .cancelling
        }
        var value = try await receipt("transferStatus", id)
        if value.state == "receiving", let expectedBytes, value.offset == expectedBytes {
            value = try await receipt("finish", id)
        }
        switch value.state {
        case "complete" where expectedBytes.map { value.offset == $0 } ?? true: return .completed
        case "cancelled": return .cancelled
        default: return .checking
        }
    }

    func startNewUpload(_ url: URL) async {
        guard transport == .local else { return }
        try? await root.sharing?.startNewUpload(source: url, folderToken: folderToken)
    }

    private func receipt(_ action: String, _ id: String) async throws -> ProductReceipt {
        try validatePeer()
        let value: ProductReceipt = try await root.service.request(
            action, parameters: ["id": id],
            feature: feature, target: peer.deviceID)
        try validatePeer()
        guard value.id == id else { throw BulkTransferError.checking(id) }
        return value
    }

    private func observing<T>(
        _ attempt: FileTransferAttempt, on sharing: DirectSharingController,
        _ body: () async throws -> T
    ) async throws -> T {
        let observation = sharing.$fileTransferPhase.dropFirst().sink { [weak sharing, weak attempt] phase in
            guard let phase, let id = sharing?.fileTransferID else { return }
            attempt?.observed(id: id, phase: phase)
        }
        defer { observation.cancel() }
        return try await body()
    }

    private func endpoint(_ attempt: FileTransferAttempt) -> DirectFileTransferEndpoint {
        DirectFileTransferEndpoint(
            transferState: { id, phase in await attempt.observed(id: id, phase: phase) },
            request: { [self] request, _ in try await reply(request) },
            validatePeer: { [self] _ in try await validate() },
            publishReceivedFile: { [self] staged, directory, name, _ in
                try await publish(staged: staged, directory: directory, name: name)
            })
    }

    private func publish(staged: URL, directory: URL, name: String) throws -> URL {
        try validate()
        let url = try ReceivedFileCommit.publish(staged: staged, directory: directory, name: name)
        publishedURL = url
        return url
    }

    private func reply(_ request: ProductRequest) async throws -> ProductReply {
        try validate()
        let data: Data
        if request.action == "get" {
            let chunk: ProductChunk = try await root.service.request(
                request.action, parameters: request.parameters,
                feature: feature, target: peer.deviceID)
            data = try JSONEncoder().encode(chunk)
        } else {
            let receipt: ProductReceipt = try await root.service.request(
                request.action, parameters: request.parameters,
                feature: feature, target: peer.deviceID)
            data = try JSONEncoder().encode(receipt)
        }
        try validate()
        return try JSONDecoder().decode(ProductReply.self, from: JSONEncoder().encode(FileReplyEnvelope(data: data)))
    }
}

private struct FileReplyEnvelope: Encodable {
    let ok = true
    let data: Data
}

@MainActor private func awaitFileTransportIdle<P: Publisher>(_ publisher: P) async throws
where P.Output == Bool, P.Failure == Never {
    for await busy in publisher.values {
        try Task.checkCancellation()
        if !busy { return }
    }
    try Task.checkCancellation()
}

@MainActor final class PhoneFileSender: ObservableObject {
    @Published private(set) var isBusy = false
    @Published private(set) var message = ""
    private weak var queue: FileReceiveQueue?
    private var subscription: AnyCancellable?

    func bind(_ queue: FileReceiveQueue) {
        guard self.queue !== queue else { return }
        self.queue = queue
        subscription = queue.$transfers.combineLatest(queue.$notice).sink { [weak self] rows, notice in
            self?.summarize(rows, notice: notice)
        }
    }

    func canSend(root: ProductRoot) -> Bool {
        root.service.isConnected && root.preferences.policy.permits(.files) && root.service.allows(.files)
    }

    @discardableResult func send(_ urls: [URL], root: ProductRoot, folderToken: String? = nil) -> Bool {
        guard canSend(root: root), !urls.isEmpty, urls.allSatisfy(\.isFileURL),
            let target = root.service.status?.deviceID
        else { return false }
        let queue = root.recentContent.receiveQueue
        bind(queue)
        let session = FileTransferSession(root: root, target: target, feature: .files, folderToken: folderToken)
        var accepted = false
        for url in urls {
            if let issue = FileSendAdmission.issue(url) {
                if let id = queue.reserve(direction: .send, name: url.lastPathComponent, deviceID: target) {
                    queue.reject(id, issue: issue, name: url.lastPathComponent)
                }
                continue
            }
            if queue.enqueue(root.sendJob(url, session: session)) != nil { accepted = true }
        }
        return accepted
    }

    func cancel() { queue?.cancelAll(direction: .send) }

    func chooseFiles(root: ProductRoot, folderToken: String? = nil) {
        guard canSend(root: root) else { return }
        let device = root.service.status?.deviceID
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.render("폰으로 보내기")
        panel.begin { response in
            guard response == .OK, root.service.status?.deviceID == device else { return }
            _ = self.send(panel.urls, root: root, folderToken: folderToken)
        }
    }

    private func summarize(_ rows: [FileReceiveTransfer], notice: String?) {
        let sends = rows.filter { $0.direction == .send }
        let busy = sends.contains { !$0.status.isSettled }
        if isBusy != busy { isBusy = busy }
        let line = { (row: FileReceiveTransfer) in
            L10n.render(
                "\(row.name), \(FileTransferRowText.detail(row.status, direction: .send, remainingSeconds: row.remainingSeconds))"
            )
        }
        let text = sends.first(where: \.running).map(line) ?? notice ?? sends.last.map(line) ?? ""
        if message != text { message = text }
    }
}
