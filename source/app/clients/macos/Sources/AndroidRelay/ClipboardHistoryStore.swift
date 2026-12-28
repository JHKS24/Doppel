import AndroidRelayCore
import AppKit
import Combine
import CryptoKit
import Foundation
import UniformTypeIdentifiers

enum ClipboardHistoryKind: String, Codable, Sendable {
    case text
    case image
}

enum ClipboardHistorySource: String, Codable, Sendable {
    case mac, phone, unknown
}

enum ClipboardHistoryFilter: String, CaseIterable, Sendable {
    case all, pinned, images
}

struct ClipboardCurrentItem: Equatable, Sendable {
    let item: ClipboardHistoryItem
    let source: ClipboardHistorySource
    let copiedAt: Date
    var isOnPhone: Bool
}

struct ClipboardHistoryItem: Identifiable, Equatable, Sendable {
    let id: String
    let kind: ClipboardHistoryKind
    let createdAt: Date
    var isPinned: Bool
    let text: String?
    let imagePasteboardType: String?
    let byteCount: Int
    var source: ClipboardHistorySource = .unknown
    let fingerprint: String
    var lastOrderedAt: Date? = nil
    var orderingDate: Date { lastOrderedAt ?? createdAt }

    var isSensitiveText: Bool { text.map(ClipboardTextPrivacy.requiresOneTime) ?? false }
    var previewText: String? { isSensitiveText ? L10n.render("민감한 내용, 미리보기 숨김") : text }
}

@MainActor
protocol ClipboardHistoryWriting {
    var changeCount: Int? { get }
    func writeText(_ text: String) async -> Bool
    func writeImage(pasteboardType: String, read: () async throws -> Data) async -> Bool
}
extension ClipboardHistoryWriting { var changeCount: Int? { nil } }

@MainActor
struct SystemClipboardHistoryWriter: ClipboardHistoryWriting {
    let pasteboard: NSPasteboard
    let encodeText: @Sendable (String) -> Data
    var changeCount: Int? { pasteboard.changeCount }

    init(pasteboard: NSPasteboard = .relay, encodeText: @escaping @Sendable (String) -> Data = { Data($0.utf8) }) {
        self.pasteboard = pasteboard
        self.encodeText = encodeText
    }

    func writeText(_ text: String) async -> Bool {
        await ClipboardPrivacy.writeReceivedText(text, oneTimeSensitive: false, to: pasteboard, encode: encodeText)
    }

    func writeImage(pasteboardType: String, read: () async throws -> Data) async -> Bool {
        guard !Task.isCancelled else { return false }
        let request = PasteboardReplacement.beginRequest(for: pasteboard.name, changeCount: pasteboard.changeCount)
        defer { request.finish() }
        guard let data = try? await read(), !Task.isCancelled else { return false }
        return await PasteboardReplacement.write(to: pasteboard, request: request) {
            guard let type = UTType(pasteboardType), type.conforms(to: .image) else { return nil }
            return [NSPasteboard.PasteboardType(pasteboardType): data]
        }
    }
}

enum ClipboardHistoryStoreError: Error {
    case invalidLimit
    case invalidItem
    case invalidImage
    case oversizedImage
    case oversizedText, historyFull, keyUnavailable, loadIncomplete, asynchronousReadRequired
    case cleanupInProgress
}

enum ClipboardHistoryLoadState: Equatable, Sendable {
    case loading, ready, locked, partial(unreadable: Int), failed
}
enum ClipboardHistoryOperationState: Equatable, Sendable {
    case idle, saving, saved, failed(ClipboardHistoryFailure)
}
enum ClipboardHistoryFailure: Equatable, Sendable {
    case keyUnavailable, read, write, oversizedText, oversizedImage, historyFull, incompleteLoad, invalidItem,
        cleanupInProgress
}
private struct ClipboardHistorySnapshot: Sendable {
    let items: [ClipboardHistoryItem]
    let current: ClipboardCurrentItem?
    let retentionLimit: Int
    let payloadLimitBytes: Int64
    let loadState: ClipboardHistoryLoadState
}

@MainActor final class ClipboardHistoryStore: ObservableObject {
    nonisolated static let maximumItems = 50
    nonisolated static let maximumTextBytes = 64 * 1_024
    nonisolated static let defaultPayloadLimitMiB = 256
    nonisolated static let payloadLimitMiBRange = 1...4_096
    nonisolated static let bytesPerMiB: Int64 = 1_048_576
    nonisolated static func boundedPayloadLimit(_ bytes: Int64) -> Int64 {
        min(max(bytes, bytesPerMiB), Int64(payloadLimitMiBRange.upperBound) * bytesPerMiB)
    }
    nonisolated static func boundedLimit(_ value: Int) -> Int { value <= 0 ? maximumItems : min(value, maximumItems) }
    @Published private(set) var items: [ClipboardHistoryItem] = [] {
        didSet {
            itemsRevision &+= 1
            searchCache.removeAll()
        }
    }
    @Published private(set) var itemsRevision = 0
    @Published private(set) var retentionLimit: Int
    @Published private(set) var payloadLimitBytes: Int64
    var retainedPayloadBytes: Int64 { items.reduce(0) { $0 + Int64($1.byteCount) } }
    @Published private(set) var current: ClipboardCurrentItem?
    @Published private(set) var loadState: ClipboardHistoryLoadState = .loading
    @Published private(set) var operationState: ClipboardHistoryOperationState = .idle
    @Published private(set) var imageReadFailures: [String: ClipboardHistoryFailure] = [:]
    let automation = ClipboardObservationCoordinator()
    let foregroundCapture = ClipboardForegroundCaptureController()
    @Published var manualReceive = ClipboardReceiveTracker()
    @Published var workspaceNotice = ClipboardNoticeState()
    let deviceNamespace: String?
    private let disk: ClipboardHistoryDisk
    private let searchCache = ClipboardSearchCache()
    private let thumbnails = ClipboardHistoryThumbnailCache()
    private let now: () -> Date
    private var tail: Task<Void, Never>?
    private var currentGeneration = 0
    private var acceptingWork = true

    init(
        directory: URL? = nil, deviceNamespace: String? = nil,
        encryptionKey: @escaping () throws -> SymmetricKey = {
            try RelayConfigurationKeychain().historyEncryptionKey()
        },
        limit: Int = ClipboardTuning.defaultRetention,
        payloadLimitBytes: Int64 = Int64(defaultPayloadLimitMiB) * bytesPerMiB,
        fileManager: FileManager = .default,
        imageTypeValidator: @escaping @Sendable (String) -> Bool = { UTType($0)?.conforms(to: .image) == true },
        now: @escaping () -> Date = Date.init
    ) {
        retentionLimit = Self.boundedLimit(limit)
        self.payloadLimitBytes = Self.boundedPayloadLimit(payloadLimitBytes)
        self.now = now
        self.deviceNamespace = deviceNamespace
        if let deviceNamespace { precondition(Self.validNamespace(deviceNamespace)) }
        disk = ClipboardHistoryDisk(
            directory: directory, deviceNamespace: deviceNamespace, encryptionKey: encryptionKey, limit: limit,
            payloadLimitBytes: Self.boundedPayloadLimit(payloadLimitBytes), fileManager: fileManager,
            imageTypeValidator: imageTypeValidator, now: now)
        let task = enqueue { try $0.load() }
        tail = Task { _ = try? await task.value }
    }

    private func publish(_ snapshot: ClipboardHistorySnapshot, currentGeneration: Int) {
        let removed = Set(items.map(\.id)).subtracting(snapshot.items.map(\.id))
        for id in removed {
            thumbnails.invalidate(id: id)
            imageReadFailures.removeValue(forKey: id)
        }
        if items != snapshot.items { items = snapshot.items }
        retentionLimit = snapshot.retentionLimit
        payloadLimitBytes = snapshot.payloadLimitBytes
        if self.currentGeneration == currentGeneration { current = snapshot.current }
        loadState = snapshot.loadState
    }

    private func enqueue<T: Sendable>(
        reportsOperation: Bool = true,
        _ action: @escaping @Sendable (ClipboardHistoryDisk) throws -> T
    ) -> Task<T, Error> {
        let previous = tail
        let disk = disk
        let currentGeneration = currentGeneration
        let task = Task { @MainActor in
            await previous?.value
            guard acceptingWork else { throw ClipboardHistoryStoreError.cleanupInProgress }
            if reportsOperation { operationState = .saving }
            do {
                let (value, snapshot) = try await disk.perform { disk in (try action(disk), disk.snapshot()) }
                publish(snapshot, currentGeneration: currentGeneration)
                if reportsOperation { operationState = .saved }
                return value
            } catch {
                let snapshot = try? await disk.perform { $0.snapshot() }
                if let snapshot { publish(snapshot, currentGeneration: currentGeneration) }
                let failure = Self.failure(error)
                if failure == .keyUnavailable {
                    loadState = .locked
                } else if loadState == .loading {
                    loadState = .failed
                }
                operationState = .failed(failure)
                throw error
            }
        }
        tail = Task { _ = try? await task.value }
        return task
    }

    private static func failure(_ error: Error) -> ClipboardHistoryFailure {
        switch error {
        case ClipboardHistoryStoreError.keyUnavailable: .keyUnavailable
        case ClipboardHistoryStoreError.oversizedText: .oversizedText
        case ClipboardHistoryStoreError.oversizedImage: .oversizedImage
        case ClipboardHistoryStoreError.historyFull: .historyFull
        case ClipboardHistoryStoreError.loadIncomplete: .incompleteLoad
        case ClipboardHistoryStoreError.invalidItem, ClipboardHistoryStoreError.invalidImage: .invalidItem
        case ClipboardHistoryStoreError.cleanupInProgress: .cleanupInProgress
        default: .write
        }
    }

    func waitForPendingOperations() async { await tail?.value }
    func reload() async throws {
        guard acceptingWork else { throw ClipboardHistoryStoreError.cleanupInProgress }
        loadState = .loading
        do { try await enqueue { try $0.load() }.value } catch {
            if loadState != .locked {
                loadState = .failed
                operationState = .failed(.read)
            }
            throw error
        }
    }

    func saveObservedCopy(_ content: ClipboardCapturedContent, source: ClipboardHistorySource, changeCount: Int)
        async throws -> String?
    {
        try await enqueue { disk in
            switch content {
            case .text(let text): _ = try disk.addText(text, source: source, observedChangeCount: changeCount)
            case .image(let image):
                _ = try disk.addImage(
                    image.data, pasteboardType: image.pasteboardType, source: source, observedChangeCount: changeCount)
            case .protected, .empty, .unsupported: return nil
            }
            return disk.current?.item.id
        }.value
    }

    @discardableResult func addText(
        _ value: String, source: ClipboardHistorySource = .mac, observedChangeCount: Int? = nil
    ) async throws -> ClipboardHistoryItem? {
        try await enqueue { try $0.addText(value, source: source, observedChangeCount: observedChangeCount) }.value
    }
    @discardableResult func addImage(
        _ data: Data, pasteboardType: String,
        source: ClipboardHistorySource = .mac, observedChangeCount: Int? = nil
    ) async throws -> ClipboardHistoryItem? {
        try await enqueue {
            try $0.addImage(
                data, pasteboardType: pasteboardType, source: source, observedChangeCount: observedChangeCount)
        }.value
    }
    @discardableResult func addText(_ value: String, source: ClipboardHistorySource = .mac) throws
        -> ClipboardHistoryItem?
    {
        guard value.utf8.count <= Self.maximumTextBytes else {
            operationState = .failed(.oversizedText)
            throw ClipboardHistoryStoreError.oversizedText
        }
        _ = enqueue { try $0.addText(value, source: source) }
        return nil
    }
    @discardableResult func addImage(
        _ data: Data, pasteboardType: String,
        source: ClipboardHistorySource = .mac
    ) throws -> ClipboardHistoryItem? {
        _ = enqueue { try $0.addImage(data, pasteboardType: pasteboardType, source: source) }
        return nil
    }
    func setPinned(_ pinned: Bool, id: String) async throws {
        try await enqueue { try $0.setPinned(pinned, id: id) }.value
    }
    func setPinned(_ pinned: Bool, id: String) throws { _ = enqueue { try $0.setPinned(pinned, id: id) } }
    func updateLimit(_ value: Int) async throws {
        guard value >= 0 else { throw ClipboardHistoryStoreError.invalidLimit }
        try await enqueue { try $0.updateLimit(Self.boundedLimit(value)) }.value
    }
    func updateLimit(_ value: Int) throws {
        guard value >= 0 else { throw ClipboardHistoryStoreError.invalidLimit }
        _ = enqueue { try $0.updateLimit(Self.boundedLimit(value)) }
    }
    func observeLimitChanges(from policies: Published<ProductPolicy>.Publisher) -> AnyCancellable {
        policies.map { Self.boundedLimit($0.clipboardHistoryLimit) }
            .removeDuplicates().dropFirst().sink { [weak self] limit in
                try? self?.updateLimit(limit)
            }
    }
    func updatePayloadLimitBytes(_ value: Int64) async throws {
        guard value == Self.boundedPayloadLimit(value) else { throw ClipboardHistoryStoreError.invalidLimit }
        try await enqueue { $0.updatePayloadLimitBytes(value) }.value
    }
    func observePayloadLimitChanges(from limits: Published<Int>.Publisher) -> AnyCancellable {
        limits.removeDuplicates().dropFirst().sink { [weak self] limitMiB in
            guard let self else { return }
            _ = enqueue(reportsOperation: false) { disk in
                disk.updatePayloadLimitBytes(Self.boundedPayloadLimit(Int64(limitMiB) * Self.bytesPerMiB))
            }
        }
    }
    func delete(id: String) async throws { try await enqueue { try $0.delete(id: id) }.value }
    var canClearUnpinned: Bool {
        if case .partial = loadState { return true }
        return items.contains { !$0.isPinned }
    }
    @discardableResult func deleteAllKeepingPinned() async throws -> Int {
        automation.cancelHistorySave()
        return try await enqueue { try $0.deleteAllKeepingPinned() }.value
    }

    var itemsIncludingCurrentText: [ClipboardHistoryItem] {
        guard let item = current?.item, item.kind == .text, !items.contains(where: { $0.id == item.id }) else {
            return items
        }
        return [item] + items
    }

    func clearCurrent() { setCurrent(nil) }

    func setCurrent(_ copy: ClipboardCurrentItem?) {
        currentGeneration &+= 1
        current = copy
        _ = enqueue(reportsOperation: false) { $0.setCurrent(copy) }
    }
    func markSentToPhone(id: String) {
        let isCurrent = current?.item.id == id
        currentGeneration &+= 1
        current?.isOnPhone = isCurrent
        _ = enqueue(reportsOperation: false) { $0.markSentToPhone(id: id) }
    }
    func markTextSentToPhone(_ text: String) {
        let isCurrent = current?.item.text == text
        currentGeneration &+= 1
        current?.isOnPhone = isCurrent
        _ = enqueue(reportsOperation: false) { $0.markTextSentToPhone(text) }
    }

    func imageData(for item: ClipboardHistoryItem) throws -> Data {
        throw ClipboardHistoryStoreError.asynchronousReadRequired
    }
    func imageDataInBackground(for item: ClipboardHistoryItem) async throws -> Data {
        try Task.checkCancellation()
        guard acceptingWork else { throw ClipboardHistoryStoreError.cleanupInProgress }
        guard items.contains(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }) else {
            throw ClipboardHistoryStoreError.invalidItem
        }
        let cancellation = ClipboardHistoryReadCancellation()
        do {
            let data = try await withTaskCancellationHandler {
                try await disk.perform { disk in try disk.imageData(for: item, cancellation: cancellation) }
            } onCancel: {
                cancellation.cancel()
            }
            try Task.checkCancellation()
            guard items.contains(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }) else {
                throw ClipboardHistoryStoreError.invalidItem
            }
            imageReadFailures.removeValue(forKey: item.id)
            return data
        } catch {
            if !(error is CancellationError), !Task.isCancelled, items.contains(where: { $0.id == item.id }) {
                imageReadFailures[item.id] = Self.failure(error) == .keyUnavailable ? .keyUnavailable : .read
            }
            throw error
        }
    }
    @discardableResult func restore(
        _ item: ClipboardHistoryItem, to writer: any ClipboardHistoryWriting, fromPhone: Bool = false
    ) async -> Bool {
        guard acceptingWork,
            let stored = itemsIncludingCurrentText.first(where: {
                $0.id == item.id && $0.fingerprint == item.fingerprint
            }),
            stored.kind == .text, let text = stored.text, await writer.writeText(text)
        else { return false }
        if fromPhone, let count = writer.changeCount { automation.baseline(changeCount: count) }
        guard acceptingWork, items.contains(where: { $0.id == stored.id && $0.fingerprint == stored.fingerprint })
        else { return true }
        if stored.isSensitiveText {
            clearCurrent()
            return true
        }
        let at = now()
        currentGeneration &+= 1
        current = ClipboardCurrentItem(item: stored, source: .mac, copiedAt: at, isOnPhone: false)
        let count = writer.changeCount
        _ = enqueue(reportsOperation: false) { $0.recordRestore(stored, at: at, changeCount: count) }
        return true
    }
    func restoreInBackground(
        _ item: ClipboardHistoryItem, to writer: any ClipboardHistoryWriting, fromPhone: Bool = false
    ) async -> Bool {
        guard item.kind == .image else { return await restore(item, to: writer, fromPhone: fromPhone) }
        guard let type = item.imagePasteboardType, !Task.isCancelled,
            await writer.writeImage(pasteboardType: type, read: { try await self.imageDataInBackground(for: item) })
        else { return false }
        if fromPhone, let count = writer.changeCount { automation.baseline(changeCount: count) }
        guard acceptingWork, items.contains(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }) else {
            return true
        }
        let at = now()
        currentGeneration &+= 1
        current = ClipboardCurrentItem(item: item, source: .mac, copiedAt: at, isOnPhone: false)
        let count = writer.changeCount
        _ = enqueue(reportsOperation: false) { $0.recordRestore(item, at: at, changeCount: count) }
        return true
    }

    nonisolated static func search(
        _ items: [ClipboardHistoryItem], query: String,
        filter: ClipboardHistoryFilter = .all
    ) -> [ClipboardHistoryItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            guard filter != .pinned || item.isPinned, filter != .images || item.kind == .image else { return false }
            return query.isEmpty || (item.text ?? "").localizedStandardContains(query)
        }
    }
    func search(_ query: String, filter: ClipboardHistoryFilter = .all) -> [ClipboardHistoryItem] {
        let key = ClipboardSearchCache.Key(query: query, filter: filter)
        if let cached = searchCache.value(for: key) { return cached }
        let result = Self.search(items, query: key.query, filter: filter)
        searchCache.insert(result, for: key)
        return result
    }
    func searchInBackground(_ query: String, filter: ClipboardHistoryFilter = .all) async -> [ClipboardHistoryItem]? {
        guard !Task.isCancelled else { return nil }
        let key = ClipboardSearchCache.Key(query: query, filter: filter)
        if let cached = searchCache.value(for: key) { return cached }
        let revision = itemsRevision
        let snapshot = items
        let task = Task.detached(priority: .userInitiated) { Self.search(snapshot, query: key.query, filter: filter) }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, revision == itemsRevision, key.locale == Locale.current.identifier else { return nil }
        searchCache.insert(result, for: key)
        return result
    }
    func thumbnail(for item: ClipboardHistoryItem, pixels: Int) async -> NSImage? {
        guard acceptingWork, item.kind == .image, items.contains(where: { $0.id == item.id }) else { return nil }
        let image = await thumbnails.image(id: item.id, pixels: pixels) { [weak self] in
            guard let self else { throw ClipboardHistoryStoreError.invalidItem }
            return try await self.imageDataInBackground(for: item)
        }
        guard !Task.isCancelled, items.contains(where: { $0.id == item.id }) else { return nil }
        if image == nil, imageReadFailures[item.id] == nil { imageReadFailures[item.id] = .read }
        return image
    }

    nonisolated static func validNamespace(_ value: String) -> Bool {
        value.utf8.count == 32 && value.allSatisfy { "0123456789abcdef".contains($0) }
    }
    func quiesceForRemoval() async throws {
        acceptingWork = false
        currentGeneration &+= 1
        thumbnails.invalidateAll()
        foregroundCapture.cancel()
        await automation.quiesce()
        await tail?.value
        _ = try await disk.perform { try $0.fenceForRemoval() }
        current = nil
    }
    func removeQuiescedDerivedData() async throws -> Int {
        guard !acceptingWork, deviceNamespace != nil else { throw ClipboardHistoryStoreError.cleanupInProgress }
        let (count, snapshot) = try await disk.perform { disk in (try disk.removeAllOwned(), disk.snapshot()) }
        publish(snapshot, currentGeneration: currentGeneration)
        return count
    }
}

private final class ClipboardHistoryReadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.withLock { cancelled = true } }
    func check() throws { if lock.withLock({ cancelled }) { throw CancellationError() } }
}

private final class ClipboardHistoryDisk: @unchecked Sendable {
    func snapshot() -> ClipboardHistorySnapshot {
        ClipboardHistorySnapshot(
            items: items, current: current, retentionLimit: retentionLimit, payloadLimitBytes: payloadLimitBytes,
            loadState: loadState)
    }
    private(set) var items: [ClipboardHistoryItem] = []
    private(set) var retentionLimit: Int
    private(set) var payloadLimitBytes: Int64
    private(set) var current: ClipboardCurrentItem?
    private var deletingIDs: Set<String> = []
    private(set) var loadState: ClipboardHistoryLoadState = .loading
    private let queue = DispatchQueue(label: "local.androidrelay.clipboard.history", qos: .utility)

    func perform<T: Sendable>(_ action: @escaping @Sendable (ClipboardHistoryDisk) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action(self)) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private struct Metadata: Codable {
        var schemaVersion: Int?
        var id: String
        var kind: ClipboardHistoryKind
        var createdAt: Date
        var isPinned: Bool?
        var text: String?
        var imagePasteboardType: String?
        var byteCount: Int?
        var fingerprint: String?
        var source: ClipboardHistorySource?
        var lastOrderedAt: Date?
    }

    private static let currentSchema = 3
    private static let bundleExtension = "relayclip"
    private static let metadataName = "metadata.json"
    private static let imageName = "image.data"
    private static let maximumImageBytes = ClipboardTuning.maximumImageBytes
    private static let encryptionOverheadAllowance = 128

    private static let encryptedHeader = Data("ARCLIP3\n".utf8)
    private let keyProvider: () throws -> SymmetricKey
    private var cachedKey: SymmetricKey?
    private func key() throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        do {
            let value = try keyProvider()
            cachedKey = value
            return value
        } catch { throw ClipboardHistoryStoreError.keyUnavailable }
    }
    private func seal(_ data: Data) throws -> Data {
        Self.encryptedHeader + (try AES.GCM.seal(data, using: key(), authenticating: Self.encryptedHeader).combined!)
    }
    private func open(_ data: Data) throws -> Data {
        guard data.starts(with: Self.encryptedHeader) else { throw ClipboardHistoryStoreError.invalidItem }
        return try AES.GCM.open(
            AES.GCM.SealedBox(combined: data.dropFirst(Self.encryptedHeader.count)),
            using: key(), authenticating: Self.encryptedHeader)
    }
    private let directory: URL
    private let namespaceBase: URL?
    private let fileManager: FileManager
    private let imageTypeValidator: @Sendable (String) -> Bool
    private let now: () -> Date
    private var pendingRestoredFingerprint: (fingerprint: String, changeCount: Int?)?

    init(
        directory: URL? = nil,
        deviceNamespace: String? = nil,
        encryptionKey: @escaping () throws -> SymmetricKey = {
            try RelayConfigurationKeychain().historyEncryptionKey()
        },
        limit: Int = ClipboardTuning.defaultRetention,
        payloadLimitBytes: Int64,
        fileManager: FileManager = .default,
        imageTypeValidator: @escaping @Sendable (String) -> Bool = { UTType($0)?.conforms(to: .image) == true },
        now: @escaping () -> Date = Date.init
    ) {
        self.keyProvider = encryptionKey
        let base = directory ?? Self.defaultDirectory(fileManager: fileManager)
        self.namespaceBase = deviceNamespace == nil ? nil : base
        self.directory =
            deviceNamespace.map {
                base.appendingPathComponent("devices", isDirectory: true)
                    .appendingPathComponent($0, isDirectory: true)
            } ?? base
        retentionLimit = ClipboardHistoryStore.boundedLimit(limit)
        self.payloadLimitBytes = payloadLimitBytes
        self.fileManager = fileManager
        self.imageTypeValidator = imageTypeValidator
        self.now = now

    }

    @discardableResult
    func addText(_ value: String, source: ClipboardHistorySource = .mac, observedChangeCount: Int? = nil) throws
        -> ClipboardHistoryItem?
    {
        guard !value.isEmpty else { return nil }
        guard value.utf8.count <= ClipboardHistoryStore.maximumTextBytes else {
            throw ClipboardHistoryStoreError.oversizedText
        }
        guard !ClipboardTextPrivacy.requiresOneTime(value) else {
            current = nil
            pendingRestoredFingerprint = nil
            return nil
        }
        let payload = Data(value.utf8)
        return try add(
            kind: .text,
            text: value,
            imageData: nil,
            imagePasteboardType: nil,
            fingerprint: Self.fingerprint(kind: .text, data: payload),
            byteCount: payload.count, observedChangeCount: observedChangeCount,
            source: source
        )
    }

    @discardableResult
    func addImage(
        _ data: Data, pasteboardType: String, source: ClipboardHistorySource = .mac, observedChangeCount: Int? = nil
    ) throws -> ClipboardHistoryItem? {
        guard !data.isEmpty else { return nil }
        guard data.count <= Self.maximumImageBytes else {
            throw ClipboardHistoryStoreError.oversizedImage
        }
        guard imageTypeValidator(pasteboardType) else {
            throw ClipboardHistoryStoreError.invalidImage
        }
        return try add(
            kind: .image,
            text: nil,
            imageData: data,
            imagePasteboardType: pasteboardType,
            fingerprint: Self.fingerprint(kind: .image, data: data),
            byteCount: data.count, observedChangeCount: observedChangeCount,
            source: source
        )
    }

    func setPinned(_ pinned: Bool, id: String) throws {
        guard !deletingIDs.contains(id), let index = items.firstIndex(where: { $0.id == id }),
            let bundle = ownedBundleURL(id: id), try isRegularOwnedDirectory(bundle)
        else { throw ClipboardHistoryStoreError.invalidItem }
        var next = items[index]
        guard next.isPinned != pinned else { return }
        next.isPinned = pinned
        try writeMetadata(for: next, in: bundle)
        items[index] = next
        if let previous = current, previous.item.id == id {
            current = ClipboardCurrentItem(
                item: next, source: previous.source, copiedAt: previous.copiedAt, isOnPhone: previous.isOnPhone)
        }
        if !pinned { try trimIfNeeded() }
    }

    func updateLimit(_ value: Int) throws {
        guard value >= 0 else { throw ClipboardHistoryStoreError.invalidLimit }
        retentionLimit = value
        try trimIfNeeded()
    }

    func updatePayloadLimitBytes(_ value: Int64) {
        payloadLimitBytes = value
    }

    func delete(id: String) throws {
        guard let item = items.first(where: { $0.id == id }), let bundle = ownedBundleURL(id: id),
            try isRegularOwnedDirectory(bundle)
        else { throw ClipboardHistoryStoreError.invalidItem }
        try fileManager.removeItem(at: bundle)
        items.removeAll { $0.id == id }
        if current?.item.id == id { current = nil }
        if pendingRestoredFingerprint?.fingerprint == item.fingerprint { pendingRestoredFingerprint = nil }
    }

    @discardableResult
    func deleteAllKeepingPinned() throws -> Int {
        try load()
        if case .partial = loadState {
            let loaded = Set(items.map(\.id))
            let quarantine = directory.appendingPathComponent(".quarantine", isDirectory: true)
            let candidates = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for bundle in candidates
            where ownedBundleURL(forCandidate: bundle) != nil
                && !loaded.contains(bundle.deletingPathExtension().lastPathComponent)
            {
                guard try isRegularOwnedDirectory(bundle) else { throw ClipboardHistoryStoreError.invalidItem }
                if fileManager.fileExists(atPath: quarantine.path) {
                    let values = try quarantine.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard values.isDirectory == true, values.isSymbolicLink != true else {
                        throw ClipboardHistoryStoreError.invalidItem
                    }
                } else {
                    try fileManager.createDirectory(
                        at: quarantine, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                }
                try fileManager.moveItem(
                    at: bundle, to: quarantine.appendingPathComponent(UUID().uuidString + ".relayclip"))
            }
            try load()
        }
        let ids = items.filter { !$0.isPinned }.map(\.id)
        var deleted = 0
        for id in ids {
            guard items.contains(where: { $0.id == id && !$0.isPinned }), !deletingIDs.contains(id) else { continue }
            try delete(id: id)
            deleted += 1
        }
        return deleted
    }

    func setCurrent(_ copy: ClipboardCurrentItem?) { current = copy }

    func removeAllOwned() throws -> Int {
        guard fileManager.fileExists(atPath: directory.path) else {
            items = []
            current = nil
            return 0
        }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ClipboardHistoryStoreError.invalidItem
        }
        let candidates = try fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        var count = 0
        for url in candidates {
            if ownedBundleURL(forCandidate: url) != nil {
                guard try isRegularOwnedDirectory(url) else { throw ClipboardHistoryStoreError.invalidItem }
                try fileManager.removeItem(at: url)
                count += 1
            } else if url.lastPathComponent.hasPrefix(".staging-") {
                try removeOwnedStagingDirectory(url)
                count += 1
            } else if url.lastPathComponent == ".quarantine" {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    throw ClipboardHistoryStoreError.invalidItem
                }
                try fileManager.removeItem(at: url)
                count += 1
            }
        }
        items = []
        current = nil
        pendingRestoredFingerprint = nil
        return count
    }

    func markSentToPhone(id: String) {
        let isCurrent = current?.item.id == id
        current?.isOnPhone = isCurrent
    }

    func markTextSentToPhone(_ text: String) {
        let isCurrent = current?.item.text == text
        current?.isOnPhone = isCurrent
    }

    func imageData(for item: ClipboardHistoryItem, cancellation: ClipboardHistoryReadCancellation? = nil) throws -> Data
    {
        try cancellation?.check()
        guard item.kind == .image,
            items.contains(where: {
                $0.id == item.id && $0.fingerprint == item.fingerprint
            }), let bundle = ownedBundleURL(id: item.id), try isRegularOwnedDirectory(bundle)
        else { throw ClipboardHistoryStoreError.invalidItem }
        let image = bundle.appendingPathComponent(Self.imageName, isDirectory: false)
        let values = try image.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        ])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
            (values.fileSize ?? Int.max) <= Self.maximumImageBytes + Self.encryptionOverheadAllowance,
            item.byteCount <= Self.maximumImageBytes
        else { throw ClipboardHistoryStoreError.invalidImage }
        try cancellation?.check()
        let encoded = try Data(contentsOf: image, options: .mappedIfSafe)
        try cancellation?.check()
        let data = try open(encoded)
        try cancellation?.check()
        guard data.count == item.byteCount, Self.fingerprint(kind: .image, data: data) == item.fingerprint else {
            throw ClipboardHistoryStoreError.invalidImage
        }
        return data
    }

    func recordRestore(_ item: ClipboardHistoryItem, at: Date, changeCount: Int? = nil) {
        pendingRestoredFingerprint = (item.fingerprint, changeCount)
        current = ClipboardCurrentItem(item: item, source: .mac, copiedAt: at, isOnPhone: false)
    }

    private func add(
        kind: ClipboardHistoryKind,
        text: String?,
        imageData: Data?,
        imagePasteboardType: String?,
        fingerprint: String,
        byteCount: Int,
        observedChangeCount: Int?,
        source: ClipboardHistorySource
    ) throws -> ClipboardHistoryItem? {
        switch loadState {
        case .ready: break
        default: throw ClipboardHistoryStoreError.loadIncomplete
        }
        if let restored = pendingRestoredFingerprint, restored.fingerprint == fingerprint,
            restored.changeCount == observedChangeCount
        {
            pendingRestoredFingerprint = nil
            return nil
        }
        pendingRestoredFingerprint = nil
        if let index = items.firstIndex(where: {
            $0.fingerprint == fingerprint && !deletingIDs.contains($0.id)
        }) {
            var existing = items[index]
            try ensureDirectory()
            guard let bundle = ownedBundleURL(id: existing.id), try isRegularOwnedDirectory(bundle) else {
                throw ClipboardHistoryStoreError.invalidItem
            }
            let copiedAt = now()
            if index != 0 {
                existing.lastOrderedAt = nextOrderingDate(at: copiedAt)
                try writeMetadata(for: existing, in: bundle)
                items.remove(at: index)
                items.insert(existing, at: 0)
            }
            current = ClipboardCurrentItem(
                item: existing, source: source, copiedAt: copiedAt, isOnPhone: source == .phone)
            return nil
        }

        guard items.filter(\.isPinned).count < ClipboardHistoryStore.maximumItems else {
            throw ClipboardHistoryStoreError.historyFull
        }
        let evicted = trimCandidates(adding: 1).reduce(Int64(0)) { $0 + Int64($1.byteCount) }
        let retainedBytes = items.reduce(Int64(0)) { $0 + Int64($1.byteCount) } - evicted
        guard retainedBytes <= payloadLimitBytes, Int64(byteCount) <= payloadLimitBytes - retainedBytes else {
            throw ClipboardHistoryStoreError.historyFull
        }
        try ensureDirectory()
        let id = UUID().uuidString.lowercased()
        guard let destination = ownedBundleURL(id: id) else {
            throw ClipboardHistoryStoreError.invalidItem
        }
        let staging = directory.appendingPathComponent(".staging-\(id)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        var committed = false
        defer {
            if !committed { try? removeOwnedStagingDirectory(staging) }
        }

        let copiedAt = now()
        let item = ClipboardHistoryItem(
            id: id,
            kind: kind,
            createdAt: copiedAt,
            isPinned: false,
            text: text,
            imagePasteboardType: imagePasteboardType,
            byteCount: byteCount,
            source: source,
            fingerprint: fingerprint,
            lastOrderedAt: nextOrderingDate(at: copiedAt)
        )
        if let imageData {
            let imageURL = staging.appendingPathComponent(Self.imageName, isDirectory: false)
            try seal(imageData).write(to: imageURL, options: [.atomic])
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: imageURL.path)
        }
        try writeMetadata(for: item, in: staging)
        try fileManager.moveItem(at: staging, to: destination)
        committed = true
        items.insert(item, at: 0)
        current = ClipboardCurrentItem(
            item: item, source: source, copiedAt: item.createdAt, isOnPhone: source == .phone)
        do { try trimIfNeeded() } catch {
            loadState = .failed
            if items.count > ClipboardHistoryStore.maximumItems, let excess = items.lastIndex(where: { !$0.isPinned }) {
                items.remove(at: excess)
            }
            current = nil
            throw error
        }
        return item
    }

    private func nextOrderingDate(at copiedAt: Date) -> Date {
        guard let latest = items.first?.orderingDate else { return copiedAt }
        return max(copiedAt, latest.addingTimeInterval(0.000_001))
    }

    func load() throws {
        loadState = .loading
        defer { if loadState == .loading { loadState = .failed } }
        cachedKey = nil
        try ensureDirectory()
        try cleanOwnedStagingDirectories()
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        var loaded: [ClipboardHistoryItem] = []
        var unreadable = 0
        var excessUnpinned: [String] = []
        for bundle in urls {
            guard ownedBundleURL(forCandidate: bundle) != nil else { continue }
            let metadata: Metadata
            let item: ClipboardHistoryItem
            do {
                guard try isRegularOwnedDirectory(bundle) else { throw ClipboardHistoryStoreError.invalidItem }
                let url = bundle.appendingPathComponent(Self.metadataName)
                let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard properties.isRegularFile == true, properties.isSymbolicLink != true,
                    (properties.fileSize ?? Int.max) <= ClipboardHistoryStore.maximumTextBytes * 8 + 4_096
                else {
                    throw ClipboardHistoryStoreError.invalidItem
                }
                let encoded = try Data(contentsOf: url)
                let encrypted = encoded.starts(with: Self.encryptedHeader)
                metadata = try JSONDecoder().decode(Metadata.self, from: encrypted ? open(encoded) : encoded)
                guard encrypted || (metadata.schemaVersion ?? 0) < Self.currentSchema else {
                    throw ClipboardHistoryStoreError.invalidItem
                }
                guard metadata.id == bundle.deletingPathExtension().lastPathComponent else {
                    throw ClipboardHistoryStoreError.invalidItem
                }
                item = try self.item(from: metadata, bundle: bundle)
            } catch ClipboardHistoryStoreError.keyUnavailable {
                loadState = .locked
                throw ClipboardHistoryStoreError.keyUnavailable
            } catch {
                unreadable += 1
                continue
            }
            loaded.append(item)
            if loaded.count > ClipboardHistoryStore.maximumItems {
                loaded.sort {
                    if $0.isPinned != $1.isPinned { return $0.isPinned }
                    if $0.orderingDate != $1.orderingDate { return $0.orderingDate > $1.orderingDate }
                    return $0.id > $1.id
                }
                let excess = loaded.removeLast()
                if excess.isPinned { unreadable += 1 } else { excessUnpinned.append(excess.id) }
            }
            if metadata.schemaVersion != Self.currentSchema || metadata.fingerprint == nil
                || metadata.isPinned == nil || metadata.byteCount != item.byteCount
            {
                if item.kind == .image {
                    let url = bundle.appendingPathComponent(Self.imageName)
                    if let legacy = try? Data(contentsOf: url), !legacy.starts(with: Self.encryptedHeader) {
                        try seal(legacy).write(to: url, options: [.atomic])
                    }
                }
                try writeMetadata(for: item, in: bundle)
            }
        }
        items = loaded.sorted {
            if $0.orderingDate != $1.orderingDate { return $0.orderingDate > $1.orderingDate }
            return $0.id > $1.id
        }
        if let previous = current,
            !items.contains(where: { $0.id == previous.item.id && $0.fingerprint == previous.item.fingerprint })
        {
            current = nil
        }
        for id in excessUnpinned {
            guard let bundle = ownedBundleURL(id: id), try isRegularOwnedDirectory(bundle) else {
                throw ClipboardHistoryStoreError.invalidItem
            }
            try fileManager.removeItem(at: bundle)
        }
        loadState = unreadable == 0 ? .ready : .partial(unreadable: unreadable)
        try trimIfNeeded()
    }

    private func item(from metadata: Metadata, bundle: URL) throws -> ClipboardHistoryItem {
        guard UUID(uuidString: metadata.id) != nil else {
            throw ClipboardHistoryStoreError.invalidItem
        }
        switch metadata.kind {
        case .text:
            guard let text = metadata.text, !text.isEmpty, text.utf8.count <= ClipboardHistoryStore.maximumTextBytes
            else {
                throw ClipboardHistoryStoreError.invalidItem
            }
            let data = Data(text.utf8)
            let fingerprint = Self.fingerprint(kind: .text, data: data)
            guard metadata.fingerprint == nil || metadata.fingerprint == fingerprint else {
                throw ClipboardHistoryStoreError.invalidItem
            }
            return ClipboardHistoryItem(
                id: metadata.id,
                kind: .text,
                createdAt: metadata.createdAt,
                isPinned: metadata.isPinned ?? false,
                text: text,
                imagePasteboardType: nil,
                byteCount: data.count,
                source: metadata.source ?? .unknown,
                fingerprint: fingerprint,
                lastOrderedAt: metadata.lastOrderedAt
            )
        case .image:
            guard let pasteboardType = metadata.imagePasteboardType,
                imageTypeValidator(pasteboardType)
            else { throw ClipboardHistoryStoreError.invalidImage }
            let image = bundle.appendingPathComponent(Self.imageName, isDirectory: false)
            let values = try image.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let size = values.fileSize, size > 0, size <= Self.maximumImageBytes + Self.encryptionOverheadAllowance
            else { throw ClipboardHistoryStoreError.invalidImage }
            if metadata.schemaVersion == Self.currentSchema, let count = metadata.byteCount,
                let fingerprint = metadata.fingerprint, fingerprint.count == 64,
                count > 0, count <= Self.maximumImageBytes
            {
                return ClipboardHistoryItem(
                    id: metadata.id, kind: .image, createdAt: metadata.createdAt,
                    isPinned: metadata.isPinned ?? false, text: nil, imagePasteboardType: pasteboardType,
                    byteCount: count, source: metadata.source ?? .unknown, fingerprint: fingerprint,
                    lastOrderedAt: metadata.lastOrderedAt)
            }
            let encoded = try Data(contentsOf: image, options: .mappedIfSafe)
            let legacy =
                (metadata.schemaVersion ?? 0) < Self.currentSchema && !encoded.starts(with: Self.encryptedHeader)
            let data = try legacy ? encoded : open(encoded)
            guard data.count <= Self.maximumImageBytes else { throw ClipboardHistoryStoreError.invalidImage }
            let fingerprint = Self.fingerprint(kind: .image, data: data)
            guard metadata.fingerprint == nil || metadata.fingerprint == fingerprint else {
                throw ClipboardHistoryStoreError.invalidImage
            }
            return ClipboardHistoryItem(
                id: metadata.id,
                kind: .image,
                createdAt: metadata.createdAt,
                isPinned: metadata.isPinned ?? false,
                text: nil,
                imagePasteboardType: pasteboardType,
                byteCount: data.count,
                source: metadata.source ?? .unknown,
                fingerprint: fingerprint,
                lastOrderedAt: metadata.lastOrderedAt
            )
        }
    }

    private func trimCandidates(adding count: Int) -> ArraySlice<ClipboardHistoryItem> {
        let unpinned = items.filter { !$0.isPinned && !deletingIDs.contains($0.id) }
        let excess = max(unpinned.count - retentionLimit, items.count - ClipboardHistoryStore.maximumItems) + count
        return unpinned.suffix(max(0, excess))
    }

    private func trimIfNeeded() throws {
        for item in trimCandidates(adding: 0) {
            guard let bundle = ownedBundleURL(id: item.id), try isRegularOwnedDirectory(bundle) else {
                throw ClipboardHistoryStoreError.invalidItem
            }
            try fileManager.removeItem(at: bundle)
            items.removeAll { $0.id == item.id }
            if current?.item.id == item.id { current = nil }
        }
    }

    private func writeMetadata(for item: ClipboardHistoryItem, in bundle: URL) throws {
        let metadata = Metadata(
            schemaVersion: Self.currentSchema,
            id: item.id,
            kind: item.kind,
            createdAt: item.createdAt,
            isPinned: item.isPinned,
            text: item.text,
            imagePasteboardType: item.imagePasteboardType,
            byteCount: item.byteCount,
            fingerprint: item.fingerprint,
            source: item.source,
            lastOrderedAt: item.lastOrderedAt
        )
        let data = try JSONEncoder().encode(metadata)
        let url = bundle.appendingPathComponent(Self.metadataName, isDirectory: false)
        if fileManager.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw ClipboardHistoryStoreError.invalidItem
            }
        }
        try seal(data).write(to: url, options: [.atomic])
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func fenceForRemoval() throws {
        guard namespaceBase != nil else { throw ClipboardHistoryStoreError.cleanupInProgress }
        let marker = directory.appendingPathComponent(".removed")
        if fileManager.fileExists(atPath: marker.path) { return }
        try ensureDirectory()
        try FileTransferJournal.atomic(Data(), to: marker)
    }
    private func ensureDirectory() throws {
        if namespaceBase != nil, fileManager.fileExists(atPath: directory.appendingPathComponent(".removed").path) {
            throw ClipboardHistoryStoreError.cleanupInProgress
        }
        if let base = namespaceBase {
            try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
            let baseValues = try base.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard baseValues.isDirectory == true, baseValues.isSymbolicLink != true else {
                throw ClipboardHistoryStoreError.invalidItem
            }
            let devices = base.appendingPathComponent("devices", isDirectory: true)
            try fileManager.createDirectory(at: devices, withIntermediateDirectories: true)
            let values = try devices.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw ClipboardHistoryStoreError.invalidItem
            }
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ClipboardHistoryStoreError.invalidItem
        }
        var info = stat()
        if lstat(directory.path, &info) == 0, info.st_mode & 0o777 != 0o700 {
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
    }

    private func ownedBundleURL(id: String) -> URL? {
        guard UUID(uuidString: id) != nil,
            !id.contains("/"), !id.contains(":"), !id.hasPrefix(".")
        else { return nil }
        return directory.appendingPathComponent(id, isDirectory: true)
            .appendingPathExtension(Self.bundleExtension)
    }

    private func ownedBundleURL(forCandidate candidate: URL) -> URL? {
        guard candidate.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
            candidate.pathExtension == Self.bundleExtension
        else { return nil }
        let id = candidate.deletingPathExtension().lastPathComponent
        guard ownedBundleURL(id: id)?.standardizedFileURL == candidate.standardizedFileURL else {
            return nil
        }
        return candidate
    }

    private func isRegularOwnedDirectory(_ url: URL) throws -> Bool {
        guard ownedBundleURL(forCandidate: url) != nil else { return false }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private func cleanOwnedStagingDirectories() throws {
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )
        for url in urls where url.lastPathComponent.hasPrefix(".staging-") {
            try? removeOwnedStagingDirectory(url)
        }
    }

    private func removeOwnedStagingDirectory(_ url: URL) throws {
        let name = url.lastPathComponent
        guard url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
            name.hasPrefix(".staging-"), UUID(uuidString: String(name.dropFirst(9))) != nil
        else { throw ClipboardHistoryStoreError.invalidItem }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ClipboardHistoryStoreError.invalidItem
        }
        try fileManager.removeItem(at: url)
    }

    private static func fingerprint(
        kind: ClipboardHistoryKind,
        data: Data
    ) -> String {
        var hash = SHA256()
        hash.update(data: Data(kind.rawValue.utf8))
        hash.update(data: Data([0]))
        hash.update(data: data)
        return V2Bytes.hex(Data(hash.finalize()))
    }

    private static func defaultDirectory(fileManager: FileManager) -> URL {
        let base =
            fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base.appendingPathComponent(RelayIdentity.current.storageName, isDirectory: true)
            .appendingPathComponent("Clipboard History", isDirectory: true)
    }
}
