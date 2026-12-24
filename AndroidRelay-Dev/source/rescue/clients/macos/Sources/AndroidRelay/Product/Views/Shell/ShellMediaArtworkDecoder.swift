import AppKit
import ImageIO

@MainActor enum ShellMediaArtworkDecoder {
    private static let cache = ShellArtworkCache()

    static func decode(_ data: Data) async -> NSImage? {
        guard let image = await cache.image(data), !Task.isCancelled else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

actor ShellArtworkCache {
    static let maximumEncodedBytes = 262_144
    static let thumbnailPixels = 192
    static let maximumSourcePixels = 16_777_216
    static let entryLimit = 8
    private enum Entry { case image(CGImage), invalid }
    private var entries: [Data: Entry] = [:]
    private var recency: [Data] = []
    private(set) var decodeCount = 0
    private(set) var cacheHitCount = 0
    var cachedCount: Int { entries.count }

    func image(_ data: Data) -> CGImage? {
        guard !Task.isCancelled, !data.isEmpty, data.count <= Self.maximumEncodedBytes else { return nil }
        if let entry = entries[data] {
            cacheHitCount += 1
            touch(data)
            if case .image(let image) = entry { return image }
            return nil
        }
        decodeCount += 1
        let image = Self.decode(data)
        guard !Task.isCancelled else { return nil }
        entries[data] = image.map(Entry.image) ?? .invalid
        touch(data)
        while recency.count > Self.entryLimit { entries.removeValue(forKey: recency.removeFirst()) }
        return image
    }

    private func touch(_ data: Data) {
        recency.removeAll { $0 == data }
        recency.append(data)
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= maximumSourcePixels / height
        else { return nil }
        guard
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary),
            let context = CGContext(
                data: nil, width: thumbnail.width, height: thumbnail.height,
                bitsPerComponent: 8, bytesPerRow: thumbnail.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: thumbnail.width, height: thumbnail.height))
        return context.makeImage()
    }
}
