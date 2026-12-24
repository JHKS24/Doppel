import AppKit
import ImageIO

@MainActor final class ClipboardHistoryThumbnailCache {
    struct Key: Hashable, Sendable {
        let id: String
        let pixels: Int
    }
    private struct Entry {
        let image: NSImage
        let cost: Int
    }
    private struct Flight {
        let token: UUID
        let task: Task<Void, Never>
        var consumers: [UUID: CheckedContinuation<NSImage?, Never>]
    }
    static let defaultCountLimit = 48
    static let defaultByteLimit = 16 * 1_024 * 1_024
    nonisolated static let maximumPixelSize = 2_048
    private let countLimit: Int
    private let byteLimit: Int
    private var entries: [Key: Entry] = [:]
    private var recency: [Key] = []
    private var flights: [Key: Flight] = [:]
    private var activeLoads = 0
    private var waitingOrder: ArraySlice<UUID> = []
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private(set) var retainedBytes = 0
    var count: Int { entries.count }
    var inFlightCount: Int { flights.count }
    var consumerCount: Int { flights.values.reduce(0) { $0 + $1.consumers.count } }

    init(countLimit: Int = defaultCountLimit, byteLimit: Int = defaultByteLimit) {
        self.countLimit = max(1, countLimit)
        self.byteLimit = max(1, byteLimit)
    }

    func image(id: String, pixels: Int, read: @escaping @MainActor () async throws -> Data) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let key = Key(id: id, pixels: min(Self.maximumPixelSize, max(1, pixels)))
        if let entry = entries[key] {
            touch(key)
            return entry.image
        }
        let consumer = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if flights[key] != nil {
                    flights[key]?.consumers[consumer] = continuation
                    return
                }
                let token = UUID()
                let task = Task { [weak self] in
                    guard let self, await acquireLoad(token) else { return }
                    defer { releaseLoad() }
                    guard !Task.isCancelled else { return }
                    let data = try? await read()
                    guard !Task.isCancelled else { return }
                    let decoded: CGImage?
                    if let data {
                        let decode = Task.detached(priority: .utility) { Self.decode(data, pixels: key.pixels) }
                        decoded = await withTaskCancellationHandler {
                            await decode.value
                        } onCancel: {
                            decode.cancel()
                        }
                    } else {
                        decoded = nil
                    }
                    finish(key, token: token, decoded: Task.isCancelled ? nil : decoded)
                }
                flights[key] = Flight(token: token, task: task, consumers: [consumer: continuation])
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(key, consumer: consumer) }
        }
    }

    private func cancel(_ key: Key, consumer: UUID) {
        guard let continuation = flights[key]?.consumers.removeValue(forKey: consumer) else { return }
        continuation.resume(returning: nil)
        if flights[key]?.consumers.isEmpty == true { flights.removeValue(forKey: key)?.task.cancel() }
    }
    private func finish(_ key: Key, token: UUID, decoded: CGImage?) {
        guard let flight = flights[key], flight.token == token else { return }
        flights.removeValue(forKey: key)
        let image = decoded.map { NSImage(cgImage: $0, size: .zero) }
        if let decoded, let image {
            let cost = decoded.bytesPerRow * decoded.height
            if cost <= byteLimit {
                entries[key] = Entry(image: image, cost: cost)
                retainedBytes += cost
                touch(key)
                while entries.count > countLimit || retainedBytes > byteLimit {
                    let oldest = recency.removeFirst()
                    retainedBytes -= entries.removeValue(forKey: oldest)?.cost ?? 0
                }
            }
        }
        for continuation in flight.consumers.values { continuation.resume(returning: image) }
    }
    func invalidate(id: String) {
        for key in Array(entries.keys) where key.id == id {
            retainedBytes -= entries.removeValue(forKey: key)?.cost ?? 0
        }
        recency.removeAll { $0.id == id }
        for key in Array(flights.keys) where key.id == id {
            guard let flight = flights.removeValue(forKey: key) else { continue }
            flight.task.cancel()
            for continuation in flight.consumers.values { continuation.resume(returning: nil) }
        }
    }
    func invalidateAll() {
        entries.removeAll()
        recency.removeAll()
        retainedBytes = 0
        waitingOrder = []
        for waiter in waiters.values { waiter.resume(returning: false) }
        waiters.removeAll()
        for flight in flights.values {
            flight.task.cancel()
            for consumer in flight.consumers.values { consumer.resume(returning: nil) }
        }
        flights.removeAll()
    }
    private func touch(_ key: Key) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }
    private func acquireLoad(_ token: UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        if activeLoads < 2 {
            activeLoads += 1
            return true
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                waiters[token] = continuation
                waitingOrder.append(token)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiters.removeValue(forKey: token)?.resume(returning: false)
                if self?.waiters.isEmpty == true { self?.waitingOrder = [] }
            }
        }
    }
    private func releaseLoad() {
        while let token = waitingOrder.popFirst() {
            guard let waiter = waiters.removeValue(forKey: token) else { continue }
            waiter.resume(returning: true)
            return
        }
        activeLoads -= 1
    }
    nonisolated static func decode(_ data: Data, pixels: Int) -> CGImage? {
        guard !Task.isCancelled, data.count <= ClipboardTuning.maximumImageBytes,
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= ClipboardTuning.maximumImagePixels / height
        else { return nil }
        let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maximumPixelSize, max(1, pixels)),
            ] as CFDictionary)
        return Task.isCancelled ? nil : image
    }
}
