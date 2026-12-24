import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor
final class DirectSharingController: ObservableObject {
    @Published var draft = ""
    @Published private(set) var message = ""
    @Published private(set) var isBusy = false
    @Published private(set) var isReceivingClipboard = false
    private lazy var clipboardReceive = ClipboardReceiveOperation { [weak self] in
        self?.isReceivingClipboard = $0
        self?.isBusy = $0
    }
    @Published private(set) var lastSavedURL: URL?
    @Published private(set) var receivedBytes: Int64 = 0
    @Published private(set) var receivingBytes: Int64 = 0
    private let connection: ConnectionController
    private let preferences: ProductPreferences
    private let fileStream: any ADBFileStreaming
    private let transferJournal: FileTransferJournal
    private let bulkTransfers: BulkFileTransferWorker
    private let runner: any CommandRunning
    private let savedPhotos: SavedPhotoLibrary?
    private var receiveFeature: ProductFeature?
    private var operation: Task<Void, Never>?
    private var operationIsClipboard = false
    private var receiveOperation: Task<URL, Error>?
    private var sendOperation: Task<Void, Error>?
    private var generation = UUID()
    private var subscriptions = Set<AnyCancellable>()
    private let incomingClipboard: IncomingClipboardPolicy
    private var savedFiles: [String: URL] = [:]
    var onClipboardApplied: ((Int64?) -> Void)?
    var onClipboardMatched: ((Int64) -> Void)? { didSet { incomingClipboard.matched = onClipboardMatched } }
    var nativeAdapter: NativeLANSharingAdapter?
    private var activeFilePeer: DirectFileTransferPeer?

    init(
        connection: ConnectionController, preferences: ProductPreferences,
        fileStream: any ADBFileStreaming = ADBFileStream(), runner: any CommandRunning = LiveCommandRunner(),
        savedPhotos: SavedPhotoLibrary? = nil, transferJournal: FileTransferJournal = .application,
        incomingClipboard: IncomingClipboardPolicy = IncomingClipboardPolicy()
    ) {
        self.incomingClipboard = incomingClipboard
        self.transferJournal = transferJournal
        self.bulkTransfers = BulkFileTransferWorker(journal: transferJournal)
        self.connection = connection
        self.preferences = preferences
        self.fileStream = fileStream
        self.runner = runner
        self.savedPhotos = savedPhotos
        incomingClipboard.applied = { [weak self] revision in self?.onClipboardApplied?(revision) }
        preferences.$policy.map { $0.permits(.clipboard) }.removeDuplicates().dropFirst().sink { [weak self] enabled in
            if !enabled {
                self?.cancelClipboardReceive()
                if self?.operationIsClipboard == true { self?.cancel() }
                self?.draft = ""
                self?.incomingClipboard.clearAppliedIdentities()
            }
        }.store(in: &subscriptions)
        preferences.$policy.map { $0.permits(.files) }.removeDuplicates().dropFirst().sink { [weak self] enabled in
            if !enabled, self?.receiveFeature != .photos { self?.cancel() }
        }.store(in: &subscriptions)
        preferences.$policy.map { $0.permits(.photos) }.removeDuplicates().dropFirst().sink { [weak self] enabled in
            if !enabled, self?.receiveFeature == .photos { self?.cancel() }
        }.store(in: &subscriptions)
        connection.$selectedDeviceID.removeDuplicates().dropFirst().sink { [weak self] _ in
            if let self, !operationIsClipboard, let peer = activeFilePeer,
                let nativeAdapter,
                (try? nativeAdapter.validateSharePeer(peer, feature: receiveFeature ?? .files)) != nil
            {
                return
            }
            self?.cancelClipboardReceive()
            self?.cancel()
            self?.draft = ""
            self?.message = ""
            self?.lastSavedURL = nil
        }.store(in: &subscriptions)
    }

    func copyFromMac() {
        draft = ClipboardPrivacy.permits(.relay) ? NSPasteboard.relay.string(forType: .string) ?? "" : ""
    }

    func receiveClipboard() {
        guard preferences.policy.permitsClipboard(.phoneToMac) else {
            message = L10n.render("폰 → Mac 공유가 꺼져 있어요")
            return
        }
        guard !isBusy else { return }
        let request = incomingClipboard.beginRequest(mode: .manual)
        clipboardReceive.start { [self] in try await performClipboardReceive(request) }
    }

    func receiveClipboardCompletion(receiveImage: (@MainActor () async throws -> Bool)? = nil) async
        -> ClipboardReceiveCompletion
    {
        guard preferences.policy.permitsClipboard(.phoneToMac) else {
            message = L10n.render("폰 → Mac 공유가 꺼져 있어요")
            return .directionOff
        }
        guard !isBusy else { return .busy }
        let request = incomingClipboard.beginRequest(mode: .manual)
        return await clipboardReceive.run(receiveImage: receiveImage) { [self] in
            try await performClipboardReceive(request)
        }
    }
    private func performClipboardReceive(_ request: PasteboardReplacement.Request) async throws
        -> ClipboardReceiveCompletion
    {
        defer { request.finish() }
        try Task.checkCancellation()
        message = L10n.render("가져오는 중")
        do {
            let result = try await incomingClipboard.receive(mode: .manual, request: request) {
                try await self.readIncomingClipboard(mode: .manual)
            }
            try Task.checkCancellation()
            if result.effect == .ignored { throw SharingError.unavailable }
            presentIncomingClipboard(result, manual: true)
            return ClipboardReceiveCompletion(result)
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
            throw error
        }
    }
    func cancelClipboardReceive() { clipboardReceive.cancel() }

    @discardableResult func automaticallyReceiveClipboard(readCompleted: @MainActor () -> Void = {}) async -> Bool {
        do {
            var readFinished = false
            let result = try await incomingClipboard.receive(mode: .automatic) {
                let source = try await self.readIncomingClipboard(mode: .automatic)
                readFinished = source != nil
                return source
            }
            presentIncomingClipboard(result)
            if readFinished, result.effect != .rejectedWrite { readCompleted() }
            return result.wrote
        } catch { return false }
    }

    func baselineClipboardFromPhone() async -> Bool {
        do {
            let result = try await incomingClipboard.receive(mode: .baseline) {
                try await self.readIncomingClipboard(mode: .baseline)
            }
            presentIncomingClipboard(result)
            return result.completed
        } catch { return false }
    }

    func observeClipboardPermission(_ status: ProductStatus?) { incomingClipboard.observePermission(status) }
    func resumeAutomaticClipboardReads() { incomingClipboard.resumeAutomaticReads() }
    private func readIncomingClipboard(mode: IncomingClipboardPolicy.Mode) async throws -> IncomingClipboardPolicy.Read?
    {
        let permitted = { [preferences] in
            mode == .manual
                ? preferences.policy.permitsClipboard(.phoneToMac)
                : preferences.policy.permitsAutomaticClipboard(.phoneToMac)
        }
        guard permitted() else { throw SharingError.disabled }
        if let native = nativeAdapter, native.isSelected {
            guard let route = native.clipboardRouteID else { throw ProductError.notConnected }
            guard
                let (value, peer) = try await incomingClipboard.readIfPermitted(
                    mode: mode, source: .native(route),
                    read: {
                        try await native.clipboard()
                    })
            else { return nil }
            return .init(
                device: peer.deviceID, value: .init(value),
                validate: {
                    guard permitted() else { throw SharingError.disabled }
                    try native.validateClipboard(peer)
                }, acknowledge: { outcome in await native.acknowledge(value, peer: peer, outcome: outcome) })
        }
        let client = try self.client(clipboard: true, direction: .phoneToMac)
        let lease = try await client.clipboardLease()
        let device = connection.currentMainDeviceID ?? client.serial
        guard
            let snapshot = try await incomingClipboard.readIfPermitted(
                mode: mode, source: .adb(lease.identity),
                read: {
                    try await client.clipboard(on: lease)
                })
        else { return nil }
        let value = snapshot.clipboard
        return .init(
            device: device, value: value.map(IncomingClipboardPolicy.Value.init),
            validate: { [weak self] in
                guard permitted() else { throw SharingError.disabled }
                guard let self, (connection.currentMainDeviceID ?? client.serial) == device else {
                    throw ProductError.changedDevice
                }
                try ensureCurrent(client, clipboard: true, direction: .phoneToMac)
                try lease.validate()
            },
            acknowledge: { outcome in
                if let value { try? await client.acknowledgeClipboard(value, on: lease, outcome: outcome) }
            })
    }
    private func presentIncomingClipboard(_ result: IncomingClipboardPolicy.Result, manual: Bool = false) {
        if let text = result.draft { draft = text }
        switch result.effect {
        case .written: message = manual ? L10n.render("Mac에 복사됨") : L10n.render("폰에서 복사한 내용 자동 수신됨")
        case .matched: message = L10n.render("폰과 같은 내용")
        case .rejectedWrite: message = L10n.render("복사하지 못했어요. 다시 시도해 주세요.")
        case .duplicate: if manual { message = L10n.render("이미 가져온 내용이에요") }
        default: break
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = L10n.render("보내기")
        guard panel.runModal() == .OK else { return }
        sendFiles(panel.urls)
    }

    func sendFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        begin(L10n.render("파일을 준비하는 중")) {
            if let native = self.nativeAdapter, native.hasFileSession {
                let session = try native.session()
                let token = self.generation
                self.activeFilePeer = session.peer
                defer { if self.activeFilePeer == session.peer { self.activeFilePeer = nil } }
                for url in urls { try await session.send(url) }
                guard token == self.generation else { throw ProductError.changedDevice }
                self.message = L10n.render("폰에 저장됨")
                return
            }
            let client = try self.client(clipboard: false)
            var savedCount = 0
            do {
                for url in urls {
                    try self.ensureCurrent(client, clipboard: false)
                    try await self.sendFile(url, client: client)
                    savedCount += 1
                }
                self.message = L10n.render("폰에 저장됨")
            } catch {
                if savedCount > 0 { self.message = L10n.render("\(savedCount)개는 저장됨. 나머지는 다시 보내주세요.") }
                throw error
            }
        }
    }

    func sendFilesAndWait(
        _ urls: [URL], folderToken: String? = nil, onFile: @escaping @MainActor (String) -> Void,
        onSaved: @escaping @MainActor () -> Void = {},
        onProgress: @escaping @Sendable (Int64, Int64) async -> Void = { _, _ in }
    ) async throws {
        guard !isBusy, !urls.isEmpty else { throw SharingError.unavailable }
        if let native = nativeAdapter, native.hasFileSession {
            let session = try native.session()
            let token = UUID()
            generation = token
            isBusy = true
            self.activeFilePeer = session.peer
            defer { if self.activeFilePeer == session.peer { self.activeFilePeer = nil } }
            let task = Task { @MainActor in
                for url in urls {
                    onFile(url.lastPathComponent)
                    try await session.send(
                        url, folderToken: folderToken, progress: { await onProgress($0.completedBytes, $0.totalBytes) },
                        state: { [weak self] id, phase in
                            await self?.setNativeTransferState(
                                id, phase, token: token, native: native, peer: session.peer, feature: .files)
                        })
                    guard self.generation == token else { throw ProductError.changedDevice }
                    onSaved()
                }
            }
            sendOperation = task
            defer {
                if generation == token {
                    isBusy = false
                    sendOperation = nil
                }
            }
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            return
        }
        let client = try client(clipboard: false)
        let token = UUID()
        generation = token
        isBusy = true
        let task = Task { @MainActor in
            for url in urls {
                try self.ensureCurrent(client, clipboard: false)
                onFile(url.lastPathComponent)
                try await self.sendFile(url, client: client, folderToken: folderToken, onProgress: onProgress)
                onSaved()
            }
            self.message = L10n.render("폰에 저장됨")
        }
        sendOperation = task
        defer {
            if generation == token {
                isBusy = false
                sendOperation = nil
            }
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func receiveFile(_ file: SharedFileManifest) {
        do { receiveFile(file, into: try ProductReceiveDestination.directory()) } catch {
            message = error.localizedDescription
        }
    }

    func receiveFile(_ file: SharedFileManifest, into directory: URL) {
        begin(L10n.render("파일을 받는 중")) {
            if let native = self.nativeAdapter, native.hasFileSession {
                let product = try JSONDecoder().decode(
                    ProductFile.self,
                    from: JSONSerialization.data(withJSONObject: [
                        "id": file.transferID, "name": file.name, "size": file.byteCount, "sha256": file.sha256,
                        "mime": file.mimeType,
                    ]))
                let session = try native.session()
                self.activeFilePeer = session.peer
                defer { if self.activeFilePeer == session.peer { self.activeFilePeer = nil } }
                _ = try await self.receiveFromSession(session, file: product, into: directory, feature: .files)
                self.message = L10n.render("Mac에 저장됨")
                return
            }
            let client = try self.client(clipboard: false)
            try await self.receive(file, into: directory, client: client)
        }
    }

    func receivePrepared(_ file: ProductFile) {
        do {
            receiveFile(
                try SharedFileManifest(
                    transferID: file.id, name: file.name, byteCount: file.size,
                    sha256: file.sha256, mimeType: file.mime
                ))
        } catch {
            message = error.localizedDescription
        }
    }

    func receiveFromSession(
        _ session: QueuedFileTransferSession, file: ProductFile, into directory: URL,
        feature: ProductFeature, progress: @escaping DirectFileTransferWorker.ProgressHandler = { _ in },
        state: @escaping BulkFileTransferWorker.State = { _, _ in }
    ) async throws -> URL {
        let current = generation
        let result = try await session.receive(
            file, into: directory, feature: feature, progress: progress, state: state)
        try await session.endpoint.validatePublishedOwner?(session.peer)
        guard current == generation else { throw ProductError.changedDevice }
        lastSavedURL = result.savedURL
        return result.savedURL
    }

    func receivePrepared(
        _ file: ProductFile, into directory: URL, feature: ProductFeature = .files,
        onProgress: @escaping @MainActor (Int64) -> Void
    ) async throws -> URL {
        guard !isBusy else { throw SharingError.unavailable }
        let manifest = try SharedFileManifest(
            transferID: file.id, name: file.name, byteCount: file.size,
            sha256: file.sha256, mimeType: file.mime)
        guard
            feature == .files
                || (feature == .photos && (file.mime.hasPrefix("image/") || file.mime.hasPrefix("video/")))
        else { throw SharingError.disabled }
        if let native = nativeAdapter, native.hasFileSession {
            let session = try native.session(feature: feature)
            let token = UUID()
            generation = token
            isBusy = true
            receiveFeature = feature
            self.activeFilePeer = session.peer
            defer { if self.activeFilePeer == session.peer { self.activeFilePeer = nil } }
            let task = Task { @MainActor in
                try await self.receiveFromSession(
                    session, file: file, into: directory, feature: feature,
                    progress: { update in await onProgress(update.completedBytes) },
                    state: { [weak self] id, phase in
                        await self?.setNativeTransferState(
                            id, phase, token: token, native: native, peer: session.peer, feature: feature)
                    })
            }
            receiveOperation = task
            defer {
                if generation == token {
                    isBusy = false
                    receiveOperation = nil
                    receiveFeature = nil
                }
            }
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }
        let client = try client(clipboard: false, feature: feature)
        let token = UUID()
        generation = token
        receiveFeature = feature
        isBusy = true
        receivedBytes = 0
        receivingBytes = file.size
        message = L10n.render("파일을 받는 중")
        let task = Task { @MainActor in
            try await self.receive(manifest, into: directory, client: client, feature: feature, onProgress: onProgress)
            guard let url = self.lastSavedURL else { throw SharingError.unavailable }
            return url
        }
        receiveOperation = task
        defer {
            if generation == token {
                isBusy = false
                receiveOperation = nil
                receiveFeature = nil
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func cancel() {
        if clipboardReceive.isRunning {
            cancelClipboardReceive()
            return
        }
        activeFilePeer = nil
        receiveFeature = nil
        generation = UUID()
        operation?.cancel()
        receiveOperation?.cancel()
        receiveOperation = nil
        sendOperation?.cancel()
        sendOperation = nil
        operation = nil
        operationIsClipboard = false
        isBusy = false
    }

    private func begin(_ status: String, clipboard: Bool = false, action: @escaping @MainActor () async throws -> Void)
    {
        guard !isBusy else { return }
        let token = UUID()
        generation = token
        operationIsClipboard = clipboard
        message = status
        isBusy = true
        operation = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == token {
                    self.isBusy = false
                    self.operation = nil
                    self.operationIsClipboard = false
                }
            }
            do { try await action() } catch is CancellationError {
                if self.generation == token { self.message = L10n.render("취소됨") }
            } catch {
                if self.generation == token { self.message = error.localizedDescription }
            }
        }
    }

    private func client(clipboard: Bool, direction: ClipboardDirection? = nil, feature: ProductFeature = .files) throws
        -> ADBSharingClient
    {
        guard preferences.policy.permits(clipboard ? .clipboard : feature) else { throw SharingError.disabled }
        if let direction, !preferences.policy.permitsClipboard(direction) {
            throw SharingError.disabled
        }
        guard let snapshot = connection.adbSnapshot else { throw SharingError.disconnected }
        return ADBSharingClient(executableURL: snapshot.executableURL, serial: snapshot.device.serial, runner: runner)
    }

    private func ensureCurrent(
        _ client: ADBSharingClient, clipboard: Bool,
        direction: ClipboardDirection? = nil, feature: ProductFeature = .files
    ) throws {
        try Task.checkCancellation()
        guard connection.adbSnapshot?.device.serial == client.serial else { throw SharingError.disconnected }
        guard preferences.policy.permits(clipboard ? .clipboard : feature) else { throw SharingError.disabled }
        if let direction, !preferences.policy.permitsClipboard(direction) {
            throw SharingError.disabled
        }
    }

    private func digest(_ url: URL) async throws -> FileDigest {
        let task = Task.detached { try FileDigest.read(url) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @Published private(set) var fileTransferPhase: FileTransferPhase?
    @Published private(set) var fileTransferID: String?
    private func bulkConnection(_ client: ADBSharingClient, id: String, feature: ProductFeature = .files) async throws
        -> BulkTransferConnection?
    {
        try ensureCurrent(client, clipboard: false, feature: feature)
        guard let base = try await fileStream.bulkConnection(client: client, transferID: id) else { return nil }
        do { try ensureCurrent(client, clipboard: false, feature: feature) } catch {
            base.close()
            throw error
        }
        return BulkTransferConnection(
            transport: base.transport, inbox: base.inbox,
            send: { [weak self] bytes, kind in
                guard let self else { throw SharingError.disconnected }
                try await self.ensureCurrent(client, clipboard: false, feature: feature)
                try await base.send(bytes, kind)
                try await self.ensureCurrent(client, clipboard: false, feature: feature)
            }, close: base.close)
    }
    func reconcileFileTransfer(id: String, cancel: Bool = false, feature: ProductFeature = .files) async throws
        -> FileTransferPhase
    {
        if let native = nativeAdapter, native.hasFileSession {
            let session = try native.session(feature: feature)
            let phase = try await session.reconcile(id: id, cancel: cancel, feature: feature)
            try native.validateSharePeer(session.peer, feature: feature)
            return phase
        }
        let client = try client(clipboard: false, feature: feature)
        let device = try await fileStream.transferDeviceID(client: client)
        try ensureCurrent(client, clipboard: false, feature: feature)
        let phase = try await bulkTransfers.reconcile(
            id: id, device: device, cancel: cancel, feature: feature,
            connect: { [weak self] id in
                guard let self else { throw SharingError.disconnected }
                return try await self.bulkConnection(client, id: id, feature: feature)
            },
            state: { [weak self] id, phase in
                await self?.setCurrentFileTransferState(id, phase, client: client, feature: feature)
            })
        try ensureCurrent(client, clipboard: false, feature: feature)
        return phase
    }
    private func setCurrentFileTransferState(
        _ id: String, _ phase: FileTransferPhase,
        client: ADBSharingClient, feature: ProductFeature
    ) {
        guard (try? ensureCurrent(client, clipboard: false, feature: feature)) != nil else { return }
        setFileTransferState(id, phase)
    }
    private func setNativeTransferState(
        _ id: String, _ phase: FileTransferPhase, token: UUID,
        native: NativeLANSharingAdapter, peer: DirectFileTransferPeer, feature: ProductFeature
    ) {
        guard generation == token, (try? native.validateSharePeer(peer, feature: feature)) != nil else { return }
        setFileTransferState(id, phase)
    }
    private func setFileTransferState(_ id: String, _ phase: FileTransferPhase) {
        fileTransferID = id
        fileTransferPhase = phase
    }

    func startNewUpload(source: URL, folderToken: String? = nil) async throws {
        if let native = nativeAdapter, native.hasFileSession {
            try await native.session().startNewUpload(source: source, folderToken: folderToken)
            return
        }
        let client = try client(clipboard: false)
        let device = try await fileStream.transferDeviceID(client: client)
        try ensureCurrent(client, clipboard: false)
        try transferJournal.startNewUpload(device: device, source: source, folderToken: folderToken)
    }

    private func sendFile(
        _ url: URL, client: ADBSharingClient, folderToken: String? = nil,
        onProgress: @escaping @Sendable (Int64, Int64) async -> Void = { _, _ in }
    ) async throws {
        let transferDeviceID = try await fileStream.transferDeviceID(client: client)
        let writer = try transferJournal.access.begin(transferDeviceID)
        defer { transferJournal.access.end(transferDeviceID, token: writer) }
        if try await bulkTransfers.upload(
            url, device: transferDeviceID,
            connect: { [weak self] id in
                guard let self else { throw SharingError.disconnected }
                return try await self.bulkConnection(client, id: id)
            },
            folderToken: folderToken, state: { [weak self] id, phase in await self?.setFileTransferState(id, phase) },
            progress: onProgress) != nil
        {
            return
        }
        guard url.isFileURL else { throw SharingError.invalidFileName }
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true && values.isSymbolicLink != true else {
            throw TransferContractError.notRegularFile
        }
        let transferName = try SharingContract.transferName(url.lastPathComponent)
        let digest = try await digest(url)
        let file = try SharedFileManifest(
            transferID: UUID().uuidString.lowercased(), name: transferName,
            byteCount: digest.byteCount, sha256: digest.sha256, mimeType: FileTransferMetadata.mimeType(for: url))
        try ensureCurrent(client, clipboard: false)
        try await client.prepare(file, folderToken: folderToken)
        var commitStarted = false
        do {
            message = L10n.render("\(file.name) 전송 중")
            try await fileStream.runSecure(client: client, file: file, input: url, output: nil, onProgress: { _ in })
            try ensureCurrent(client, clipboard: false)
            commitStarted = true
            try await client.commit(file)
            try ensureCurrent(client, clipboard: false)
        } catch {
            if !commitStarted {
                _ = await Task.detached { try? await client.cancel(file) }.value
                throw error
            }
            let status: ProductReceipt
            do { status = try await client.product("transferStatus", parameters: ["id": file.transferID]) } catch {
                fileTransferID = file.transferID
                fileTransferPhase = .checking
                throw SharingError.commitUncertain
            }
            guard status.id == file.transferID, status.offset == file.byteCount, status.state == "complete" else {
                fileTransferID = file.transferID
                fileTransferPhase = .checking
                throw SharingError.commitUncertain
            }
            fileTransferID = file.transferID
            fileTransferPhase = .completed
        }
    }

    private func receive(
        _ file: SharedFileManifest, into directory: URL, client: ADBSharingClient,
        feature: ProductFeature = .files, onProgress: @escaping @MainActor (Int64) -> Void = { _ in }
    ) async throws {
        try file.validate()
        let receiptDevice = connection.currentMainDeviceID
        let scope = directory.startAccessingSecurityScopedResource()
        defer { if scope { directory.stopAccessingSecurityScopedResource() } }
        let key = client.serial + ":" + file.transferID + ":" + directory.standardizedFileURL.path
        if let saved = savedFiles[key], !ReceivedFileCommit.requiresExactName || saved.lastPathComponent == file.name,
            FileManager.default.fileExists(atPath: saved.path),
            try await digest(saved).matches(file)
        {
            try ensureCurrent(client, clipboard: false, feature: feature)
            lastSavedURL = saved
        } else {
            lastSavedURL = try await download(
                file, into: directory, client: client, feature: feature, onProgress: onProgress)
            savedFiles[key] = lastSavedURL
        }
        receivedBytes = file.byteCount
        receivingBytes = file.byteCount
        onProgress(file.byteCount)
        message = L10n.render("Mac에 저장됨")
        if file.mimeType.hasPrefix("image/") || file.mimeType.hasPrefix("video/"), let saved = lastSavedURL {
            await (savedPhotos ?? .shared).recordAndWait(saved, mime: file.mimeType, deviceID: receiptDevice)
        }
        do {
            try ensureCurrent(client, clipboard: false, feature: feature)
            try await client.acknowledge(file)
            try ensureCurrent(client, clipboard: false, feature: feature)
            message = L10n.render("Mac에 저장됨")
        } catch {
            if !Task.isCancelled && connection.adbSnapshot?.device.serial == client.serial {
                message = L10n.render("Mac에 저장됨. 폰 대기 목록은 새로고침 후 정리해주세요.")
            }
        }
    }

    private func publishBulk(
        _ staged: URL, directory: URL, name: String, client: ADBSharingClient, feature: ProductFeature
    ) throws -> URL {
        try ensureCurrent(client, clipboard: false, feature: feature)
        return try ReceivedFileCommit.publish(staged: staged, directory: directory, name: name)
    }

    private func download(
        _ file: SharedFileManifest, into directory: URL, client: ADBSharingClient,
        feature: ProductFeature, onProgress: @escaping @MainActor (Int64) -> Void
    ) async throws -> URL {
        let product = ProductFile(
            id: file.transferID, name: file.name, size: file.byteCount, sha256: file.sha256, mime: file.mimeType)
        let transferDeviceID = try await fileStream.transferDeviceID(client: client)
        let writer = try transferJournal.access.begin(transferDeviceID)
        defer { transferJournal.access.end(transferDeviceID, token: writer) }
        if let result = try await bulkTransfers.download(
            product, into: directory, device: transferDeviceID, feature: feature,
            connect: { [weak self] id in
                guard let self else { throw SharingError.disconnected }
                return try await self.bulkConnection(client, id: id, feature: feature)
            },
            publish: { [weak self] staged, directory, name in
                guard let self else { throw SharingError.disconnected }
                return try await self.publishBulk(
                    staged, directory: directory, name: name, client: client, feature: feature)
            }, state: { [weak self] id, phase in await self?.setFileTransferState(id, phase) },
            progress: { bytes, _ in await onProgress(bytes) })
        {
            return result.savedURL
        }
        let manager = FileManager.default
        try ReceivedFileCommit.preflight(directory: directory)
        let staging = directory.appendingPathComponent(".android-relay-\(UUID().uuidString)")
        try manager.createDirectory(
            at: staging, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let partial = staging.appendingPathComponent("body.part")
        guard manager.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let token = generation
        receivingBytes = file.byteCount
        receivedBytes = 0
        try await fileStream.runSecure(
            client: client, file: file, input: nil, output: partial,
            onProgress: { [weak self] bytes in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    self.receivedBytes = min(file.byteCount, max(self.receivedBytes, bytes))
                    onProgress(self.receivedBytes)
                }
            })
        try ensureCurrent(client, clipboard: false, feature: feature)
        guard try await digest(partial).matches(file) else { throw SharingError.verificationFailed }
        try ensureCurrent(client, clipboard: false, feature: feature)
        return try ReceivedFileCommit.publish(staged: partial, directory: directory, name: file.name)
    }
}
