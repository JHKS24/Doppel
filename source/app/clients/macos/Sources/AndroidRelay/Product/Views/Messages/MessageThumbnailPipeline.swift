import CoreGraphics
import Foundation
import ImageIO

struct MessageDecodedImage: @unchecked Sendable {
    let image: CGImage
    var cost: Int { image.bytesPerRow * image.height }
}

enum MessageImageDecoder {
    static func decode(_ data: Data, maximumPixels: Int) throws -> MessageDecodedImage {
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
                ] as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }
        return MessageDecodedImage(image: image)
    }
}

private actor MessageImageLoadGate {
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if active < MessagePolicy.thumbnailConcurrentLoads {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if waiters.isEmpty { active -= 1 } else { waiters.removeFirst().resume() }
    }
}

@MainActor final class MessageThumbnailPipeline {
    struct Key: Hashable {
        let device: String
        let attachment: String
        let name: String
        let mime: String
    }
    private struct Entry {
        let value: MessageDecodedImage
        var access: UInt64
    }
    private struct Flight {
        let id: UUID
        let task: Task<MessageDecodedImage, Error>
        var waiters: Set<UUID>
    }
    private var cache: [Key: Entry] = [:]
    private var flights: [Key: Flight] = [:]
    private let gate = MessageImageLoadGate()
    private var revision: UInt64 = 0
    private var generation = UUID()
    private let byteLimit: Int
    private let countLimit: Int
    private(set) var cachedBytes = 0
    var cachedCount: Int { cache.count }
    var inFlightCount: Int { flights.count }

    init(byteLimit: Int = MessagePolicy.thumbnailCacheBytes, countLimit: Int = MessagePolicy.thumbnailCacheCount) {
        self.byteLimit = max(0, byteLimit)
        self.countLimit = max(0, countLimit)
    }
    func reset() {
        generation = UUID()
        for flight in flights.values { flight.task.cancel() }
        flights.removeAll()
        cache.removeAll()
        cachedBytes = 0
    }
    func thumbnail(for key: Key, load: @escaping @MainActor () async throws -> Data) async throws -> MessageDecodedImage
    {
        try Task.checkCancellation()
        revision &+= 1
        if var entry = cache[key] {
            entry.access = revision
            cache[key] = entry
            return entry.value
        }
        let context = generation
        let waiter = UUID()
        let flight: Flight
        if var current = flights[key] {
            current.waiters.insert(waiter)
            flights[key] = current
            flight = current
        } else {
            let task = Task { [gate] in
                await gate.acquire()
                do {
                    try Task.checkCancellation()
                    let data = try await load()
                    try Task.checkCancellation()
                    let decoded = try await Task.detached(priority: .utility) {
                        try MessageImageDecoder.decode(data, maximumPixels: MessagePolicy.thumbnailPixels)
                    }.value
                    try Task.checkCancellation()
                    await gate.release()
                    return decoded
                } catch {
                    await gate.release()
                    throw error
                }
            }
            flight = Flight(id: UUID(), task: task, waiters: [waiter])
            flights[key] = flight
        }
        return try await withTaskCancellationHandler {
            defer { release(key, flight: flight.id, waiter: waiter) }
            let image = try await flight.task.value
            try Task.checkCancellation()
            guard context == generation else { throw CancellationError() }
            if cache[key] == nil { insert(image, for: key) }
            return image
        } onCancel: {
            Task { @MainActor [weak self] in self?.release(key, flight: flight.id, waiter: waiter) }
        }
    }
    private func release(_ key: Key, flight id: UUID, waiter: UUID) {
        guard var flight = flights[key], flight.id == id else { return }
        flight.waiters.remove(waiter)
        if flight.waiters.isEmpty {
            flight.task.cancel()
            flights.removeValue(forKey: key)
        } else {
            flights[key] = flight
        }
    }
    private func insert(_ value: MessageDecodedImage, for key: Key) {
        guard value.cost <= byteLimit, countLimit > 0 else { return }
        while cachedBytes + value.cost > byteLimit || cache.count >= countLimit {
            guard let oldest = cache.min(by: { $0.value.access < $1.value.access })?.key,
                let removed = cache.removeValue(forKey: oldest)
            else { break }
            cachedBytes -= removed.value.cost
        }
        revision &+= 1
        cache[key] = Entry(value: value, access: revision)
        cachedBytes += value.cost
    }
}
