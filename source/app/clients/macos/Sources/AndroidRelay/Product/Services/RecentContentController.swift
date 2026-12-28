import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor protocol RecentContentRequesting: AnyObject {
    var status: ProductStatus? { get }
    var isConnected: Bool { get }
    var mainDeviceID: String? { get }
    func allows(_ feature: ProductFeature) -> Bool
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String], feature: ProductFeature?, target: String?, as type: T.Type
    ) async throws -> T
    func report(_ error: Error)
    func streamPreparedFile(_ file: ProductFile, to destination: URL, feature: ProductFeature, target: String)
        async throws -> Bool
}

extension RecentContentRequesting {
    var isConnected: Bool { status?.connected == true }
    var mainDeviceID: String? { status?.deviceID }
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

struct HomePhotoSelection {
    private(set) var items: [ProductRecentItem] = []
    private(set) var isRecent = true
    private var knownCount = 0

    mutating func update(_ page: ProductRecentPage, sort: ProductRecentSort, descending: Bool) {
        let limit = RecentThumbnailPipeline.homeItems
        let fewer = page.totalCount.map { $0 < knownCount } ?? false
        knownCount = page.totalCount ?? page.items.count
        let complete = !page.hasMore && (page.totalCount ?? 0) <= page.items.count
        let newestFirst =
            sort == .created && descending && (!complete || page.items.first?.createdAtMilliseconds != nil)
        if page.items.isEmpty || newestFirst {
            items = Array(page.items.prefix(limit))
            isRecent = true
        } else if complete, page.items.contains(where: { ($0.createdAtMilliseconds ?? $0.modifiedAtMilliseconds) > 0 })
        {
            let created = page.items.contains { $0.createdAtMilliseconds != nil }
            func date(_ photo: ProductRecentItem) -> Int64 {
                created ? photo.createdAtMilliseconds ?? 0 : photo.modifiedAtMilliseconds
            }
            items.removeAll(keepingCapacity: true)
            for photo in page.items {
                let index =
                    items.firstIndex {
                        date(photo) == date($0) ? photo.id < $0.id : date(photo) > date($0)
                    } ?? items.count
                if index < limit {
                    items.insert(photo, at: index)
                    if items.count > limit { items.removeLast() }
                }
            }
            isRecent = true
        } else if complete || fewer || !isRecent || items.count != limit {
            items = Array(page.items.prefix(limit))
            isRecent = false
        }
    }
}

@MainActor final class RecentContentController: ObservableObject {
    private(set) var receiveQueue: FileReceiveQueue
    let receiptHydration: FileReceiptHydration?
    let destinationAction = ReceiveDestinationAction()
    struct VerifiedPreview {
        let device: String
        let kind: ProductRecentKind
        let item: String
        let revision: String
        let file: ProductFile
        let url: URL
    }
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
    private(set) var homePhotos = HomePhotoSelection()
    private(set) var fileRootFolders: [ProductRecentItem] = []
    @Published private(set) var loadErrors: [ProductRecentKind: String] = [:]
    @Published private(set) var thumbnails: [String: Data] = [:]
    @Published private(set) var thumbnailImages: [String: NSImage] = [:]
    @Published var range: ProductRecentRange = .all {
        didSet {
            if oldValue != range {
                if range.days == nil { homePhotos = HomePhotoSelection() }
                restoreOfflinePagesForSelectedRange()
            }
        }
    }
    @Published var fileRange: ProductRecentRange = .all {
        didSet { if oldValue != fileRange { restoreOfflinePagesForSelectedRange() } }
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
    private let catalogView = UUID().uuidString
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
    private var loadedRevisions: [ProductRecentKind: Int64] = [:]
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
    @Published private(set) var verifiedPreview: VerifiedPreview?
    var previewURL: URL? { previewItem.flatMap { original(for: $0, kind: previewKind)?.url } }
    @Published private(set) var previewProgress: Double = 0
    enum PreviewError: Equatable {
        case tooLarge
        case transfer(FileTransferIssue)

        var canRetry: Bool { self != .tooLarge }
        var message: String {
            switch self {
            case .tooLarge: L10n.render("사진이 너무 커서 다운로드한 뒤 미리볼 수 있어요.")
            case .transfer(.other): L10n.render("원본을 열 수 없어요. 폰 연결과 파일 접근 권한을 확인하세요.")
            case .transfer(let issue): issue.message(.receive)
            }
        }
    }
    @Published private(set) var previewError: PreviewError?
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
        let revision: Int64?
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

    var photosLimited: Bool? {
        if let status = service.status { return status.photosLimited }
        return offlineContent[ProductRecentKind.photos.rawValue]?.photosLimited
    }

    func offlineContentSnapshot() -> [String: OfflineRecentContent] {
        offlineContent
    }
    func restoreOfflineContent(_ content: [String: OfflineRecentContent], device: String) {
        guard !blockedDevices.contains(device), contentDeviceID == nil || contentDeviceID == device else { return }
        contentDeviceID = device
        let first = pages.isEmpty && offlineContent.isEmpty
        func saved(_ kind: ProductRecentKind) -> ProductRecentRange? {
            guard first else { return nil }
            return content[kind.rawValue].flatMap {
                ProductRecentRange(rawValue: $0.folder.isEmpty ? $0.range ?? $0.page.range : $0.page.range)
            }
        }
        let initialRange = saved(.photos)
        let initialFileRange = saved(.files)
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
        if let initialFileRange { fileRange = initialFileRange }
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
            guard pages[kind] == nil, var stored = offlineContent[kind.rawValue],
                stored.folder == (kind == .files ? fileFolder : ""),
                (stored.folder.isEmpty ? stored.range ?? stored.page.range : stored.page.range)
                    == catalogRange(kind).rawValue,
                stored.scope == scope(kind, stored: stored)
            else { continue }
            stored.range = catalogRange(kind).rawValue
            pages[kind] = stored.page
            loadedScopes[kind] = scope(kind, stored: stored)
            restoredKinds.insert(kind)
            continuesFromTop.remove(kind)
            catalogStates[kind] = .stale
            if kind == .files, stored.folder.isEmpty {
                fileRootFolders = stored.page.items.filter { $0.isDirectory && $0.folder != nil }
            }
            if kind == .photos {
                homePhotos.update(
                    stored.page, sort: stored.sort.flatMap(ProductRecentSort.init(rawValue:)) ?? photoSort,
                    descending: stored.descending ?? photoDescending)
                let warm = previewBatch(stored.page.items)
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
            loadedRevisions[kind] = nil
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
        loadedRevisions = [:]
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
        homePhotos = HomePhotoSelection()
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
        let copies =
            verifiedPreview.map { receiveIDs(device: $0.device, item: $0.item, revision: $0.revision, kind: $0.kind) }
            ?? []
        verifiedPreview = nil
        previewBusy = false
        previewNote = ""
        if let directory = previewDirectory {
            Task.detached(priority: .utility) { [receiveQueue] in
                await previousTask?.value
                for id in copies { _ = await receiveQueue.result(for: id) }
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

    private func currentDevice(_ device: String, kind: ProductRecentKind) -> Bool {
        !blockedDevices.contains(device) && (service.mainDeviceID ?? contentDeviceID) == device
            && (service.status?.deviceID ?? device) == device && service.status?.policy[kind.rawValue] != false
    }

    private func original(for item: ProductRecentItem, kind: ProductRecentKind) -> VerifiedPreview? {
        guard let source = verifiedPreview, source.kind == kind, source.item == item.id,
            source.revision == previewRevision(item), item.mime.baseMIMEType.hasPrefix("image/"),
            contentDeviceID == source.device, currentDevice(source.device, kind: kind),
            service.isConnected || FileManager.default.fileExists(atPath: source.url.path)
        else { return nil }
        return source
    }

    func receiveDevice(for items: [ProductRecentItem], kind: ProductRecentKind) -> String? {
        guard !items.isEmpty else { return nil }
        if service.isConnected, let device = service.status?.deviceID {
            guard (contentDeviceID ?? device) == device, !blockedDevices.contains(device) else { return nil }
            return device
        }
        guard let device = contentDeviceID, items.allSatisfy({ original(for: $0, kind: kind)?.device == device }) else {
            return nil
        }
        return device
    }

    func originalURL() async -> URL? {
        guard let item = previewItem, let device = contentDeviceID, currentDevice(device, kind: previewKind) else {
            return nil
        }
        if let previewURL { return previewURL }
        let generation = previewGeneration
        let key = fileReceiptKey(item, kind: previewKind)
        let saved = await receiveQueue.receipts.verify(key, revision: ProductRoot.fileRevision(item))
        guard generation == previewGeneration, currentDevice(device, kind: previewKind), !Task.isCancelled else {
            return nil
        }
        if case .available(let url) = saved { return url }
        if previewTask == nil, let id = receiveID(for: item, kind: previewKind),
            receiveQueue.transfers.contains(where: { $0.id == id && $0.running })
        {
            let saved = await receiveQueue.result(for: id)
            guard generation == previewGeneration, currentDevice(device, kind: previewKind), !Task.isCancelled else {
                return nil
            }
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

    func copyPreview(to pasteboard: NSPasteboard = .relay) async {
        previewNote = ""
        guard let device = contentDeviceID, currentDevice(device, kind: previewKind) else { return }
        let queue = ClipboardImageCopyQueue.shared
        let ticket = queue.begin()
        let generation = previewGeneration
        let request = PasteboardReplacement.beginRequest(for: pasteboard.name, changeCount: pasteboard.changeCount)
        let task = Task {
            defer {
                request.finish()
                previewCopyTasks.removeValue(forKey: ticket)
                queue.cancel(ticket)
            }
            guard let url = await originalURL(), !Task.isCancelled, queue.isCurrent(ticket),
                generation == previewGeneration, currentDevice(device, kind: previewKind),
                request.matches(changeCount: pasteboard.changeCount)
            else { return }
            let bytes: Data?
            do {
                bytes = try await queue.decode(ticket) { try ClipboardImageFile.png(at: url) }
            } catch is CancellationError { return } catch { bytes = nil }
            guard !Task.isCancelled, queue.isCurrent(ticket), generation == previewGeneration,
                currentDevice(device, kind: previewKind),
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
                        && self.currentDevice(device, kind: self.previewKind)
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
        guard job.deviceID == (service.status?.deviceID ?? contentDeviceID) else { return nil }
        return enqueueReceive(
            item, kind: kind, into: directory, name: job.name, exactName: exactName, receipt: job.receipt,
            receiptRevision: job.revision,
            reconcile: job.reconcile, again: job.again
        ) { _, attempt in
            guard let url = try await job.run(attempt) else { throw ProductError.invalidFile }
            return url
        }
    }

    func receiveID(for item: ProductRecentItem, kind: ProductRecentKind) -> UUID? {
        guard let device = service.status?.deviceID ?? contentDeviceID else { return nil }
        let ids = receiveIDs(device: device, item: item.id, revision: previewRevision(item), kind: kind)
        return receiveQueue.transfers.first {
            ids.contains($0.id) && $0.state != .failed && $0.state != .cancelled && $0.state != .finished
        }?.id
    }

    private func receiveIDs(device: String, item: String, revision: String, kind: ProductRecentKind) -> Set<UUID> {
        let prefix = device + "|" + kind.rawValue + "|" + item + "|" + revision + "|"
        return Set(receiveJobs.filter { $0.key.hasPrefix(prefix) }.values)
    }

    func enqueueReceive(
        _ item: ProductRecentItem, kind: ProductRecentKind, into directory: URL,
        name: String? = nil, exactName: Bool = false, receipt: FileReceiptKey? = nil, receiptRevision: String? = nil,
        reconcile: (@MainActor (FileTransferAttempt, _ cancel: Bool) async throws -> FileTransferPhase)? = nil,
        again: (@MainActor (_ folder: URL?) -> FileTransferJob?)? = nil,
        download: @escaping @MainActor (ProductRecentItem, FileTransferAttempt) async throws -> URL
    ) -> UUID? {
        guard let device = receiveDevice(for: [item], kind: kind) else { return nil }
        let ready = original(for: item, kind: kind)
        let revision = previewRevision(item)
        let localName = name ?? item.name
        let job = FileTransferJob(
            direction: .receive, name: localName, deviceID: device,
            receipt: receipt ?? FileReceiptKey(deviceID: device, itemID: item.id),
            revision: receiptRevision ?? revision,
            destination: directory, reconcile: reconcile, again: again
        ) { [weak self] attempt in
            guard let self, currentDevice(device, kind: kind) else { throw ProductError.changedDevice }
            if ready == nil, !attempt.journaled, previewKind == kind, previewItem?.id == item.id,
                previewItem.map({ previewRevision($0) }) == revision
            {
                await previewTask?.value
            }
            try Task.checkCancellation()
            guard currentDevice(device, kind: kind) else { throw ProductError.changedDevice }
            guard !attempt.journaled, let source = ready ?? original(for: item, kind: kind) else {
                guard service.isConnected else { throw ProductError.notConnected }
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
        return enqueue(job, for: item, kind: kind, exactName: exactName)
    }

    private func enqueue(
        _ request: FileTransferJob, for item: ProductRecentItem, kind: ProductRecentKind, exactName: Bool
    ) -> UUID? {
        let device = request.deviceID
        guard let directory = request.destination, currentDevice(device, kind: kind) else { return nil }
        let key =
            device + "|" + kind.rawValue + "|" + item.id + "|" + previewRevision(item) + "|"
            + (exactName ? "promise:" : "")
            + directory.appendingPathComponent(request.name).standardizedFileURL.path
        let live = Set(receiveQueue.transfers.map(\.id))
        receiveJobs = receiveJobs.filter { live.contains($0.value) }
        if let id = receiveJobs[key], let row = receiveQueue.transfers.first(where: { $0.id == id }),
            ![.failed, .cancelled, .finished].contains(row.state)
        {
            if row.state == .paused {
                guard service.isConnected else { return nil }
                receiveQueue.resume(id)
            }
            return id
        }
        var job = request
        job.enqueueRetry = { [weak self] next in
            guard let self, service.isConnected else { return nil }
            let latest = pages[kind]?.items.first { $0.id == item.id } ?? item
            return enqueue(next, for: latest, kind: kind, exactName: false)
        }
        let id = receiveQueue.enqueue(job)
        receiveJobs[key] = id
        return id
    }

    private func downloadOriginal(_ item: ProductRecentItem, kind: ProductRecentKind) {
        previewBusy = true
        previewError = nil
        let generation = previewGeneration
        let deviceID = service.isConnected ? service.status?.deviceID : nil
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
                guard let deviceID else { throw ProductError.notConnected }
                guard item.mime.baseMIMEType.hasPrefix("image/") else { throw ProductError.invalidFile }
                guard item.size <= Limits.originalBytes else {
                    previewError = .tooLarge
                    return
                }
                let file = try await service.prepareRecent(item.id, kind: kind, target: deviceID, preview: true)
                try Task.checkCancellation()
                guard generation == previewGeneration, file.size > 0 else { throw ProductError.invalidFile }
                guard file.size <= Limits.originalBytes else {
                    previewError = .tooLarge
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
                    guard generation == previewGeneration, currentDevice(deviceID, kind: kind) else {
                        throw CancellationError()
                    }
                    let saved = try await storage.finish(file)
                    try Task.checkCancellation()
                    guard generation == previewGeneration, currentDevice(deviceID, kind: kind) else {
                        throw CancellationError()
                    }
                    verifiedPreview = VerifiedPreview(
                        device: deviceID, kind: kind, item: item.id, revision: previewRevision(item), file: file,
                        url: saved)
                    previewBusy = false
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
                    previewError = .transfer(FileTransferIssue.classify(error, direction: .receive))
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
                let page = pages[kind], page.hasMore
            else { return }
            await loadMore(kind)
            if loadErrors[kind] != nil || pages[kind]?.nextOffset == page.nextOffset { return }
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
    func catalogRevision(_ kind: ProductRecentKind) -> Int64? {
        kind == .photos ? service.status?.photoLibraryRevision : service.status?.fileLibraryRevision
    }
    private func libraryChanged(_ kind: ProductRecentKind) -> Bool {
        catalogRevision(kind).map { $0 != loadedRevisions[kind] } == true
    }
    func folderScan(_ kind: ProductRecentKind) -> String? {
        guard loadedScopes[kind] == scope(kind), !restoredKinds.contains(kind), !libraryChanged(kind) else {
            return nil
        }
        return scanIDs[kind]
    }
    func loadIfNeeded(_ kind: ProductRecentKind, automatic: Bool = false) async {
        if restoredKinds.contains(kind), service.status?.connected != true { return }
        let checkedOnlyAtTop = checkedAtTheTop.contains(kind)
        if restoredKinds.contains(kind) || loadedScopes[kind] != scope(kind) || pages[kind] == nil {
            if automatic {
                await refresh(kind, automatic: true)
            } else {
                await ContentDownloadExecution.$userInitiated.withValue(true) { await refresh(kind) }
            }
        } else if !automatic, checkedOnlyAtTop || libraryChanged(kind), service.status?.connected == true {
            await ContentDownloadExecution.$userInitiated.withValue(true) {
                await refresh(kind, keepingLoaded: true, everyLoadedPage: checkedOnlyAtTop)
            }
        }
    }
    func fileWasSent(_ url: URL, device: String) {
        guard (service.status?.deviceID ?? contentDeviceID) == device, !blockedDevices.contains(device) else { return }
        checkedAtTheTop.insert(.files)
        let mime = FileTransferMetadata.mimeType(for: url)
        if mime.isPhotoOrVideoMIMEType { checkedAtTheTop.insert(.photos) }
    }
    func warmAfterConnection() async {
        let generation = UUID()
        warmGeneration = generation
        warmingPreviews = true
        defer { if warmGeneration == generation { warmingPreviews = false } }
        await loadIfNeeded(.photos, automatic: true)
        if !Task.isCancelled, generation == warmGeneration { await thumbnailTask?.value }
    }
    func catalogRange(_ kind: ProductRecentKind) -> ProductRecentRange {
        kind == .files ? fileRange : range
    }
    func setCatalogRange(_ value: ProductRecentRange, kind: ProductRecentKind) {
        if kind == .files { fileRange = value } else { range = value }
    }
    private func scope(_ kind: ProductRecentKind, stored: OfflineRecentContent? = nil) -> String {
        let period = stored?.range ?? stored?.page.range ?? catalogRange(kind).rawValue
        let order = stored?.sort ?? sort(kind).rawValue
        let reverse = stored?.descending ?? descending(kind)
        return
            "\(period)|\(kind == .files ? fileFolder : "")|\(service.status?.deviceID ?? contentDeviceID ?? "")|\(order)|\(reverse)"
    }
    private func previewRevision(_ item: ProductRecentItem) -> String {
        "2:\(item.modifiedAtMilliseconds):\(item.size)"
    }

    private func load(
        _ kind: ProductRecentKind, offset: Int, appending: Bool, keepingLoaded: Bool = false,
        everyLoadedPage: Bool = false
    ) async {
        if let currentDevice = service.status?.deviceID, blockedDevices.contains(currentDevice) { return }
        let requestedRange = catalogRange(kind)
        let revision = catalogRevision(kind)
        let folder = kind == .files ? fileFolder : ""
        let deviceID = service.status?.deviceID
        let requestedSort = sort(kind)
        let requestedDescending = descending(kind)
        let scope = self.scope(kind)
        let key = LoadKey(scope: scope, revision: revision, offset: offset, appending: appending)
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
        let keptState = (sequence: pageSequences[kind], paging: pagingKinds.contains(kind), access: pageAccess[kind])
        let previous = (state: catalogStates[kind], failure: catalogFailures[kind], error: loadErrors[kind])
        var anchored =
            kept != nil && (keptState.paging || restored) && !everyLoadedPage && !libraryChanged(kind)
            && requestedDescending && requestedSort != .name
        var published = false
        if !appending {
            pageSequences[kind] = CatalogPageSequence(retaining: anchored ? keptState.sequence?.snapshot : nil)
            pagingKinds.remove(kind)
            pageAccess[kind] = nil
        }
        let scan = (appending ? scanIDs[kind] : nil) ?? UUID().uuidString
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
                if keptState.paging { pagingKinds.insert(kind) } else { pagingKinds.remove(kind) }
                if catalogStates[kind] == .loading, let page = pages[kind] {
                    catalogStates[kind] = keptState.paging ? (page.hasMore ? .partial : .complete) : .legacyRange
                }
            }
            if !published, activeLoads[kind] == token, catalogStates[kind] == .loading { catalogStates[kind] = nil }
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
                var query: [String: V2JSONValue] = [
                    "kind": .string(kind.rawValue), "range": .string(requestedRange.rawValue),
                    "folder": .string(folder),
                    "sort": .string(requestedSort.rawValue), "direction": .string(requestedDescending ? "desc" : "asc"),
                    "catalogView": .string(catalogView),
                ]
                if let retained = sequence.retainedSnapshot { query["retainedSnapshot"] = .string(retained) }
                let request = try V2PageRequest(
                    requestID: UUID().uuidString.lowercased(), domain: kind == .photos ? .photos : .files,
                    query: query, cursor: sequence.cursor,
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
                        pageAccess[kind] = next.access
                        continue
                    }
                }
                try Task.checkCancellation()
                guard activeLoads[kind] == token, catalogRange(kind) == requestedRange,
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
            if !appending {
                if kind == .photos, requestedRange.days == nil, let revision, revision != loadedRevisions[kind] {
                    homePhotos = HomePhotoSelection()
                }
                scanIDs[kind] = scan
                loadedRevisions[kind] = revision
            }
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
                }
                next = ProductRecentPage(
                    items: [], range: next.range, access: restored ? next.access : kept.access, hasMore: kept.hasMore,
                    nextOffset: kept.nextOffset + items.count - kept.items.count, totalCount: next.totalCount)
            }
            published = true
            let page = ProductRecentPage(
                items: items, range: next.range, access: next.access,
                hasMore: next.hasMore, nextOffset: next.nextOffset, totalCount: next.totalCount)
            if kind == .photos, requestedRange.days == nil {
                homePhotos.update(page, sort: requestedSort, descending: requestedDescending)
            }
            pages[kind] = page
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
                range: requestedRange.rawValue, sort: requestedSort.rawValue, descending: requestedDescending,
                photosLimited: kind == .photos ? service.status?.photosLimited : nil)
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
                let warm = previewBatch(appending ? fetched : items)
                prefetchPreviewIDs.formUnion(warm.map(\.id))
                startThumbnailLoading(warm + items.filter { visiblePreviewIDs.contains($0.id) })
            }
        } catch let error where error is CancellationError || Task.isCancelled {
            guard activeLoads[kind] == token else { return }
            if sameScope, !published {
                catalogStates[kind] = previous.state
                catalogFailures[kind] = previous.failure
                loadErrors[kind] = previous.error
            }
            message = loadErrors[kind] ?? countMessage(kind)
        } catch {
            guard activeLoads[kind] == token else { return }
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

    private func previewBatch(_ rows: [ProductRecentItem]) -> [ProductRecentItem] {
        let first = rows.prefix(Limits.previewBatchItems)
        let missing = homePhotos.items.filter { photo in
            thumbnailRevisions[photo.id] != previewRevision(photo) && !first.contains { $0.id == photo.id }
        }
        return missing + first.prefix(Limits.previewBatchItems - missing.count)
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
                            bytes.count <= Limits.thumbnailBytes, value.mime?.baseMIMEType == "image/jpeg"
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
                        value.mime?.baseMIMEType == "image/jpeg"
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
            keeping: Set(homePhotos.items.map(\.id)))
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
        default:
            switch catalogRange(kind) {
            case .thirtyDays: L10n.render("최근 30일 항목이 없어요.")
            case .dates: L10n.render("이 기간의 항목이 없어요.")
            case .all: L10n.render("표시할 항목이 없어요.")
            }
        }
    }
}
