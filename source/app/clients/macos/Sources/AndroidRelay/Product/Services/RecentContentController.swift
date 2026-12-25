import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor protocol RecentContentRequesting: AnyObject {
    var status: ProductStatus? { get }
    func allows(_ feature: ProductFeature) -> Bool
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String], feature: ProductFeature?, target: String?, as type: T.Type
    ) async throws -> T
    func report(_ error: Error)
    func streamPreparedFile(_ file: ProductFile, to destination: URL, feature: ProductFeature, target: String)
        async throws -> Bool
}

extension RecentContentRequesting {
    func streamPreparedFile(_ file: ProductFile, to destination: URL, feature: ProductFeature, target: String)
        async throws -> Bool
    { false }
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String], feature: ProductFeature?, target: String? = nil
    ) async throws -> T {
        try await request(action, parameters: parameters, feature: feature, target: target, as: T.self)
    }
}

extension ProductService: RecentContentRequesting {}

@MainActor final class RecentContentController: ObservableObject {
    private(set) var receiveQueue: FileReceiveQueue
    let receiptHydration: FileReceiptHydration?
    let destinationAction = ReceiveDestinationAction()
    private var verifiedPreview: (device: String, item: String, revision: String, file: ProductFile, url: URL)?
    private var receiveJobs: [String: UUID] = [:]
    private var contentDeviceID: String?
    var permitsAutomaticContentDownloads: () -> Bool = { true }
    var onOfflineContentChanged: ((String, [String: OfflineRecentContent]) -> Void)?
    var pagingWriteDelay: Duration = .seconds(2)
    private(set) var offlineWriteTask: Task<Void, Never>?
    private var offlineContent: [String: OfflineRecentContent] = [:]
    private var restoredKinds = Set<ProductRecentKind>()
    private var continuesFromTop = Set<ProductRecentKind>()
    private var retiringQueues: [String: FileReceiveQueue] = [:]
    let fileSender = PhoneFileSender()
    @Published private(set) var pages: [ProductRecentKind: ProductRecentPage] = [:] { didSet { contentRevision &+= 1 } }
    private(set) var contentRevision: UInt64 = 0
    private(set) var fileRootFolders: [ProductRecentItem] = []
    @Published private(set) var loadErrors: [ProductRecentKind: String] = [:]
    @Published private(set) var thumbnails: [String: Data] = [:]
    @Published private(set) var thumbnailImages: [String: NSImage] = [:]
    @Published var range: ProductRecentRange = .all {
        didSet { if oldValue != range { restoreOfflinePagesForSelectedRange() } }
    }
    @Published var fileFolder = ""
    @Published var photoSort =
        ProductRecentSort(rawValue: UserDefaults.standard.string(forKey: "photos.sort") ?? "created") ?? .created
    @Published private(set) var fileOrder: CatalogFileSort = .name
    private let defaults: UserDefaults
    @Published var fileSort =
        ProductRecentSort(rawValue: UserDefaults.standard.string(forKey: "files.sort") ?? "name") ?? .name
    @Published var photoDescending = UserDefaults.standard.object(forKey: "photos.descending") as? Bool ?? true
    @Published var fileDescending = UserDefaults.standard.object(forKey: "files.descending") as? Bool ?? false
    @Published private(set) var warmingPreviews = false
    @Published private(set) var catalogStates: [ProductRecentKind: CatalogState] = [:]
    @Published private(set) var catalogFailures: [ProductRecentKind: CatalogFailure] = [:]
    @Published private(set) var thumbnailStates: [String: RecentThumbnailState] = [:]
    private var pageSequences: [ProductRecentKind: CatalogPageSequence] = [:]
    private var pagingKinds = Set<ProductRecentKind>()
    private var pageAccess: [ProductRecentKind: String] = [:]
    private var blockedDevices = Set<String>()
    private var retryCounts: [String: Int] = [:]
    private var retryTask: Task<Void, Never>?
    private var leases: [String: WeakThumbnailLease] = [:]
    private var scanIDs: [ProductRecentKind: String] = [:]
    private var pendingPreviews: ArraySlice<ProductRecentItem> = []
    private var queuedPreviewIDs = Set<String>()
    private var attemptedPreviewIDs = Set<String>()
    private var visiblePreviewIDs = Set<String>()
    private var prefetchPreviewIDs = Set<String>()
    private var manualPreviewIDs = Set<String>()
    private var inFlightPreviews = [String: String]()
    private var inFlightPreviewIDs: Dictionary<String, String>.Keys { inFlightPreviews.keys }
    private var scrollPrefetchIDs = Set<String>()
    private weak var scrollOrder: FileSelectionOrder<String>?
    private var scrollDown = true
    private var scrollReach = 0
    private var checkedAtTheTop = Set<ProductRecentKind>()
    private enum Limits {
        static let pageItems = 100
        static let pageBytes: Int64 = 131_072
        static let automaticCheckBytes: Int64 = 4_096
        static let previewBatchItems = 24
        static let requestItems = 12
        static let prefetchRefill = 24
        static let thumbnailBytes = 24_576
        static let originalBytes: Int64 = 200_000_000
        static let chunkBytes = 32_768
    }
    private var warmGeneration = UUID()
    @Published private(set) var isBusy = false
    @Published private(set) var message = ""
    @Published private(set) var previewItem: ProductRecentItem?
    @Published private(set) var previewURL: URL?
    @Published private(set) var previewProgress: Double = 0
    @Published private(set) var previewError: String?
    @Published private(set) var previewBusy = false
    @Published private(set) var previewNote = ""
    private var previewKind: ProductRecentKind = .photos
    private let service: any RecentContentRequesting
    private let previewCache: PreviewDiskCache
    private let savedLibrary: SavedPhotoLibrary?
    @Published private(set) var savedRegistration: SavedMediaRegistration?
    private var thumbnailRevisions: [String: String] = [:]
    private var activeLoads: [ProductRecentKind: UUID] = [:]
    private struct LoadKey: Equatable {
        let scope: String
        let offset: Int
        let appending: Bool
    }
    private var activeLoadKeys: [ProductRecentKind: LoadKey] = [:]
    private typealias CatalogRead = (sequence: CatalogPageSequence, rows: [ProductRecentItem], complete: Bool)
    private var loadWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var loadedScopes: [ProductRecentKind: String] = [:]
    private var thumbnailTask: Task<Void, Never>?
    private var thumbnailGeneration = UUID()
    private var thumbnailPipeline = RecentThumbnailPipeline()
    private var previewTask: Task<Void, Never>?
    private var previewGeneration = UUID()
    private var previewCopyTasks: [UUID: Task<Void, Never>] = [:]
    private var previewDirectory: URL?
    private var previewReceiveCopy: Task<URL, Error>?

    init(
        service: any RecentContentRequesting, cache: PreviewDiskCache = .shared, library: SavedPhotoLibrary? = nil,
        defaults: UserDefaults = .standard, queue: FileReceiveQueue = FileReceiveQueue(),
        receiptStore: ReceivedFileReceiptStore? = nil
    ) {
        self.service = service
        self.previewCache = cache
        self.savedLibrary = library
        self.defaults = defaults
        self.receiveQueue = queue
        receiptHydration = receiptStore.map { FileReceiptHydration(store: $0) }
        let old = defaults.string(forKey: "files.sort") ?? "name"
        let canonical = defaults.string(forKey: "files.browserSort") ?? (old == "created" ? "modified" : old)
        fileOrder = CatalogFileSort(rawValue: canonical) ?? .name
        fileSort = fileOrder.remote
        defaults.set(fileOrder.rawValue, forKey: "files.browserSort")
        defaults.set(fileSort.rawValue, forKey: "files.sort")
    }

    var thumbnailPipelineCounters: RecentThumbnailPipelineCounters {
        thumbnailPipeline.counters
    }

    func offlineContentSnapshot() -> [String: OfflineRecentContent] {
        offlineContent
    }
    func restoreOfflineContent(_ content: [String: OfflineRecentContent], device: String) {
        guard !blockedDevices.contains(device), contentDeviceID == nil || contentDeviceID == device else { return }
        contentDeviceID = device
        let initialRange =
            pages.isEmpty && offlineContent.isEmpty
            ? (content[ProductRecentKind.photos.rawValue] ?? content[ProductRecentKind.files.rawValue])
                .flatMap { ProductRecentRange(rawValue: $0.range ?? $0.page.range) }
            : nil
        for kind in [ProductRecentKind.photos, .files] {
            guard let incoming = content[kind.rawValue] else { continue }
            let stored = offlineContent[kind.rawValue] ?? incoming
            offlineContent[kind.rawValue] = stored
            guard pages[kind] == nil else { continue }
            if kind == .files { fileFolder = stored.folder }
            if let sort = stored.sort.flatMap(ProductRecentSort.init(rawValue:)) {
                if kind == .photos {
                    photoSort = sort
                } else {
                    fileSort = sort
                    if fileOrder.remote != sort { fileOrder = sort == .modified ? .modified : .name }
                }
            }
            if let descending = stored.descending {
                if kind == .photos { photoDescending = descending } else { fileDescending = descending }
            }
        }
        if let initialRange { range = initialRange }
        restoreOfflinePagesForSelectedRange()
    }
    private func restoreOfflinePagesForSelectedRange() {
        for kind in [ProductRecentKind.photos, .files] {
            if loadedScopes[kind] != scope(kind) {
                pages[kind] = nil
                loadedScopes[kind] = nil
                restoredKinds.remove(kind)
                catalogStates[kind] = nil
            }
            guard pages[kind] == nil, let stored = offlineContent[kind.rawValue],
                (stored.range ?? stored.page.range) == range.rawValue, stored.scope == scope(kind)
            else { continue }
            pages[kind] = stored.page
            loadedScopes[kind] = stored.scope
            restoredKinds.insert(kind)
            continuesFromTop.remove(kind)
            catalogStates[kind] = .stale
            if kind == .files, stored.folder.isEmpty {
                fileRootFolders = stored.page.items.filter { $0.isDirectory && $0.folder != nil }
            }
            if kind == .photos {
                let warm = Array(stored.page.items.prefix(Limits.previewBatchItems))
                prefetchPreviewIDs.formUnion(warm.map(\.id))
                startThumbnailLoading(warm)
            }
        }
    }
    func reconcileOfflinePermissions(photos: Bool, files: Bool) {
        var changed = false
        for kind in [ProductRecentKind.photos, .files] where !(kind == .photos ? photos : files) {
            if previewItem != nil, previewKind == kind { dismissPreview() }
            if pages.removeValue(forKey: kind) != nil { changed = true }
            if offlineContent.removeValue(forKey: kind.rawValue) != nil { changed = true }
            loadedScopes[kind] = nil
            restoredKinds.remove(kind)
            checkedAtTheTop.remove(kind)
            activeLoads[kind] = nil
            activeLoadKeys[kind] = nil
            pageSequences[kind] = nil
            pageAccess[kind] = nil
            pagingKinds.remove(kind)
            scanIDs[kind] = nil
            catalogStates[kind] = nil
            catalogFailures[kind] = nil
            if message == loadErrors[kind] { message = "" }
            loadErrors[kind] = nil
            if kind == .photos { clearThumbnails() } else { fileRootFolders = [] }
        }
        if changed, let device = contentDeviceID { writeOfflineContent(device, whenPagingStops: false) }
    }

    func reset() {
        receiptHydration?.invalidate()
        catalogStates = [:]
        catalogFailures = [:]
        pageSequences = [:]
        pagingKinds = []
        pageAccess = [:]
        receiveQueue.cancelAll()
        fileSender.cancel()
        dismissPreview()
        clearThumbnails()
        fileRootFolders = []
        pages = [:]
        loadErrors = [:]
        activeLoads = [:]
        activeLoadKeys = [:]
        let waiters = loadWaiters.values.flatMap { $0 }
        loadWaiters = [:]
        waiters.forEach { $0.resume() }
        offlineWriteTask?.cancel()
        offlineWriteTask = nil
        loadedScopes = [:]
        offlineContent = [:]
        contentDeviceID = nil
        restoredKinds = []
        continuesFromTop = []
        checkedAtTheTop = []
        fileFolder = ""
        isBusy = false
        scanIDs = [:]
        message = ""
        destinationAction.cancel()
        receiveJobs = [:]
    }

    private func writeOfflineContent(_ device: String, whenPagingStops: Bool) {
        offlineWriteTask?.cancel()
        offlineWriteTask = nil
        guard whenPagingStops else {
            onOfflineContentChanged?(device, offlineContentSnapshot())
            return
        }
        offlineWriteTask = Task { [weak self, pagingWriteDelay] in
            do { try await Task.sleep(for: pagingWriteDelay) } catch { return }
            guard let self, contentDeviceID == device else { return }
            offlineWriteTask = nil
            onOfflineContentChanged?(device, offlineContentSnapshot())
        }
    }

    private func clearThumbnails() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        invalidateThumbnailGeneration()
        retryCounts = [:]
        leases.values.forEach { $0.value?.image = nil }
        leases = [:]
        thumbnailStates = [:]
        thumbnails = [:]
        thumbnailImages = [:]
        thumbnailRevisions = [:]
        thumbnailPipeline.reset()
        pendingPreviews = []
        queuedPreviewIDs = []
        attemptedPreviewIDs = []
        visiblePreviewIDs = []
        prefetchPreviewIDs = []
        inFlightPreviews = [:]
        manualPreviewIDs = []
        clearScrollPrefetch()
        warmGeneration = UUID()
        warmingPreviews = false
    }

    func dismissPreview() {
        cancelPreviewCopy()
        previewGeneration = UUID()
        let previousTask = previewTask
        previousTask?.cancel()
        previewTask = nil
        previewItem = nil
        cancelUnneededThumbnailBatch()
        previewURL = nil
        verifiedPreview = nil
        previewBusy = false
        previewNote = ""
        if let directory = previewDirectory {
            let copying = previewReceiveCopy
            previewReceiveCopy = nil
            Task.detached(priority: .utility) {
                await previousTask?.value
                _ = await copying?.result
                try? FileManager.default.removeItem(at: directory)
            }
        }
        previewDirectory = nil
    }

    func preview(_ item: ProductRecentItem, kind: ProductRecentKind) {
        if let device = service.status?.deviceID, blockedDevices.contains(device) { return }
        contentDeviceID = service.status?.deviceID ?? contentDeviceID
        dismissPreview()
        previewItem = item
        previewProgress = 0
        previewError = nil
        previewKind = kind
        if kind == .photos { ContentDownloadExecution.$userInitiated.withValue(true) { startThumbnailLoading([item]) } }
    }

    func originalURL() async -> URL? {
        if let previewURL { return previewURL }
        guard let item = previewItem else { return nil }
        let generation = previewGeneration
        if let device = service.status?.deviceID ?? contentDeviceID {
            let key = FileReceiptKey(deviceID: device, itemID: previewKind.rawValue + ":" + item.id)
            let saved = await receiveQueue.receipts.verify(key, revision: ProductRoot.fileRevision(item))
            guard generation == previewGeneration, !Task.isCancelled else { return nil }
            if case .available(let url) = saved { return url }
        }
        if previewTask == nil, let id = receiveID(for: item),
            receiveQueue.transfers.contains(where: { $0.id == id && $0.running })
        {
            let saved = await receiveQueue.result(for: id)
            guard generation == previewGeneration, !Task.isCancelled else { return nil }
            if let saved { return saved }
        }
        if previewTask == nil { downloadOriginal(item, kind: previewKind) }
        await previewTask?.value
        return generation == previewGeneration ? previewURL : nil
    }

    func fileReceiptKey(_ item: ProductRecentItem, kind: ProductRecentKind) -> FileReceiptKey {
        FileReceiptKey(
            deviceID: contentDeviceID ?? service.status?.deviceID ?? "", itemID: kind.rawValue + ":" + item.id)
    }

    private func cancelPreviewCopy() {
        for (ticket, task) in previewCopyTasks {
            task.cancel()
            ClipboardImageCopyQueue.shared.cancel(ticket)
        }
        previewCopyTasks.removeAll()
    }

    func copyPreview() async {
        previewNote = ""
        let queue = ClipboardImageCopyQueue.shared
        let ticket = queue.begin()
        let generation = previewGeneration
        let device = service.status?.deviceID ?? contentDeviceID
        let pasteboard = NSPasteboard.relay
        let request = PasteboardReplacement.beginRequest(for: pasteboard.name, changeCount: pasteboard.changeCount)
        let task = Task {
            defer {
                request.finish()
                previewCopyTasks.removeValue(forKey: ticket)
                queue.cancel(ticket)
            }
            guard let url = await originalURL(), !Task.isCancelled, queue.isCurrent(ticket),
                generation == previewGeneration, (service.status?.deviceID ?? contentDeviceID) == device,
                device.map({ !blockedDevices.contains($0) }) ?? true,
                service.status?.policy[previewKind.rawValue] != false,
                request.matches(changeCount: pasteboard.changeCount)
            else { return }
            let bytes: Data?
            do {
                bytes = try await queue.decode(ticket) { try ClipboardImageFile.png(at: url) }
            } catch is CancellationError { return } catch { bytes = nil }
            guard !Task.isCancelled, queue.isCurrent(ticket), generation == previewGeneration,
                (service.status?.deviceID ?? contentDeviceID) == device,
                device.map({ !blockedDevices.contains($0) }) ?? true,
                service.status?.policy[previewKind.rawValue] != false,
                request.matches(changeCount: pasteboard.changeCount)
            else { return }
            guard let bytes else {
                previewNote = L10n.render("이미지를 복사할 수 없어요. 파일과 이미지 크기를 확인해 주세요.")
                return
            }
            if await PasteboardReplacement.write(
                to: pasteboard, request: request,
                stillCurrent: {
                    queue.isCurrent(ticket) && generation == self.previewGeneration
                        && (self.service.status?.deviceID ?? self.contentDeviceID) == device
                        && (device.map({ !self.blockedDevices.contains($0) }) ?? true)
                        && self.service.status?.policy[self.previewKind.rawValue] != false
                }, prepare: { [.png: bytes] })
            {
                previewNote = L10n.render("복사됨")
            }
        }
        previewCopyTasks[ticket] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor in queue.cancel(ticket) }
        }
    }

    func enqueueReceive(
        _ item: ProductRecentItem, kind: ProductRecentKind, into directory: URL,
        ordinary job: FileTransferJob, exactName: Bool = false
    ) -> UUID? {
        enqueueReceive(
            item, kind: kind, into: directory, name: job.name, exactName: exactName, receipt: job.receipt,
            receiptRevision: job.revision,
            reconcile: job.reconcile, again: job.again
        ) { _, attempt in
            guard let url = try await job.run(attempt) else { throw ProductError.invalidFile }
            return url
        }
    }

    func receiveID(for item: ProductRecentItem) -> UUID? {
        guard let device = service.status?.deviceID ?? contentDeviceID else { return nil }
        let prefix = device + "|" + item.id + "|" + previewRevision(item) + "|"
        let ids = Set(receiveJobs.filter { $0.key.hasPrefix(prefix) }.values)
        return receiveQueue.transfers.first {
            ids.contains($0.id) && $0.state != .failed && $0.state != .cancelled && $0.state != .finished
        }?.id
    }

    func enqueueReceive(
        _ item: ProductRecentItem, kind: ProductRecentKind, into directory: URL,
        name: String? = nil, exactName: Bool = false, receipt: FileReceiptKey? = nil, receiptRevision: String? = nil,
        reconcile: (@MainActor (FileTransferAttempt, _ cancel: Bool) async throws -> FileTransferPhase)? = nil,
        again: (@MainActor (_ folder: URL?) -> FileTransferJob?)? = nil,
        download: @escaping @MainActor (ProductRecentItem, FileTransferAttempt) async throws -> URL
    ) -> UUID? {
        guard let device = service.status?.deviceID, !blockedDevices.contains(device) else { return nil }
        let revision = previewRevision(item)
        let localName = name ?? item.name
        let key =
            device + "|" + item.id + "|" + revision + "|" + (exactName ? "promise:" : "")
            + directory.appendingPathComponent(localName).standardizedFileURL.path
        let live = Set(receiveQueue.transfers.map(\.id))
        receiveJobs = receiveJobs.filter { live.contains($0.value) }
        if let id = receiveJobs[key], let row = receiveQueue.transfers.first(where: { $0.id == id }),
            ![.failed, .cancelled, .finished].contains(row.state)
        {
            if row.state == .paused { receiveQueue.resume(id) }
            return id
        }
        let job = FileTransferJob(
            direction: .receive, name: localName, deviceID: device,
            receipt: receipt ?? FileReceiptKey(deviceID: device, itemID: item.id),
            revision: receiptRevision ?? revision,
            destination: directory, reconcile: reconcile, again: again
        ) { [weak self] attempt in
            guard let self, service.status?.deviceID == device, !blockedDevices.contains(device) else {
                throw ProductError.changedDevice
            }
            if !attempt.journaled, previewKind == kind, previewItem?.id == item.id,
                previewItem.map({ previewRevision($0) }) == revision
            {
                await previewTask?.value
            }
            guard !Task.isCancelled, service.status?.deviceID == device, !blockedDevices.contains(device) else {
                throw ProductError.changedDevice
            }
            guard !attempt.journaled, previewKind == kind, let source = verifiedPreview, source.device == device,
                source.item == item.id, source.revision == revision
            else {
                return try await ReceivedFileCommit.$requiresExactName.withValue(exactName) {
                    try await download(item, attempt)
                }
            }
            attempt.prepared(source.file, listedSize: item.size)
            let copyTask = Task.detached(priority: .utility) {
                let access = directory.startAccessingSecurityScopedResource()
                defer { if access { directory.stopAccessingSecurityScopedResource() } }
                try Task.checkCancellation()
                let staging = directory.appendingPathComponent(".relay-receive-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: staging) }
                try FileManager.default.copyItem(at: source.url, to: staging)
                let digest = try FileDigest.read(staging)
                guard digest.sha256 == source.file.sha256, digest.byteCount == source.file.size else {
                    throw ProductError.invalidFile
                }
                try Task.checkCancellation()
                return try ReceivedFileCommit.publish(
                    staged: staging, directory: directory, name: localName, exactName: exactName)
            }
            previewReceiveCopy = copyTask
            let saved = try await withTaskCancellationHandler {
                try await copyTask.value
            } onCancel: {
                copyTask.cancel()
            }
            attempt.progress(source.file.size)
            savedRegistration = await (savedLibrary ?? .shared).recordAndWait(
                saved, mime: source.file.mime, deviceID: device)
            attempt.registration = savedRegistration
            return saved
        }
        let id = receiveQueue.enqueue(job)
        receiveJobs[key] = id
        return id
    }

    private func downloadOriginal(_ item: ProductRecentItem, kind: ProductRecentKind) {
        previewBusy = true
        previewError = nil
        let generation = previewGeneration
        let deviceID = service.status?.deviceID
        previewTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == previewGeneration {
                    previewBusy = false
                    previewTask = nil
                }
            }
            do {
                let feature: ProductFeature = kind == .photos ? .photos : .files
                guard let deviceID, item.mime.hasPrefix("image/") else { throw ProductError.invalidFile }
                guard item.size <= Limits.originalBytes else {
                    previewError = L10n.render("사진이 너무 커서 다운로드한 뒤 미리볼 수 있어요.")
                    return
                }
                let file = try await service.prepareRecent(item.id, kind: kind, target: deviceID, preview: true)
                try Task.checkCancellation()
                guard generation == previewGeneration, file.size > 0 else { throw ProductError.invalidFile }
                guard file.size <= Limits.originalBytes else {
                    previewError = L10n.render("사진이 너무 커서 다운로드한 뒤 미리볼 수 있어요.")
                    return
                }
                _ = try SharedFileManifest(
                    transferID: file.id, name: file.name, byteCount: file.size,
                    sha256: file.sha256, mimeType: file.mime)
                let storage = FilePreviewStorage()
                do {
                    try await storage.prepare()
                    try Task.checkCancellation()
                    guard generation == previewGeneration else { throw CancellationError() }
                    previewDirectory = storage.directory
                    if try await service.streamPreparedFile(
                        file, to: storage.partial, feature: feature, target: deviceID)
                    {
                        previewProgress = 1
                    } else {
                        var offset: Int64 = 0
                        var progressGate = FileProgressPublicationGate()
                        while offset < file.size {
                            try Task.checkCancellation()
                            let length = min(Limits.chunkBytes, Int(file.size - offset))
                            let chunk: ProductChunk = try await service.request(
                                "get",
                                parameters: ["id": file.id, "offset": String(offset), "length": String(length)],
                                feature: feature, target: deviceID)
                            try Task.checkCancellation()
                            guard generation == previewGeneration else { throw CancellationError() }
                            try await storage.write(chunk, at: offset, maximumLength: length)
                            offset += Int64(chunk.data.count)
                            if progressGate.shouldPublish(bytes: offset, total: file.size) {
                                previewProgress = Double(offset) / Double(file.size)
                            }
                        }
                    }
                    try Task.checkCancellation()
                    guard generation == previewGeneration, service.status?.deviceID == deviceID else {
                        throw CancellationError()
                    }
                    let saved = try await storage.finish(file)
                    try Task.checkCancellation()
                    guard generation == previewGeneration, service.status?.deviceID == deviceID else {
                        throw CancellationError()
                    }
                    previewURL = saved
                    verifiedPreview = (deviceID, item.id, previewRevision(item), file, saved)
                } catch {
                    await storage.discard()
                    throw error
                }
                let _: ProductReceipt? = try? await service.request(
                    "ackFile",
                    parameters: ["id": file.id], feature: feature, target: deviceID)
            } catch is CancellationError {
            } catch {
                if generation == previewGeneration {
                    let issue = FileTransferIssue.classify(error, direction: .receive)
                    previewError =
                        issue == .other ? L10n.render("원본을 열 수 없어요. 폰 연결과 파일 접근 권한을 확인하세요.") : issue.message(.receive)
                }
            }
        }
    }

    func refresh(
        _ kind: ProductRecentKind, automatic: Bool = false, keepingLoaded: Bool = false,
        everyLoadedPage: Bool = false
    ) async {
        if automatic, !permitsAutomaticContentDownloads(), !ContentDownloadExecution.userInitiated { return }
        if automatic, !restoredKinds.contains(kind), pages[kind] != nil, loadedScopes[kind] == scope(kind) { return }
        if kind == .photos {
            attemptedPreviewIDs = keepingLoaded ? attemptedPreviewIDs.intersection(inFlightPreviewIDs) : []
        }
        let previousScope = scope(kind)
        let retainCompleteScope =
            kind == .files && fileOrder.requiresCompleteScope && loadedScopes[kind] == previousScope
            && pages[kind]?.hasMore == false
        await AutomaticReadExecution.$prefetch.withValue(automatic || AutomaticReadExecution.prefetch) {
            await load(
                kind, offset: 0, appending: false, keepingLoaded: keepingLoaded, everyLoadedPage: everyLoadedPage)
            if retainCompleteScope, scope(kind) == previousScope, loadErrors[kind] == nil {
                await loadAll(kind)
            }
        }
    }

    func loadMore(_ kind: ProductRecentKind) async {
        if restoredKinds.contains(kind) {
            await refresh(kind)
            return
        }
        guard activeLoads[kind] == nil, let page = pages[kind], page.hasMore else { return }
        await load(kind, offset: page.nextOffset, appending: true)
    }

    func loadAll(_ kind: ProductRecentKind) async {
        let expectedScope = scope(kind)
        await loadIfNeeded(kind)
        while !Task.isCancelled, scope(kind) == expectedScope {
            if activeLoads[kind] != nil {
                for await _ in $isBusy.values {
                    if activeLoads[kind] == nil || Task.isCancelled { break }
                }
            }
            guard !Task.isCancelled, scope(kind) == expectedScope,
                loadErrors[kind] == nil, let page = pages[kind], page.hasMore
            else { return }
            await loadMore(kind)
            if pages[kind]?.nextOffset == page.nextOffset { return }
        }
    }

    func loadMore(_ kind: ProductRecentKind, after offset: Int) async {
        if let pending = activeLoads[kind], activeLoadKeys[kind]?.appending == false {
            let scope = scope(kind)
            await withCheckedContinuation { loadWaiters[pending, default: []].append($0) }
            guard self.scope(kind) == scope else { return }
        } else {
            guard pages[kind]?.nextOffset == offset else { return }
        }
        await loadMore(kind)
    }
    func thumbnailBecameVisible(_ item: ProductRecentItem, in snapshot: FileBrowserSnapshot<ProductRecentItem>? = nil) {
        visiblePreviewIDs.insert(item.id)
        manualPreviewIDs.insert(item.id)
        if thumbnailRevisions[item.id] != previewRevision(item) { startThumbnailLoading([item]) }
        if let snapshot { prefetch(around: item, in: snapshot) }
    }
    private func prefetch(around item: ProductRecentItem, in snapshot: FileBrowserSnapshot<ProductRecentItem>) {
        let order = snapshot.order
        guard let position = order.positions[item.id] else { return }
        var low = Int.max
        var high = Int.min
        for id in visiblePreviewIDs where id != item.id {
            guard let other = order.positions[id] else { continue }
            low = min(low, other)
            high = max(high, other)
        }
        let down = position > high ? true : position < low ? false : scrollDown
        let edge = down ? max(position, high) : min(position, low)
        let ahead = down ? scrollReach - edge : edge - scrollReach
        guard down != scrollDown || scrollOrder !== order || ahead <= Limits.prefetchRefill else { return }
        let positions = RecentThumbnailPipeline.prefetchPositions(beyond: edge, down: down, count: order.ids.count)
        scrollDown = down
        scrollOrder = order
        scrollReach = positions.last ?? edge
        let window = positions.map { snapshot.items[$0] }
        setScrollPrefetch(Set(window.map(\.id)))
        startThumbnailLoading(window)
    }
    private func setScrollPrefetch(_ ids: Set<String>) {
        let dropped = scrollPrefetchIDs.subtracting(ids)
        scrollPrefetchIDs = ids
        let unwanted = dropped.filter { queuedPreviewIDs.contains($0) && !thumbnailIsWanted($0) }
        guard !unwanted.isEmpty else { return }
        pendingPreviews.removeAll { unwanted.contains($0.id) }
        queuedPreviewIDs.subtract(unwanted)
        for id in unwanted { thumbnailStates[id] = nil }
    }
    private func clearScrollPrefetch() {
        setScrollPrefetch([])
        scrollOrder = nil
        scrollDown = true
        scrollReach = 0
    }
    func thumbnailBecameHidden(_ item: ProductRecentItem) {
        visiblePreviewIDs.remove(item.id)
        manualPreviewIDs.remove(item.id)
        thumbnailStates[item.id] = nil
        retryCounts[item.id] = nil
        prefetchPreviewIDs.remove(item.id)
        attemptedPreviewIDs.remove(item.id)
        pendingPreviews.removeAll { $0.id == item.id }
        queuedPreviewIDs.remove(item.id)
        if visiblePreviewIDs.isEmpty { clearScrollPrefetch() }
        cancelUnneededThumbnailBatch()
        if !thumbnailPipeline.cachedIDs.contains(item.id) {
            leases[item.id]?.value?.image = nil
            thumbnails.removeValue(forKey: item.id)
            thumbnailImages.removeValue(forKey: item.id)
            thumbnailRevisions.removeValue(forKey: item.id)
        }
    }
    func sort(_ kind: ProductRecentKind) -> ProductRecentSort { kind == .photos ? photoSort : fileSort }
    func descending(_ kind: ProductRecentKind) -> Bool { kind == .photos ? photoDescending : fileDescending }
    func setSort(_ value: ProductRecentSort, kind: ProductRecentKind) {
        if kind == .photos { photoSort = value } else { fileSort = value }
        defaults.set(value.rawValue, forKey: kind.rawValue + ".sort")
        if kind == .files {
            let stored = CatalogFileSort(rawValue: defaults.string(forKey: "files.browserSort") ?? "")
            fileOrder = stored?.remote == value ? stored! : (value == .modified ? .modified : .name)
            defaults.set(fileOrder.rawValue, forKey: "files.browserSort")
        }
    }
    func setFileOrder(_ order: CatalogFileSort) {
        defaults.set(order.rawValue, forKey: "files.browserSort")
        setSort(order.remote, kind: .files)
    }
    func setDescending(_ value: Bool, kind: ProductRecentKind) {
        if kind == .photos { photoDescending = value } else { fileDescending = value }
        defaults.set(value, forKey: kind.rawValue + ".descending")
    }
    func loadIfNeeded(_ kind: ProductRecentKind, automatic: Bool = false) async {
        if restoredKinds.contains(kind), service.status?.connected != true { return }
        if restoredKinds.contains(kind) || loadedScopes[kind] != scope(kind) || pages[kind] == nil {
            if automatic {
                await refresh(kind, automatic: true)
            } else {
                await ContentDownloadExecution.$userInitiated.withValue(true) { await refresh(kind) }
            }
        } else if !automatic, checkedAtTheTop.contains(kind), service.status?.connected == true {
            await ContentDownloadExecution.$userInitiated.withValue(true) {
                await refresh(kind, keepingLoaded: true, everyLoadedPage: true)
            }
        }
    }
    func fileWasSent(_ url: URL, device: String) {
        guard (service.status?.deviceID ?? contentDeviceID) == device, !blockedDevices.contains(device) else { return }
        checkedAtTheTop.insert(.files)
        let mime = FileTransferMetadata.mimeType(for: url)
        if mime.hasPrefix("image/") || mime.hasPrefix("video/") { checkedAtTheTop.insert(.photos) }
    }
    func warmAfterConnection() async {
        let generation = UUID()
        warmGeneration = generation
        warmingPreviews = true
        defer { if warmGeneration == generation { warmingPreviews = false } }
        await loadIfNeeded(.photos, automatic: true)
        if !Task.isCancelled, generation == warmGeneration { await thumbnailTask?.value }
    }
    private func scope(_ kind: ProductRecentKind) -> String {
        "\(range.rawValue)|\(kind == .files ? fileFolder : "")|\(service.status?.deviceID ?? contentDeviceID ?? "")|\(sort(kind).rawValue)|\(descending(kind))"
    }
    private func previewRevision(_ item: ProductRecentItem) -> String {
        "2:\(item.modifiedAtMilliseconds):\(item.size)"
    }

    private func load(
        _ kind: ProductRecentKind, offset: Int, appending: Bool, keepingLoaded: Bool = false,
        everyLoadedPage: Bool = false
    ) async {
        if let currentDevice = service.status?.deviceID, blockedDevices.contains(currentDevice) { return }
        let requestedRange: ProductRecentRange = kind == .files && !fileFolder.isEmpty ? .all : range
        let selectedRange = range
        let folder = kind == .files ? fileFolder : ""
        let deviceID = service.status?.deviceID
        let requestedSort = sort(kind)
        let requestedDescending = descending(kind)
        let scope = self.scope(kind)
        let key = LoadKey(scope: scope, offset: offset, appending: appending)
        if activeLoadKeys[kind] == key, let pending = activeLoads[kind] {
            await withCheckedContinuation { loadWaiters[pending, default: []].append($0) }
            if everyLoadedPage, !Task.isCancelled, self.scope(kind) == scope {
                await load(
                    kind, offset: offset, appending: appending, keepingLoaded: keepingLoaded, everyLoadedPage: true)
            }
            return
        }
        let checkedAtStart = !appending && checkedAtTheTop.remove(kind) != nil
        let sameScope = loadedScopes[kind] == scope
        let restored = restoredKinds.contains(kind)
        let kept =
            (keepingLoaded || restored) && !appending && sameScope
            ? pages[kind].flatMap { $0.items.isEmpty ? nil : $0 } : nil
        let keptState = (
            sequence: pageSequences[kind], paging: pagingKinds.contains(kind), access: pageAccess[kind],
            scan: scanIDs[kind]
        )
        var anchored =
            kept != nil && (keptState.paging || restored) && !everyLoadedPage && requestedDescending
            && requestedSort != .name
        var published = false
        if !appending {
            scanIDs[kind] = UUID().uuidString
            pageSequences[kind] = CatalogPageSequence()
            pagingKinds.remove(kind)
            pageAccess[kind] = nil
        }
        let scan = scanIDs[kind] ?? UUID().uuidString
        var desiredCount = anchored ? Limits.pageItems : max(Limits.pageItems, kept?.items.count ?? 0)
        let token = UUID()
        activeLoads[kind] = token
        activeLoadKeys[kind] = key
        loadErrors[kind] = nil
        catalogFailures[kind] = nil
        catalogStates[kind] = .loading
        if !sameScope { pages[kind] = nil }
        isBusy = true
        message = ""
        defer {
            if checkedAtStart, !published, activeLoads[kind] == token { checkedAtTheTop.insert(kind) }
            if sameScope, !published, activeLoads[kind] == token {
                pageSequences[kind] = keptState.sequence
                pageAccess[kind] = keptState.access
                scanIDs[kind] = keptState.scan
                if keptState.paging { pagingKinds.insert(kind) } else { pagingKinds.remove(kind) }
                if catalogStates[kind] == .loading, let page = pages[kind] {
                    catalogStates[kind] = keptState.paging ? (page.hasMore ? .partial : .complete) : .legacyRange
                }
            }
            if activeLoads[kind] == token {
                activeLoads[kind] = nil
                activeLoadKeys[kind] = nil
            }
            isBusy = !activeLoads.isEmpty
            let waiters = loadWaiters.removeValue(forKey: token) ?? []
            waiters.forEach { $0.resume() }
        }
        do {
            var fetched: [ProductRecentItem] = []
            var next: ProductRecentPage
            var cursor = offset
            var caughtUp = false
            func readPage(after sequence: CatalogPageSequence) async throws -> CatalogRead? {
                var sequence = sequence
                let request = try V2PageRequest(
                    requestID: UUID().uuidString.lowercased(), domain: kind == .photos ? .photos : .files,
                    query: [
                        "kind": .string(kind.rawValue), "range": .string(requestedRange.rawValue),
                        "folder": .string(folder),
                        "sort": .string(requestedSort.rawValue),
                        "direction": .string(requestedDescending ? "desc" : "asc"),
                    ],
                    cursor: sequence.cursor,
                    budgetBytes: anchored && AutomaticReadExecution.prefetch
                        ? Limits.automaticCheckBytes : Limits.pageBytes)
                let page: V2Page = try await service.request(
                    "recent",
                    parameters: [
                        "catalogPage": String(decoding: try V2JSON.encode(request), as: UTF8.self)
                    ],
                    feature: kind == .photos ? .photos : .files, target: deviceID)
                guard activeLoads[kind] == token, self.scope(kind) == scope else { return nil }
                try sequence.append(page, domain: kind == .photos ? .photos : .files)
                let items = page.items
                let rows = try await BackgroundWork.run {
                    try JSONDecoder().decode([ProductRecentItem].self, from: JSONEncoder().encode(items))
                }
                try Task.checkCancellation()
                guard activeLoads[kind] == token, self.scope(kind) == scope else { return nil }
                guard service.allows(kind == .photos ? .photos : .files) else { throw ProductError.remote("disabled") }
                return (sequence, rows, page.complete)
            }
            func catchUp(after expiry: Error) async throws -> CatalogRead? {
                let loadedCount = pages[kind]?.items.count ?? 0
                let loaded = Set((pages[kind]?.items ?? []).map(\.id))
                var sequence = CatalogPageSequence()
                var fresh: [ProductRecentItem] = []
                var complete = false
                repeat {
                    guard let read = try await readPage(after: sequence) else { return nil }
                    sequence = read.sequence
                    complete = read.complete
                    fresh += read.rows
                } while !complete && (fresh.count < loadedCount || fresh.last.map { loaded.contains($0.id) } != false)
                guard let anchor = fresh.lastIndex(where: { loaded.contains($0.id) }) else { throw expiry }
                return (sequence, fresh[(anchor + 1)...].filter { !loaded.contains($0.id) }, complete)
            }
            while true {
                try Task.checkCancellation()
                if pagingKinds.contains(kind) {
                    let sequence = pageSequences[kind] ?? CatalogPageSequence()
                    let read: CatalogRead?
                    if appending, !caughtUp, continuesFromTop.contains(kind) {
                        caughtUp = true
                        read = try await catchUp(after: ProductError.remote("cursor_expired"))
                    } else {
                        do { read = try await readPage(after: sequence) } catch ProductError.remote("cursor_expired")
                            where appending && sequence.cursor != nil && !caughtUp
                        {
                            caughtUp = true
                            read = try await catchUp(after: ProductError.remote("cursor_expired"))
                        }
                    }
                    guard let read else { return }
                    pageSequences[kind] = read.sequence
                    next = ProductRecentPage(
                        items: read.rows, range: requestedRange.rawValue,
                        access: pageAccess[kind] ?? "permission_required",
                        hasMore: !read.complete, nextOffset: cursor + read.rows.count)
                } else {
                    next = try await service.request(
                        "recent",
                        parameters: [
                            "kind": kind.rawValue, "range": requestedRange.rawValue, "folder": folder,
                            "offset": String(cursor),
                            "limit": String(min(Limits.pageItems, desiredCount - fetched.count)),
                            "sort": requestedSort.rawValue, "direction": requestedDescending ? "desc" : "asc",
                            "scan": scan,
                        ], feature: kind == .photos ? .photos : .files, target: deviceID)
                    if next.pagingAvailable == true {
                        guard activeLoads[kind] == token, self.scope(kind) == scope else { return }
                        pagingKinds.insert(kind)
                        pageSequences[kind] = CatalogPageSequence()
                        pageAccess[kind] = next.access
                        continue
                    }
                }
                try Task.checkCancellation()
                guard activeLoads[kind] == token, range == selectedRange,
                    kind != .files || fileFolder == folder, service.status?.deviceID == deviceID,
                    sort(kind) == requestedSort, descending(kind) == requestedDescending
                else { return }
                fetched += next.items
                guard next.nextOffset > cursor || !next.hasMore else { throw ProductError.invalidFile }
                cursor = next.nextOffset
                let reachesKept =
                    anchored && fetched.contains { row in kept?.items.contains { $0.id == row.id } == true }
                if !next.hasMore || fetched.count >= desiredCount || reachesKept && AutomaticReadExecution.prefetch {
                    if anchored, next.hasMore, let kept, desiredCount < kept.items.count,
                        !pagingKinds.contains(kind) || !reachesKept
                    {
                        anchored = false
                        desiredCount = kept.items.count
                        continue
                    }
                    break
                }
            }
            let combined: [ProductRecentItem]
            var continued = false
            if appending, let current = pages[kind] {
                combined = current.items + fetched
            } else if anchored, next.hasMore, let kept, pagingKinds.contains(kind),
                let last = fetched.last(where: { row in kept.items.contains { $0.id == row.id } }),
                let position = kept.items.firstIndex(where: { $0.id == last.id })
            {
                combined = fetched + kept.items[(position + 1)...]
                continued = true
            } else {
                combined = fetched
            }
            var seen = Set<String>()
            let items = combined.filter { seen.insert($0.id).inserted }
            if !appending, continued, AutomaticReadExecution.prefetch { checkedAtTheTop.insert(kind) }
            if let kept, continued, !restored, items == kept.items { return }
            if kind == .files && folder.isEmpty {
                fileRootFolders = items.filter { $0.isDirectory && $0.folder != nil }
            }
            if !continued { continuesFromTop.remove(kind) }
            if let kept, continued {
                if restored {
                    continuesFromTop.insert(kind)
                } else {
                    pageSequences[kind] = keptState.sequence
                    pageAccess[kind] = keptState.access
                    scanIDs[kind] = keptState.scan
                }
                next = ProductRecentPage(
                    items: [], range: next.range, access: restored ? next.access : kept.access, hasMore: kept.hasMore,
                    nextOffset: kept.nextOffset + items.count - kept.items.count, totalCount: next.totalCount)
            }
            published = true
            pages[kind] = ProductRecentPage(
                items: items, range: next.range, access: next.access,
                hasMore: next.hasMore, nextOffset: next.nextOffset, totalCount: next.totalCount)
            loadedScopes[kind] = scope
            contentDeviceID = deviceID
            restoredKinds.remove(kind)
            let offlineRows = Array(items.prefix(2_000))
            offlineContent[kind.rawValue] = OfflineRecentContent(
                scope: scope,
                page: ProductRecentPage(
                    items: offlineRows,
                    range: next.range, access: next.access, hasMore: next.hasMore || offlineRows.count < items.count,
                    nextOffset: offlineRows.count, totalCount: next.totalCount), folder: folder,
                range: selectedRange.rawValue, sort: requestedSort.rawValue, descending: requestedDescending)
            if let deviceID { writeOfflineContent(deviceID, whenPagingStops: appending) }
            if let deviceID {
                await receiptHydration?.load(
                    fetched, kind: kind, device: deviceID, ledger: receiveQueue.receipts,
                    isCurrent: {
                        self.activeLoads[kind] == token && self.scope(kind) == scope
                            && self.service.status?.deviceID == deviceID
                    })
            }
            guard activeLoads[kind] == token, service.status?.deviceID == deviceID, self.scope(kind) == scope else {
                return
            }
            catalogStates[kind] = pagingKinds.contains(kind) ? (next.hasMore ? .partial : .complete) : .legacyRange
            message = items.isEmpty ? emptyMessage(next.access, kind: kind) : countMessage(kind)
            if kind == .photos {
                if !appending, kept == nil {
                    thumbnailTask?.cancel()
                    thumbnailTask = nil
                    invalidateThumbnailGeneration()
                    pendingPreviews = []
                    queuedPreviewIDs = []
                    inFlightPreviews = [:]
                    prefetchPreviewIDs = []
                    clearScrollPrefetch()
                    attemptedPreviewIDs = []
                }
                let warm = Array((appending ? fetched : items).prefix(Limits.previewBatchItems))
                prefetchPreviewIDs.formUnion(warm.map(\.id))
                startThumbnailLoading(warm + items.filter { visiblePreviewIDs.contains($0.id) })
            }
        } catch is CancellationError {
            if activeLoads[kind] == token { message = countMessage(kind) }
        } catch {
            guard activeLoads[kind] == token, !Task.isCancelled else { return }
            message = error.localizedDescription
            loadErrors[kind] = message
            catalogFailures[kind] = CatalogFailure(error)
            catalogStates[kind] = .stale
            if !AutomaticReadExecution.prefetch { service.report(error) }
        }
    }

    private func countMessage(_ kind: ProductRecentKind) -> String {
        guard let page = pages[kind] else { return "" }
        if let total = page.totalCount, total > page.items.count {
            return L10n.render("\(page.items.count) / \(total)개")
        }
        return L10n.render("\(page.items.count)개")
    }

    private func urgentThumbnail(_ item: ProductRecentItem) -> Bool {
        visiblePreviewIDs.contains(item.id) || previewItem?.id == item.id
    }

    private func askedThumbnail(_ item: ProductRecentItem) -> Bool {
        urgentThumbnail(item) || manualPreviewIDs.contains(item.id)
    }

    private func startThumbnailLoading(_ items: [ProductRecentItem]) {
        if let device = service.status?.deviceID, blockedDevices.contains(device) { return }
        for item in items
        where FileDisplay.previewable(item) && thumbnailRevisions[item.id] != previewRevision(item)
            && inFlightPreviews[item.id] != previewRevision(item)
        {
            if !queuedPreviewIDs.insert(item.id).inserted {
                if let index = pendingPreviews.firstIndex(where: { $0.id == item.id }) { pendingPreviews[index] = item }
                continue
            }
            thumbnails[item.id] = nil
            thumbnailImages[item.id] = nil
            leases[item.id]?.value?.image = nil
            thumbnailStates[item.id] = .loading
            pendingPreviews.append(item)
        }
        let excess = pendingPreviews.count - RecentThumbnailPipeline.defaultMaximumTrackedItems
        if excess > 0 {
            let removals = pendingPreviews.sorted { !urgentThumbnail($0) && urgentThumbnail($1) }
            let removed = Set(removals.prefix(excess).map(\.id))
            for id in removed { thumbnailStates[id] = nil }
            attemptedPreviewIDs.subtract(removed)
            pendingPreviews.removeAll { removed.contains($0.id) }
            queuedPreviewIDs.subtract(removed)
            prefetchPreviewIDs.formIntersection(queuedPreviewIDs.union(inFlightPreviewIDs))
        }
        guard thumbnailTask == nil, !pendingPreviews.isEmpty, let target = service.status?.deviceID ?? contentDeviceID
        else { return }
        let generation = thumbnailGeneration
        thumbnailTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if thumbnailGeneration == generation {
                    thumbnailTask = nil
                    inFlightPreviews = [:]
                }
            }
            while !pendingPreviews.isEmpty, !Task.isCancelled {
                let urgent = pendingPreviews.filter { askedThumbnail($0) }
                let next = pendingPreviews.prefix(Limits.previewBatchItems)
                let candidates =
                    !urgent.isEmpty
                    ? Array(urgent.prefix(Limits.previewBatchItems))
                    : Array(
                        next.prefix(
                            next.contains { scrollPrefetchIDs.contains($0.id) }
                                ? Limits.requestItems : Limits.previewBatchItems))
                let taken = Set(candidates.map(\.id))
                pendingPreviews.removeAll { taken.contains($0.id) }
                if pendingPreviews.isEmpty { pendingPreviews = [] }
                for item in candidates { queuedPreviewIDs.remove(item.id) }
                let batch = candidates.filter { thumbnailIsWanted($0.id) }
                inFlightPreviews = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, previewRevision($0)) })
                let cached = await previewCache.readBatch(
                    device: target, namespace: "photo",
                    items: batch.map { ($0.id, previewRevision($0)) })
                guard thumbnailGeneration == generation, (service.status?.deviceID ?? contentDeviceID) == target,
                    !Task.isCancelled
                else { return }
                var missing: [ProductRecentItem] = []
                for item in batch {
                    guard !Task.isCancelled, thumbnailGeneration == generation else { return }
                    guard thumbnailIsWanted(item.id) else { continue }
                    if let bytes = cached[item.id] {
                        await storeThumbnail(bytes, item: item, generation: generation, target: target)
                        guard !Task.isCancelled, thumbnailGeneration == generation else { return }
                        if thumbnailRevisions[item.id] != previewRevision(item), thumbnailIsWanted(item.id) {
                            try? await previewCache.invalidate(device: target, namespace: "photo", id: item.id)
                            if attemptedPreviewIDs.insert(item.id).inserted { missing.append(item) }
                        }
                    } else if attemptedPreviewIDs.insert(item.id).inserted {
                        missing.append(item)
                    }
                }
                let asked = missing.filter { askedThumbnail($0) }
                let ahead = missing.filter { !askedThumbnail($0) }
                async let first = requestThumbnailBatch(
                    Array(asked.prefix(Limits.requestItems)), asked: true, target: target, generation: generation)
                async let second = requestThumbnailBatch(
                    Array(asked.dropFirst(Limits.requestItems)), asked: true, target: target, generation: generation)
                async let third = requestThumbnailBatch(
                    Array(ahead.prefix(Limits.requestItems)), asked: false, target: target, generation: generation)
                async let fourth = requestThumbnailBatch(
                    Array(ahead.dropFirst(Limits.requestItems)), asked: false, target: target, generation: generation)
                let results = await [first, second, third, fourth]
                let entries = results.flatMap(\.entries)
                let receivedIDs = Set(entries.map(\.id))
                let skipped = Set(results.flatMap(\.skipped))
                guard thumbnailGeneration == generation, (service.status?.deviceID ?? contentDeviceID) == target,
                    !Task.isCancelled
                else { return }
                if service.status?.deviceID != target { attemptedPreviewIDs.subtract(missing.map(\.id)) }
                let requested = Dictionary(uniqueKeysWithValues: missing.map { ($0.id, $0) })
                for item in missing {
                    if skipped.contains(item.id) {
                        attemptedPreviewIDs.remove(item.id)
                        thumbnailStates[item.id] = nil
                    } else if !receivedIDs.contains(item.id), thumbnailStates[item.id] == .loading {
                        thumbnailStates[item.id] = .failed(.unavailable)
                    }
                }
                for value in entries {
                    guard let item = requested[value.id] else { continue }
                    guard thumbnailIsWanted(item.id) else {
                        if value.error == nil, let bytes = value.data, !bytes.isEmpty,
                            bytes.count <= Limits.thumbnailBytes, value.mime == "image/jpeg"
                        {
                            try? await previewCache.write(
                                bytes, device: target, namespace: "photo", id: item.id, revision: previewRevision(item))
                        }
                        continue
                    }
                    if let error = value.error {
                        thumbnailStates[value.id] = .failed(RecentThumbnailFailure(code: error))
                        continue
                    }
                    guard let bytes = value.data, !bytes.isEmpty, bytes.count <= Limits.thumbnailBytes,
                        value.mime == "image/jpeg"
                    else {
                        thumbnailStates[item.id] = .failed(.invalidImage)
                        continue
                    }
                    await storeThumbnail(bytes, item: item, generation: generation, target: target)
                    if thumbnailRevisions[item.id] == previewRevision(item), thumbnailGeneration == generation {
                        try? await previewCache.write(
                            bytes, device: target, namespace: "photo", id: item.id, revision: previewRevision(item))
                    }
                }
                guard thumbnailGeneration == generation, !Task.isCancelled else { return }
                prefetchPreviewIDs.subtract(batch.map(\.id))
                for item in batch where queuedPreviewIDs.contains(item.id) { attemptedPreviewIDs.remove(item.id) }
                inFlightPreviews = [:]
                startThumbnailLoading(
                    missing.filter {
                        skipped.contains($0.id) && manualPreviewIDs.contains($0.id) && thumbnailIsWanted($0.id)
                    })
                let returned = batch.filter {
                    visiblePreviewIDs.contains($0.id) && !skipped.contains($0.id) && thumbnailStates[$0.id] == nil
                        && thumbnailRevisions[$0.id] != previewRevision($0)
                }
                attemptedPreviewIDs.subtract(returned.map(\.id))
                startThumbnailLoading(returned)
                attemptedPreviewIDs.formIntersection(visiblePreviewIDs)
                let retainedIDs = thumbnailPipeline.cachedIDs
                thumbnailStates = thumbnailStates.filter {
                    visiblePreviewIDs.contains($0.key) || queuedPreviewIDs.contains($0.key)
                        || retainedIDs.contains($0.key) || previewItem?.id == $0.key
                }
                scheduleThumbnailRetry()
            }
        }
    }
    private func requestThumbnailBatch(
        _ requestedItems: [ProductRecentItem], asked: Bool, target: String, generation: UUID
    ) async -> (entries: [ProductPreviewEntry], skipped: Set<String>) {
        let items = asked || permitsAutomaticContentDownloads() ? requestedItems : []
        let skipped = Set(requestedItems.map(\.id)).subtracting(items.map(\.id))
        guard service.status?.deviceID == target, service.allows(.photos), !items.isEmpty,
            let encoded = try? JSONEncoder().encode(items.map(\.id)),
            let ids = String(data: encoded, encoding: .utf8)
        else { return ([], skipped) }
        do {
            let batch: ProductPreviewBatch = try await ContentDownloadExecution.$userInitiated.withValue(asked) {
                try await AutomaticReadExecution.$prefetch.withValue(!asked) {
                    try await service.request(
                        "recentThumbnails", parameters: ["ids": ids], feature: .photos, target: target)
                }
            }
            return (batch.entries, skipped)
        } catch {
            guard !Task.isCancelled, thumbnailGeneration == generation, service.status?.deviceID == target else {
                return ([], skipped)
            }
            let reason = RecentThumbnailFailure(error)
            for item in items { thumbnailStates[item.id] = .failed(reason) }
            return ([], skipped)
        }
    }
    private func thumbnailIsWanted(_ id: String) -> Bool {
        visiblePreviewIDs.contains(id) || prefetchPreviewIDs.contains(id) || scrollPrefetchIDs.contains(id)
            || previewItem?.id == id
    }

    private func cancelUnneededThumbnailBatch() {
        guard !inFlightPreviewIDs.isEmpty, !inFlightPreviewIDs.contains(where: thumbnailIsWanted) else { return }
        thumbnailTask?.cancel()
        thumbnailTask = nil
        invalidateThumbnailGeneration()
        attemptedPreviewIDs.subtract(inFlightPreviewIDs)
        inFlightPreviews = [:]
        startThumbnailLoading([])
    }

    private func storeThumbnail(_ bytes: Data, item: ProductRecentItem, generation: UUID, target: String) async {
        guard thumbnailIsWanted(item.id), !Task.isCancelled else { return }
        let decode = Task.detached(priority: .utility) { FileThumbnailDecoder.decode(bytes) }
        let decoded = await withTaskCancellationHandler {
            await decode.value
        } onCancel: {
            decode.cancel()
        }
        if decoded == nil, thumbnailGeneration == generation { thumbnailStates[item.id] = .failed(.invalidImage) }
        guard let decoded, !Task.isCancelled, thumbnailGeneration == generation,
            (service.status?.deviceID ?? contentDeviceID) == target, thumbnailIsWanted(item.id)
        else { return }
        for id in thumbnailPipeline.insert(
            id: item.id, encodedByteCount: bytes.count,
            decodedByteCount: decoded.bytesPerRow * decoded.height,
            keeping: Set((pages[.photos]?.items ?? []).prefix(RecentThumbnailPipeline.homeItems).map(\.id)))
        {
            thumbnails.removeValue(forKey: id)
            thumbnailImages.removeValue(forKey: id)
            thumbnailRevisions.removeValue(forKey: id)
            if !visiblePreviewIDs.contains(id) { leases[id]?.value?.image = nil }
        }
        thumbnailStates[item.id] = .ready
        manualPreviewIDs.remove(item.id)
        let revision = previewRevision(item)
        let image = NSImage(cgImage: decoded, size: .zero)
        if let lease = leases[item.id]?.value, lease.key == "\(target)|\(item.id)|\(revision)" {
            lease.image = image
        }
        retryCounts[item.id] = nil
        thumbnails[item.id] = bytes
        thumbnailImages[item.id] = image
        thumbnailRevisions[item.id] = revision
        attemptedPreviewIDs.remove(item.id)
        prefetchPreviewIDs.remove(item.id)
    }

    func thumbnailLease(_ item: ProductRecentItem) -> RecentThumbnailLease {
        let key = "\(service.status?.deviceID ?? contentDeviceID ?? "")|\(item.id)|\(previewRevision(item))"
        if let lease = leases[item.id]?.value, lease.key == key { return lease }
        leases[item.id]?.value?.image = nil
        let lease = RecentThumbnailLease(
            key: key, image: thumbnailRevisions[item.id] == previewRevision(item) ? thumbnailImages[item.id] : nil)
        leases = leases.filter { $0.value.value != nil }
        leases[item.id] = WeakThumbnailLease(lease)
        return lease
    }
    func retryThumbnail(_ item: ProductRecentItem) {
        attemptedPreviewIDs.remove(item.id)
        retryCounts[item.id] = nil
        manualPreviewIDs.insert(item.id)
        prefetchPreviewIDs.insert(item.id)
        ContentDownloadExecution.$userInitiated.withValue(true) { startThumbnailLoading([item]) }
    }
    func connectivityReturned() {
        for id in visiblePreviewIDs { retryCounts[id] = nil }
        let missing = (pages[.photos]?.items ?? []).filter {
            visiblePreviewIDs.contains($0.id) && thumbnailStates[$0.id] == .failed(.unavailable)
        }
        attemptedPreviewIDs.subtract(missing.map(\.id))
        startThumbnailLoading(missing)
        scheduleThumbnailRetry()
    }
    private func scheduleThumbnailRetry() {
        guard retryTask == nil, service.status?.connected == true else { return }
        let candidates = (pages[.photos]?.items ?? []).filter {
            guard visiblePreviewIDs.contains($0.id), case .failed(let reason) = thumbnailStates[$0.id] else {
                return false
            }
            return reason.transient && (retryCounts[$0.id] ?? 0) < 2
                && (permitsAutomaticContentDownloads() || manualPreviewIDs.contains($0.id))
        }
        guard !candidates.isEmpty else { return }
        let generation = thumbnailGeneration
        let delay = candidates.map { retryCounts[$0.id] ?? 0 }.max() == 1 ? 2.0 : 0.5
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, generation == thumbnailGeneration else { return }
            retryTask = nil
            for item in candidates where visiblePreviewIDs.contains(item.id) {
                retryCounts[item.id, default: 0] += 1
                attemptedPreviewIDs.remove(item.id)
            }
            startThumbnailLoading(candidates.filter { visiblePreviewIDs.contains($0.id) })
        }
    }
    private func invalidateThumbnailGeneration() {
        retryTask?.cancel()
        retryTask = nil
        thumbnailGeneration = UUID()
    }
    func quiesce(device: String) async throws {
        blockedDevices.insert(device)
        receiptHydration?.invalidate()
        receiveQueue.receipts.applyHydrated(
            [:], replacing: Set(receiveQueue.receipts.entries.keys.filter { $0.deviceID == device }))
        await previewCache.quiesce(device: device)
        if retiringQueues[device] == nil, service.status?.deviceID == device || contentDeviceID == device {
            let thumbnail = thumbnailTask
            let preview = previewTask
            retiringQueues[device] = receiveQueue
            reset()
            await thumbnail?.value
            await preview?.value
        }
        guard retiringQueues[device]?.isBusy != true else { throw V2Error.busy }
        retiringQueues[device] = nil
    }
    func resume(device: String) async {
        blockedDevices.remove(device)
        await previewCache.resume(device: device)
    }

    private func emptyMessage(_ access: String, kind: ProductRecentKind) -> String {
        switch access {
        case "permission_required":
            kind == .photos
                ? L10n.render("폰에서 사진 접근을 허용해 주세요.")
                : L10n.render("폰에서 파일 접근을 허용해 주세요.")
        case "folder_required": L10n.render("폰에서 파일 접근을 허용해 주세요.")
        default: range == .thirtyDays ? L10n.render("최근 30일 항목이 없어요.") : L10n.render("표시할 항목이 없어요.")
        }
    }
}
