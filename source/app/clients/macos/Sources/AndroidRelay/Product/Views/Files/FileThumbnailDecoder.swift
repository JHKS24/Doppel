import AVFoundation
import AppKit
import ImageIO

enum FileThumbnailDecoder {
    static let maximumPixelSize = 288
    static let maximumCacheBytes = 32 * 1_024 * 1_024
    static let maximumCacheItems = 128

    static func decode(_ bytes: Data) -> CGImage? {
        guard !Task.isCancelled,
            let source = CGImageSourceCreateWithData(
                bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return thumbnail(source)
    }

    static func decode(_ item: SavedPhoto) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let url = resolve(item)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if item.isVideo {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
            return try? generator.copyCGImage(at: .zero, actualTime: nil)
        }
        guard
            let source = CGImageSourceCreateWithURL(
                url as CFURL,
                [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return thumbnail(source)
    }

    static func resolve(_ item: SavedPhoto) -> URL {
        if let bookmark = item.bookmark {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope],
                bookmarkDataIsStale: &stale)
            {
                return url
            }
        }
        return URL(fileURLWithPath: item.path)
    }

    private static func thumbnail(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
    }
}

@MainActor final class FileThumbnailCache<Key: Hashable, Value> {
    private var values: [Key: (value: Value, cost: Int)] = [:]
    private var order: [Key] = []
    private(set) var cost = 0
    var count: Int { values.count }
    let maximumCost: Int
    let maximumCount: Int
    init(
        maximumCost: Int = FileThumbnailDecoder.maximumCacheBytes,
        maximumCount: Int = FileThumbnailDecoder.maximumCacheItems
    ) {
        self.maximumCost = max(1, maximumCost)
        self.maximumCount = max(1, maximumCount)
    }
    func value(for key: Key) -> Value? {
        guard let result = values[key]?.value else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return result
    }
    func insert(_ value: Value, for key: Key, cost itemCost: Int) {
        if let old = values.removeValue(forKey: key) {
            cost -= old.cost
            order.removeAll { $0 == key }
        }
        guard itemCost >= 0, itemCost <= maximumCost else { return }
        values[key] = (value, itemCost)
        order.append(key)
        cost += itemCost
        while cost > maximumCost || count > maximumCount {
            let key = order.removeFirst()
            if let old = values.removeValue(forKey: key) { cost -= old.cost }
        }
    }
    func removeAll() {
        values.removeAll()
        order.removeAll()
        cost = 0
    }
}
