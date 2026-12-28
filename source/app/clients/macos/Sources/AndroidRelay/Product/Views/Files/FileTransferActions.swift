import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor final class SharedFileListing {
    private var last: String?

    func reset() { last = nil }

    func read(
        target: String, revision: Int64, feature: ProductFeature, manual: Bool,
        request: (ProductRequest) async throws -> ProductFiles
    ) async -> ProductFiles? {
        let key = "\(target)/\(feature.rawValue)/\(revision)"
        guard manual || last != key else { return nil }
        last = key
        do {
            let result = try await request(ProductRequest(action: feature.rawValue, target: target))
            return last == key ? result : nil
        } catch {
            if last == key { reset() }
            return nil
        }
    }
}

extension ProductRoot {
    func fileReceiptKey(_ item: ProductRecentItem, kind: ProductRecentKind) -> FileReceiptKey {
        recentContent.fileReceiptKey(item, kind: kind)
    }

    static func fileRevision(_ item: ProductRecentItem) -> String { "\(item.modifiedAtMilliseconds):\(item.size)" }

    @discardableResult func enqueueReceive(
        _ item: ProductRecentItem, kind: ProductRecentKind,
        into destination: URL
    ) -> UUID? {
        guard !item.isDirectory, let target = recentContent.receiveDevice(for: [item], kind: kind) else { return nil }
        return recentContent.enqueueReceive(
            item, kind: kind, into: destination,
            ordinary: receiveJob(item, kind: kind, target: target, into: destination))
    }

    func receivePromise(_ item: ProductRecentItem, kind: ProductRecentKind, device: String, at url: URL) async throws {
        let directory = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard url.isFileURL, FileNamePolicy.issue(name) == nil else { throw ProductError.invalidFile }
        if let issue = await FileReceiveDestinationCheck.issue(directory) { throw FileReceiveBlocked(issue: issue) }
        guard recentContent.receiveDevice(for: [item], kind: kind) == device else { throw ProductError.changedDevice }
        let job = receiveJob(item, kind: kind, target: device, into: directory, promisedName: name)
        guard let id = recentContent.enqueueReceive(item, kind: kind, into: directory, ordinary: job, exactName: true)
        else { throw CocoaError(.fileWriteUnknown) }
        let saved = try await recentContent.receiveQueue.receivedURL(for: id)
        guard saved.lastPathComponent == name else { throw CocoaError(.fileWriteFileExists) }
    }

    @discardableResult func enqueueSharedFile(_ file: ProductFile, into destination: URL) -> UUID? {
        guard let target = service.status?.deviceID,
            let feature = SharedFileNotice.feature(
                files: service.allows(.files), photos: service.allows(.photos), mime: file.mime)
        else { return nil }
        return recentContent.receiveQueue.enqueue(
            sharedFileJob(file, target: target, feature: feature, into: destination))
    }

    func receiveSharedFiles(manual: Bool = false) async {
        guard service.isConnected,
            let feature = SharedFileNotice.feature(files: service.allows(.files), photos: service.allows(.photos)),
            let status = service.status
        else {
            sharedListing.reset()
            return
        }
        let target = status.deviceID
        await ContentDownloadExecution.$userInitiated.withValue(true) {
            let result = await sharedListing.read(
                target: target, revision: status.outgoingRevision ?? 0,
                feature: feature, manual: manual
            ) { request in
                if service.activeTransport == .mobileData {
                    return try await mobileData.request(request, as: ProductFiles.self)
                }
                return try await service.request(
                    request.action, feature: feature, target: target, as: ProductFiles.self)
            }
            guard let listed = result, service.status?.deviceID == target else { return }
            sharedReceiving.formIntersection(listed.files.map(\.id))
            guard !listed.files.isEmpty else { return }
            let directory: URL
            do {
                directory = try await ProductReceiveDestination.directoryAsync()
                if let issue = await FileReceiveDestinationCheck.issue(directory) {
                    throw FileReceiveBlocked(issue: issue)
                }
            } catch {
                await noticeUnsavedSharedFiles(
                    Set(listed.files.map(\.id)), issue: (error as? FileReceiveBlocked)?.issue ?? .destination)
                return
            }
            guard service.status?.deviceID == target else { return }
            var failed = [FileTransferIssue: Set<String>]()
            let queue = recentContent.receiveQueue
            let jobs = listed.files.compactMap { file -> (String, UUID)? in
                if let id = queue.resumeSharedFile(file.id, device: target, into: directory) { return (file.id, id) }
                if !manual && sharedReceiving.contains(file.id) { return nil }
                if queue.transfers.contains(where: {
                    $0.deviceID == target && $0.itemID == "shared:" + file.id && $0.state != .failed
                        && $0.state != .cancelled
                }) {
                    return nil
                }
                guard let id = enqueueSharedFile(file, into: directory) else { return nil }
                sharedReceiving.insert(file.id)
                return (file.id, id)
            }
            sharedPending += jobs.count
            for (fileID, id) in jobs {
                _ = await queue.result(for: id)
                if case .failed(let issue) = queue.transfers.first(where: { $0.id == id })?.status {
                    sharedReceiving.remove(fileID)
                    failed[issue, default: []].insert(fileID)
                }
                sharedPending -= 1
            }
            for (issue, ids) in failed { await noticeUnsavedSharedFiles(ids, issue: issue) }
            await noticeSavedSharedFiles()
        }
    }

    private func noticeSavedSharedFiles() async {
        guard sharedPending == 0, !sharedSaved.isEmpty else { return }
        let saved = sharedSaved
        sharedSaved = []
        let id = SharedFileNotice.savedPrefix + UUID().uuidString
        sharedSavedNotices.append((id, saved))
        if sharedSavedNotices.count > 100 { sharedSavedNotices.removeFirst() }
        await localStatusNotifications.postStatus(
            title: SharedFileNotice.savedTitle(saved.count),
            body: L10n.render("누르면 Finder에서 보여 줘요."), statusID: id)
    }

    private func noticeUnsavedSharedFiles(_ ids: Set<String>, issue: FileTransferIssue) async {
        let notice = SharedFileNotice.failure(issue)
        if issue == .destination {
            guard !ids.isSubset(of: sharedUnsaved) else { return }
            sharedUnsaved.formUnion(ids)
        } else {
            sharedUnsaved.subtract(ids)
        }
        let count = issue == .destination ? sharedUnsaved.count : ids.count
        await localStatusNotifications.postStatus(
            title: SharedFileNotice.unsavedTitle(count),
            body: notice.body, statusID: notice.statusID)
    }

    func openSharedFileNotice(_ id: String) {
        if id == SharedFileNotice.unsavedID {
            NSApp.activate(ignoringOtherApps: true)
            do { guard try ProductReceiveDestination.choose() != nil else { return } } catch {
                service.report(error)
                return
            }
            sharedUnsaved = []
            Task { await receiveSharedFiles(manual: true) }
        } else if let index = sharedSavedNotices.firstIndex(where: { $0.id == id }) {
            NSWorkspace.shared.activateFileViewerSelecting(sharedSavedNotices.remove(at: index).urls)
        } else if id.hasPrefix(SharedFileNotice.savedPrefix) {
            Task {
                do {
                    let folder = try await ProductReceiveDestination.directoryAsync()
                    guard NSWorkspace.shared.open(folder) else { throw CocoaError(.fileReadNoPermission) }
                } catch { service.report(error) }
            }
        }
    }
}

enum SharedFileNotice {
    static let prefix = "files."
    static let savedPrefix = prefix + "saved."
    static let unsavedID = prefix + "unsaved"

    static func failure(_ issue: FileTransferIssue) -> (body: String, statusID: String?) {
        issue == .destination
            ? (L10n.render("눌러서 저장 폴더를 골라 주세요. 고르면 다시 받아요."), unsavedID)
            : (issue.message(.receive, shared: true), nil)
    }

    static func feature(files: Bool, photos: Bool, mime: String? = nil) -> ProductFeature? {
        if let mime, photos, mime.isPhotoOrVideoMIMEType { return .photos }
        return files ? .files : photos && mime == nil ? .photos : nil
    }
    static func savedTitle(_ count: Int) -> String { L10n.render("파일 \(count)개를 받았어요") }
    static func unsavedTitle(_ count: Int) -> String { L10n.render("폰에서 보낸 파일 \(count)개를 저장하지 못했어요") }
}

extension ProductRoot {

    func receiveAfterCheckingDestination(
        _ items: [ProductRecentItem], kind: ProductRecentKind,
        into directory: URL
    ) async -> Result<[UUID], FileReceiveBlocked> {
        let epoch = service.identityEpoch
        let issue = await FileReceiveDestinationCheck.issue(directory)
        guard epoch == service.identityEpoch else { return .failure(FileReceiveBlocked(issue: .connectionChanged)) }
        if let issue { return .failure(FileReceiveBlocked(issue: issue)) }
        guard recentContent.receiveDevice(for: items, kind: kind) != nil else { return .success([]) }
        return .success(items.compactMap { enqueueReceive($0, kind: kind, into: directory) })
    }

    func sendJob(_ url: URL, session: FileTransferSession) -> FileTransferJob {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        return FileTransferJob(
            direction: .send, name: url.lastPathComponent, deviceID: session.peer.deviceID, source: url,
            reconcile: { attempt, cancel in
                let phase = try await session.reconcile(attempt, cancel: cancel, expectedBytes: attempt.total ?? size)
                if phase == .completed { session.root.recentContent.fileWasSent(url, device: session.peer.deviceID) }
                return phase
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
            try await current.send(url, attempt: attempt)
            current.root.recentContent.fileWasSent(url, device: session.peer.deviceID)
            return nil
        }
    }

    func receiveJob(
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
                guard let self else { return nil }
                let latest = self.recentContent.pages[kind]?.items.first { $0.id == item.id }
                return self.receiveJob(latest ?? item, kind: kind, target: target, into: folder ?? destination)
            }
        ) { [weak self] attempt in
            guard let self else { throw CancellationError() }
            let current = try session.attempt()
            let prepare = { () async throws -> ProductFile in
                let file = try await self.service.prepareRecent(
                    item.id, kind: kind, target: target, preparation: attempt.preparation
                ) {
                    attempt.preparing($0, of: $1)
                }
                guard let promisedName, file.name != promisedName else { return file }
                return ProductFile(
                    id: file.id, name: promisedName, size: file.size, sha256: file.sha256, mime: file.mime)
            }
            let resumed = attempt.preparedFile
            let file: ProductFile
            if let resumed { file = resumed } else { file = try await prepare() }
            attempt.prepared(file, listedSize: item.size)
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

    private func sharedFileJob(_ file: ProductFile, target: String, feature: ProductFeature, into destination: URL)
        -> FileTransferJob
    {
        let session = FileTransferSession(root: self, target: target, feature: feature)
        return FileTransferJob(
            direction: .receive, name: file.name, deviceID: target,
            receipt: FileReceiptKey(deviceID: target, itemID: "shared:" + file.id), revision: file.sha256,
            destination: destination, knownTotal: file.size,
            reconcile: { attempt, cancel in
                try await session.reconcile(
                    attempt, cancel: cancel, expectedBytes: attempt.preparedFile?.size ?? attempt.total)
            },
            again: { [weak self] folder in
                self?.sharedFileJob(file, target: target, feature: feature, into: folder ?? destination)
            }
        ) { attempt in
            let current = try session.attempt()
            attempt.preparedFile = file
            let url = try await current.receive(file, into: destination, attempt: attempt)
            current.root.sharedUnsaved.remove(file.id)
            current.root.sharedSaved.append(url)
            await current.root.noticeSavedSharedFiles()
            return url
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
        try await FileTransferOrigin.$current.withValue(attempt.origin) {
            try await receiveBytes(file, into: directory, attempt: attempt)
        }
    }

    private func receiveBytes(_ file: ProductFile, into directory: URL, attempt: FileTransferAttempt) async throws
        -> URL
    {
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
        if file.mime.isPhotoOrVideoMIMEType {
            attempt.registration = await root.savedPhotos.recordAndWait(url, mime: file.mime, deviceID: peer.deviceID)
        }
        return url
    }

    func send(_ url: URL, attempt: FileTransferAttempt) async throws {
        if transport == .mobileData { return try await sendInternet(url, attempt: attempt) }
        try validate()
        if transport == .local, let sharing = root.sharing {
            if sharing.isBusy { try await awaitFileTransportIdle(sharing.$isBusy) }
            try await Self.upload(
                newSend: attempt.backendID == nil,
                startNew: {
                    try validate()
                    try await sharing.startNewUpload(source: url, folderToken: folderToken)
                }
            ) {
                try validate()
                try await observing(attempt, on: sharing) {
                    try await sharing.sendFilesAndWait(
                        [url], folderToken: folderToken, onFile: { _ in attempt.started() },
                        onProgress: { sent, total in await attempt.sent(sent, of: total) })
                }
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

    static func upload(newSend: Bool, startNew: () async throws -> Void, send: () async throws -> Void) async throws {
        if newSend {
            do { try await startNew() } catch BulkTransferError.checking {}
        }
        do { try await send() } catch BulkTransferError.sourceChanged where newSend {
            try Task.checkCancellation()
            try await startNew()
            try await send()
        }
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
        var accepted = false
        for url in urls {
            if let issue = FileSendAdmission.issue(url) {
                if let id = queue.reserve(direction: .send, name: url.lastPathComponent, deviceID: target) {
                    queue.reject(id, issue: issue, name: url.lastPathComponent)
                }
                continue
            }
            let session = FileTransferSession(root: root, target: target, feature: .files, folderToken: folderToken)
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
            guard response == .OK else { return }
            guard let device, root.service.status?.deviceID == device, root.service.isConnected else {
                self.message =
                    root.service.isConnected
                    ? FileTransferIssue.connectionChanged.message(.send)
                    : L10n.render("폰이 연결되면 다시 시도해 주세요")
                return
            }
            guard self.canSend(root: root) else {
                self.message = FileTransferIssue.disabled.message(.send)
                return
            }
            self.send(panel.urls, root: root, folderToken: folderToken)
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
