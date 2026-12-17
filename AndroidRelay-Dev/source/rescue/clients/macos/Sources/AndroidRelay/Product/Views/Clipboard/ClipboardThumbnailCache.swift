import AppKit
import ImageIO

@MainActor
final class ClipboardThumbnailCache {
    struct Key: Hashable, Sendable {
        let id: String
        let pixels: Int
    }
    private struct Entry {
        let image: NSImage
        let cost: Int
    }
    private struct Request {
        let token: UUID
        let task: Task<CGImage?, Never>
    }
    static let defaultCountLimit = 48
    static let defaultByteLimit = 16 * 1_024 * 1_024
    nonisolated static let maximumPixelSize = 2_048
    private static let concurrentLoads = 2
    private let countLimit: Int
    private let byteLimit: Int
    private var entries: [Key: Entry] = [:]
    private var recency: [Key] = []
    private var requests: [Key: Request] = [:]
    private var requestOrder: [Key] = []
    private var activeLoads = 0
    private var waitingOrder: [UUID] = []
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private(set) var retainedBytes = 0
    var count: Int { entries.count }
    var inFlightCount: Int { requests.count }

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
        let request: Request
        if let existing = requests[key] {
            request = existing
        } else {
            while requests.count >= countLimit, let oldest = requestOrder.first {
                requests.removeValue(forKey: oldest)?.task.cancel()
                requestOrder.removeFirst()
            }
            let token = UUID()
            let task = Task<CGImage?, Never> { [weak self] in
                guard let self, await acquireLoad(token) else { return nil }
                defer { releaseLoad() }
                guard !Task.isCancelled else { return nil }
                guard let data = try? await read(), !Task.isCancelled else { return nil }
                let decode = Task.detached(priority: .utility) { Self.decode(data, pixels: key.pixels) }
                return await withTaskCancellationHandler {
                    await decode.value
                } onCancel: {
                    decode.cancel()
                }
            }
            request = Request(token: token, task: task)
            requests[key] = request
            requestOrder.append(key)
        }
        let decoded = await request.task.value
        guard requests[key]?.token == request.token else {
            return Task.isCancelled ? nil : entries[key]?.image
        }
        requests.removeValue(forKey: key)
        requestOrder.removeAll { $0 == key }
        guard let decoded, !request.task.isCancelled else { return nil }
        let image = NSImage(cgImage: decoded, size: .zero)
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
        return Task.isCancelled ? nil : image
    }

    func invalidate(id: String) {
        for key in Array(entries.keys) where key.id == id {
            retainedBytes -= entries.removeValue(forKey: key)?.cost ?? 0
            recency.removeAll { $0 == key }
        }
        for key in Array(requests.keys) where key.id == id {
            requests.removeValue(forKey: key)?.task.cancel()
            requestOrder.removeAll { $0 == key }
        }
    }

    private func touch(_ key: Key) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private func acquireLoad(_ token: UUID) async -> Bool {
        guard !Task.isCancelled else { return false }
        if activeLoads < Self.concurrentLoads {
            activeLoads += 1
            return true
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters[token] = continuation
                waitingOrder.append(token)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiters.removeValue(forKey: token)?.resume(returning: false)
                self?.waitingOrder.removeAll { $0 == token }
            }
        }
    }

    private func releaseLoad() {
        if !waitingOrder.isEmpty {
            let token = waitingOrder.removeFirst()
            waiters.removeValue(forKey: token)?.resume(returning: true)
        } else {
            activeLoads -= 1
        }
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
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maximumPixelSize, max(1, pixels)),
            ] as CFDictionary)
    }
}
