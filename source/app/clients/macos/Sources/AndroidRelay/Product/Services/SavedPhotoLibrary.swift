import AVFoundation
import AndroidRelayCore
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct SavedPhoto: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let path: String
    let bookmark: Data?
    let savedAt: Date
    let size: Int64
    let mime: String
    var deviceID: String? = nil

    var isVideo: Bool { mime.baseMIMEType.hasPrefix("video/") }
    func currentSize(_ availability: SavedMediaAvailability?) -> Int64 {
        if case .available(let version) = availability { return Int64(clamping: version.bytes) }
        return size
    }

    init(
        id: UUID, name: String, path: String, bookmark: Data?, savedAt: Date, size: Int64,
        mime: String = "image/jpeg", deviceID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.bookmark = bookmark
        self.savedAt = savedAt
        self.size = size
        self.mime = mime
        self.deviceID = deviceID
    }

    private enum CodingKeys: String, CodingKey { case id, name, path, bookmark, savedAt, size, mime, deviceID }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        path = try c.decode(String.self, forKey: .path)
        bookmark = try c.decodeIfPresent(Data.self, forKey: .bookmark)
        savedAt = try c.decode(Date.self, forKey: .savedAt)
        size = try c.decode(Int64.self, forKey: .size)
        deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID)
        mime =
            try c.decodeIfPresent(String.self, forKey: .mime)
            ?? (["mp4": "video/mp4", "mov": "video/quicktime", "m4v": "video/x-m4v", "webm": "video/webm"][
                URL(fileURLWithPath: name).pathExtension.lowercased()] ?? "image/jpeg")
    }
}

private struct SavedPhotoIndex: Sendable {
    let url: URL
    private(set) var writable = false

    mutating func load() throws -> [SavedPhoto] {
        do {
            let items = try JSONDecoder().decode([SavedPhoto].self, from: Data(contentsOf: url))
                .sorted { $0.savedAt > $1.savedAt }.uniqueIdentities()
            writable = true
            return items
        } catch {
            let directory = url.deletingLastPathComponent()
            if (error as? CocoaError)?.code == .fileReadNoSuchFile {
                writable = true
                if !FileManager.default.fileExists(atPath: directory.path) { return [] }
            } else {
                writable =
                    error is DecodingError
                    && (try? FileManager.default.moveItem(
                        at: url,
                        to:
                            directory
                            .appendingPathComponent("photos-damaged-\(UUID().uuidString).json"))) != nil
            }
            throw error
        }
    }

    mutating func register(_ item: SavedPhoto, in items: inout [SavedPhoto]) throws {
        if !writable { items = (try? load()) ?? [] }
        var next = items
        let url = URL(fileURLWithPath: item.path).standardizedFileURL
        if let position = next.firstIndex(where: {
            $0.path == item.path && FileThumbnailDecoder.resolve($0).standardizedFileURL == url
        }) {
            let old = next[position]
            next[position] = SavedPhoto(
                id: old.id, name: item.name, path: item.path, bookmark: item.bookmark,
                savedAt: item.savedAt, size: item.size, mime: item.mime, deviceID: item.deviceID ?? old.deviceID)
        } else {
            next.append(item)
        }
        next.sort { $0.savedAt > $1.savedAt }
        try persist(next)
        items = next
    }

    func relinking(_ old: SavedPhoto, to url: URL, in items: [SavedPhoto]) throws -> [SavedPhoto] {
        let item = try SavedPhotoLibrary.prepareMedia(url, mime: nil, deviceID: old.deviceID)
        let alreadySaved = items.contains {
            $0.id != old.id && FileThumbnailDecoder.resolve($0).standardizedFileURL == url.standardizedFileURL
        }
        let next = items.compactMap { entry -> SavedPhoto? in
            guard entry.id == old.id else { return entry }
            if alreadySaved { return nil }
            return SavedPhoto(
                id: old.id, name: item.name, path: item.path, bookmark: item.bookmark,
                savedAt: old.savedAt, size: item.size, mime: item.mime, deviceID: old.deviceID)
        }
        try persist(next)
        return next
    }

    func persist(_ items: [SavedPhoto]) throws {
        guard writable else { throw SavedMediaFailure.storage }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(items).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

@MainActor final class SavedPhotoLibrary: ObservableObject {
    static let shared = SavedPhotoLibrary(backgroundIO: true)
    @Published private(set) var items: [SavedPhoto] = [] {
        didSet {
            contentRevision &+= 1
            let retained = Set(items.map(\.id))
            failures = failures.filter { retained.contains($0.key) }
        }
    }
    private(set) var contentRevision: UInt64 = 0
    private enum Problem {
        case missingIndex, damagedIndex, registration, copy

        static func reading(_ error: Error) -> Self {
            (error as? CocoaError)?.code == .fileReadNoSuchFile ? .missingIndex : .damagedIndex
        }

        var message: String {
            switch self {
            case .missingIndex: L10n.render("사진 저장함 색인을 찾지 못했어요. 새 파일을 저장하면 다시 만들어요.")
            case .damagedIndex: L10n.render("사진 저장함 색인이 손상되어 불러오지 못했어요.")
            case .registration: L10n.render("파일은 저장됐지만 사진 저장함에 추가하지 못했어요.")
            case .copy: L10n.render("이미지를 복사할 수 없어요. 파일과 이미지 크기를 확인해 주세요.")
            }
        }
    }
    @Published private var issue: Problem?
    var problem: String? { issue?.message }
    @Published private(set) var isLoading = false
    private var pendingDiskOperations = 0
    @Published private(set) var availability: [UUID: SavedMediaAvailability] = [:]
    @Published private(set) var failures: [UUID: SavedMediaFailure] = [:]
    @Published private(set) var failure: SavedMediaFailure?
    var unscopedRecordCount: Int { items.filter { $0.deviceID == nil }.count }
    private var cacheGeneration = UUID()
    private var copyTasks: [UUID: Task<Void, Never>] = [:]
    private var blockedDevices = Set<String>()
    private var thumbnailTasks: [SavedMediaCacheKey: Task<CGImage?, Never>] = [:]
    private let thumbnails = FileThumbnailCache<SavedMediaCacheKey, NSImage>()
    private let durations = FileThumbnailCache<SavedMediaCacheKey, Double?>()
    private(set) var thumbnailDecodeCount = 0
    private var index: SavedPhotoIndex
    private let diskStore: SavedPhotoDiskStore?
    private var diskTask: Task<Void, Never>?
    init(directory: URL? = nil, importCameraReceipts: Bool = true, backgroundIO: Bool = false) {
        let directory =
            directory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(RelayIdentity.current.storageName)/Photo Library", isDirectory: true)
        index = SavedPhotoIndex(url: directory.appendingPathComponent("photos.json"))
        diskStore = backgroundIO ? SavedPhotoDiskStore(index: index) : nil
        reload()
        if importCameraReceipts { migrateCameraReceipts(from: .standard) }
    }
    func migrateCameraReceipts(from defaults: UserDefaults) {
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("camera.received.") {
            guard let path = value as? String else { continue }
            let url = URL(fileURLWithPath: path)
            func finish(_ failure: SavedMediaFailure?) -> Bool {
                guard
                    failure == nil || failure == .unsupportedMedia
                        || (failure == .missing
                            && FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
                else { return false }
                defaults.removeObject(forKey: key)
                return true
            }
            if let diskStore {
                enqueueDiskOperation(recording: true, cameraReceipt: finish) {
                    try await diskStore.register(url, mime: nil, deviceID: nil)
                }
            } else {
                let prior = (issue, failure)
                record(url)
                if finish(failure), failure != nil { (issue, failure) = prior }
            }
        }
    }
    func reload() {
        invalidateMediaCaches()
        availability = [:]
        if let diskStore {
            enqueueDiskOperation { try await diskStore.reload() }
            return
        }
        do {
            items = try index.load()
            issue = nil
        } catch {
            items = []
            issue = .reading(error)
        }
    }
    func record(_ url: URL) { record(url, mime: nil) }
    func record(_ url: URL, mime declaredMime: String?, deviceID: String? = nil) {
        guard deviceID.map({ !blockedDevices.contains($0) }) ?? true else {
            failure = .removedDevice
            return
        }
        if let diskStore {
            enqueueDiskOperation(recording: true) {
                try await diskStore.register(url, mime: declaredMime, deviceID: deviceID)
            }
            return
        }
        do {
            try registerMedia(url, mime: declaredMime, deviceID: deviceID)
        } catch {
            failure = (error as? SavedMediaFailure) ?? .storage
            issue = .registration
        }
    }
    func registerMedia(_ url: URL, mime declaredMime: String?, deviceID: String? = nil) throws {
        guard deviceID.map({ !blockedDevices.contains($0) }) ?? true else { throw SavedMediaFailure.removedDevice }
        if let diskStore {
            enqueueDiskOperation(recording: true) {
                try await diskStore.register(url, mime: declaredMime, deviceID: deviceID)
            }
            return
        }
        do {
            let item = try Self.prepareMedia(url, mime: declaredMime, deviceID: deviceID)
            try index.register(item, in: &items)
            issue = nil
            failure = nil
        } catch {
            failure = (error as? SavedMediaFailure) ?? .storage
            issue = .registration
            throw error
        }
    }
    @discardableResult func recordAndWait(_ url: URL, mime: String? = nil, deviceID: String? = nil) async
        -> SavedMediaRegistration
    {
        record(url, mime: mime, deviceID: deviceID)
        await diskTask?.value
        if failure == nil,
            items.contains(where: { $0.path == url.path && (deviceID == nil || $0.deviceID == deviceID) })
        {
            return .registered
        }
        return .failed(failure ?? .storage)
    }
    func reloadAndWait() async {
        reload()
        await diskTask?.value
    }

    private func mutate(itemIDs: Set<UUID> = [], _ operation: @escaping @Sendable () async throws -> [SavedPhoto])
        async throws
    {
        let previous = diskTask
        pendingDiskOperations += 1
        isLoading = true
        let task = Task { @MainActor in
            await previous?.value
            defer {
                pendingDiskOperations -= 1
                isLoading = pendingDiskOperations > 0
            }
            do {
                let next = try await operation()
                items = next
                failure = nil
                issue = nil
                invalidateMediaCaches()
                failures = failures.filter { !itemIDs.contains($0.key) }
            } catch {
                let reason = (error as? SavedMediaFailure) ?? .storage
                failure = reason
                failures.merge(items.filter { itemIDs.contains($0.id) }.map { ($0.id, reason) }) { _, new in new }
                throw reason
            }
        }
        diskTask = Task { _ = try? await task.value }
        try await task.value
    }
    private func enqueueDiskOperation(
        recording: Bool = false, cameraReceipt: ((SavedMediaFailure?) -> Bool)? = nil,
        _ operation: @escaping @Sendable () async throws -> [SavedPhoto]
    ) {
        let previous = diskTask
        pendingDiskOperations += 1
        isLoading = true
        diskTask = Task { [weak self] in
            await previous?.value
            defer {
                if let self {
                    self.pendingDiskOperations -= 1
                    self.isLoading = self.pendingDiskOperations > 0
                }
            }
            do {
                let next = try await operation()
                _ = cameraReceipt?(nil)
                guard let self else { return }
                self.items = next
                self.issue = nil
                self.failure = nil
                if !recording { self.invalidateMediaCaches() }
            } catch {
                guard let self else { return }
                let reason = (error as? SavedMediaFailure) ?? .storage
                if cameraReceipt?(reason) == true { return }
                self.failure = reason
                if recording {
                    self.issue = .registration
                } else {
                    self.items = []
                    self.issue = .reading(error)
                }
            }
        }
    }

    nonisolated fileprivate static func prepareMedia(_ url: URL, mime declaredMime: String?, deviceID: String? = nil)
        throws -> SavedPhoto
    {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let properties: URLResourceValues
        do {
            properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey])
            guard properties.isRegularFile == true else { throw SavedMediaFailure.unsupportedMedia }
            let reader = try FileHandle(forReadingFrom: url)
            try reader.close()
        } catch let error as SavedMediaFailure { throw error } catch let error as CocoaError
            where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
        {
            throw SavedMediaFailure.missing
        } catch { throw SavedMediaFailure.inaccessible }
        let mime =
            declaredMime ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
            ?? (["mp4": "video/mp4", "mov": "video/quicktime", "m4v": "video/x-m4v", "webm": "video/webm"][
                url.pathExtension.lowercased()] ?? "image/jpeg")
        let type = mime.baseMIMEType
        if type.hasPrefix("video/") {
            guard ["video/mp4", "video/quicktime", "video/x-m4v", "video/webm"].contains(type),
                AVURLAsset(url: url).isPlayable, !AVURLAsset(url: url).tracks(withMediaType: .video).isEmpty
            else { throw SavedMediaFailure.unsupportedMedia }
        } else {
            guard type.hasPrefix("image/"),
                let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                CGImageSourceGetCount(source) > 0
            else { throw SavedMediaFailure.unsupportedMedia }
        }
        let bookmark = try? url.bookmarkData(options: .withSecurityScope)
        return SavedPhoto(
            id: UUID(), name: url.lastPathComponent, path: url.path, bookmark: bookmark,
            savedAt: properties.creationDate ?? Date(), size: Int64(properties.fileSize ?? 0), mime: mime,
            deviceID: deviceID)
    }

    func url(for item: SavedPhoto) -> URL {
        FileThumbnailDecoder.resolve(item)
    }
    func image(for item: SavedPhoto) -> NSImage? {
        guard !item.isVideo else { return nil }
        let url = url(for: item)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return NSImage(contentsOf: url)
    }
    func open(_ item: SavedPhoto) {
        withSecurityScopedURL(for: item) { failures[item.id] = NSWorkspace.shared.open($0) ? nil : .inaccessible }
    }
    func copy(_ item: SavedPhoto) {
        guard item.deviceID.map({ !blockedDevices.contains($0) }) ?? true else { return }
        let pasteboard = NSPasteboard.relay
        let request = PasteboardReplacement.beginRequest(for: pasteboard.name, changeCount: pasteboard.changeCount)
        let queue = ClipboardImageCopyQueue.shared
        let token = queue.begin()
        copyTasks[token] = Task {
            defer {
                request.finish()
                copyTasks.removeValue(forKey: token)
                queue.cancel(token)
            }
            guard !Task.isCancelled, queue.isCurrent(token), items.contains(item),
                item.deviceID.map({ !blockedDevices.contains($0) }) ?? true
            else { return }
            let bytes: Data?
            do {
                bytes = try await queue.decode(token) {
                    let url = FileThumbnailDecoder.resolve(item)
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try ClipboardImageFile.png(at: url)
                }
            } catch is CancellationError { return } catch { bytes = nil }
            guard !Task.isCancelled, queue.isCurrent(token), items.contains(item),
                item.deviceID.map({ !blockedDevices.contains($0) }) ?? true,
                request.matches(changeCount: pasteboard.changeCount)
            else { return }
            guard let bytes else {
                issue = .copy
                return
            }
            _ = await PasteboardReplacement.write(
                to: pasteboard, request: request,
                stillCurrent: {
                    queue.isCurrent(token) && self.items.contains(item)
                        && (item.deviceID.map({ !self.blockedDevices.contains($0) }) ?? true)
                }
            ) { [.png: bytes] }
        }
    }
    func showInFinder(_ item: SavedPhoto) {
        withSecurityScopedURL(for: item) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }
    func thumbnail(_ item: SavedPhoto) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let generation = cacheGeneration
        guard let version = await checkedVersion(item), generation == cacheGeneration else { return nil }
        let key = SavedMediaCacheKey(id: item.id, version: version)
        if let image = thumbnails.value(for: key) { return image }
        let task = thumbnailTasks[key] ?? Task.detached(priority: .utility) { FileThumbnailDecoder.decode(item) }
        thumbnailTasks[key] = task
        defer { if thumbnailTasks[key] == task { thumbnailTasks[key] = nil } }
        guard let decoded = await task.value, !Task.isCancelled, generation == cacheGeneration,
            await checkedVersion(item) == version, generation == cacheGeneration
        else { return nil }
        if let image = thumbnails.value(for: key) { return image }
        let image = NSImage(cgImage: decoded, size: .zero)
        thumbnailDecodeCount += 1
        thumbnails.insert(image, for: key, cost: decoded.bytesPerRow * decoded.height)
        return image
    }

    func duration(_ item: SavedPhoto) async -> Double? {
        guard item.isVideo else { return nil }
        guard !Task.isCancelled else { return nil }
        let generation = cacheGeneration
        guard let version = await checkedVersion(item), generation == cacheGeneration else { return nil }
        let key = SavedMediaCacheKey(id: item.id, version: version)
        if let cached = durations.value(for: key) { return cached }
        let task = Task.detached(priority: .utility) {
            let url = FileThumbnailDecoder.resolve(item)
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let duration = try? await AVURLAsset(url: url).load(.duration) else { return nil as Double? }
            let seconds = CMTimeGetSeconds(duration)
            return seconds.isFinite && seconds >= 0 ? seconds : nil
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, generation == cacheGeneration, await checkedVersion(item) == version,
            generation == cacheGeneration
        else { return nil }
        durations.insert(result, for: key, cost: MemoryLayout<Double>.size)
        return result
    }

    private func invalidateMediaCaches() {
        thumbnailTasks.values.forEach { $0.cancel() }
        thumbnailTasks.removeAll()
        cacheGeneration = UUID()
        thumbnails.removeAll()
        durations.removeAll()
    }
    private func checkedVersion(_ item: SavedPhoto) async -> SavedMediaVersion? {
        let generation = cacheGeneration
        let state = await Task.detached(priority: .utility) { SavedMediaVersion.inspect(item) }.value
        guard generation == cacheGeneration, !Task.isCancelled else { return nil }
        availability[item.id] = state
        if case .available(let version) = state { return version }
        return nil
    }
    func refreshAvailability() async {
        let revision = contentRevision
        let values = items
        let states = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: values.map { ($0.id, SavedMediaVersion.inspect($0)) })
        }.value
        guard !Task.isCancelled, revision == contentRevision else { return }
        if states != availability {
            availability = states
            contentRevision &+= 1
        }
    }
    func forget(_ id: UUID) async throws {
        try await forget([id])
    }
    func forget(_ ids: Set<UUID>) async throws {
        let removedPaths = Set(items.filter { ids.contains($0.id) }.map(\.path))
        if let diskStore {
            try await mutate(itemIDs: ids) { try await diskStore.forget(ids) }
        } else {
            let index = index
            let next = items.filter { !ids.contains($0.id) }
            try await mutate(itemIDs: ids) {
                try await Task.detached(priority: .utility) {
                    try index.persist(next)
                    return next
                }.value
            }
        }
        availability = availability.filter { !ids.contains($0.key) }
        for (key, value) in UserDefaults.standard.dictionaryRepresentation()
        where key.hasPrefix("camera.received.") && (value as? String).map(removedPaths.contains) == true {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    func relink(_ id: UUID, to url: URL) async throws {
        if let diskStore {
            try await mutate(itemIDs: [id]) { try await diskStore.relink(id, to: url) }
        } else {
            guard let old = items.first(where: { $0.id == id }),
                old.deviceID.map({ !blockedDevices.contains($0) }) ?? true
            else {
                failure = .removedDevice
                if items.contains(where: { $0.id == id }) { failures[id] = .removedDevice }
                throw SavedMediaFailure.removedDevice
            }
            let index = index
            let existing = items
            try await mutate(itemIDs: [id]) {
                try await Task.detached(priority: .utility) {
                    try index.relinking(old, to: url, in: existing)
                }.value
            }
        }
        await refreshAvailability()
    }
    func forgetUnscopedMetadata(confirmed: Bool) async throws {
        guard confirmed else { throw SavedMediaFailure.confirmationRequired }
        if let diskStore {
            try await mutate { try await diskStore.forgetUnscoped() }
        } else {
            let next = items.filter { $0.deviceID != nil }
            let index = index
            try await mutate {
                try await Task.detached(priority: .utility) {
                    try index.persist(next)
                    return next
                }.value
            }
        }
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("camera.received.") {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    func quiesce(device: String) async {
        blockedDevices.insert(device)
        invalidateMediaCaches()
        for (ticket, task) in copyTasks {
            task.cancel()
            ClipboardImageCopyQueue.shared.cancel(ticket)
        }
        copyTasks.removeAll()
        await diskStore?.quiesce(device)
        await diskTask?.value
    }
    func resume(device: String) async {
        blockedDevices.remove(device)
        await diskStore?.resume(device)
    }
    @discardableResult func removeMetadata(device: String) async throws -> Int {
        let before = items.filter { $0.deviceID == device }.count
        if let diskStore {
            try await mutate { try await diskStore.remove(device) }
        } else {
            let next = items.filter { $0.deviceID != device }
            let index = index
            try await mutate {
                try await Task.detached(priority: .utility) {
                    try index.persist(next)
                    return next
                }.value
            }
        }
        availability = availability.filter { key, _ in items.contains { $0.id == key } }
        return before
    }

    private func withSecurityScopedURL(for item: SavedPhoto, operation: (URL) -> Void) {
        let resolved = url(for: item)
        let access = resolved.startAccessingSecurityScopedResource()
        defer { if access { resolved.stopAccessingSecurityScopedResource() } }
        operation(resolved)
    }
}

typealias SavedMedia = SavedPhoto
typealias SavedMediaLibrary = SavedPhotoLibrary

private actor SavedPhotoDiskStore {
    private var index: SavedPhotoIndex
    private var items: [SavedPhoto] = []
    private var blocked = Set<String>()
    init(index: SavedPhotoIndex) { self.index = index }
    func reload() throws -> [SavedPhoto] {
        do {
            items = try index.load()
            return items
        } catch {
            items = []
            throw error
        }
    }
    func register(_ url: URL, mime: String?, deviceID: String?) throws -> [SavedPhoto] {
        guard deviceID.map({ !blocked.contains($0) }) ?? true else { throw SavedMediaFailure.removedDevice }
        let item = try SavedPhotoLibrary.prepareMedia(url, mime: mime, deviceID: deviceID)
        try index.register(item, in: &items)
        return items
    }
    func quiesce(_ device: String) { blocked.insert(device) }
    func resume(_ device: String) { blocked.remove(device) }
    func forgetUnscoped() throws -> [SavedPhoto] { try commit(items.filter { $0.deviceID != nil }) }
    func forget(_ ids: Set<UUID>) throws -> [SavedPhoto] { try commit(items.filter { !ids.contains($0.id) }) }
    func relink(_ id: UUID, to url: URL) throws -> [SavedPhoto] {
        guard let old = items.first(where: { $0.id == id }), old.deviceID.map({ !blocked.contains($0) }) ?? true else {
            throw SavedMediaFailure.removedDevice
        }
        items = try index.relinking(old, to: url, in: items)
        return items
    }
    func remove(_ device: String) throws -> [SavedPhoto] { try commit(items.filter { $0.deviceID != device }) }
    private func commit(_ next: [SavedPhoto]) throws -> [SavedPhoto] {
        try index.persist(next)
        items = next
        return next
    }

}
