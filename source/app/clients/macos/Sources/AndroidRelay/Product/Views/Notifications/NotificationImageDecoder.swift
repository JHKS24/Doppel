import AppKit
import ImageIO

protocol NotificationIconStorage: Sendable {
    func lastIcon(device: String, package: String) async -> Data?
    func read(device: String, package: String, revision: String) async -> Data?
    func write(_ data: Data, device: String, package: String, revision: String) async
    func has(device: String, package: String, revision: String) async -> Bool
}

extension NotificationIconStorage {
    func lastIcon(device: String, package: String) async -> Data? { nil }
    func has(device: String, package: String, revision: String) async -> Bool {
        await read(device: device, package: package, revision: revision) != nil
    }
}

struct NotificationPreviewIconStorage: NotificationIconStorage {
    let cache: PreviewDiskCache

    init(cache: PreviewDiskCache = .shared) { self.cache = cache }

    func lastIcon(device: String, package: String) async -> Data? {
        await cache.lastIcon(device: device, id: package)
    }
    func read(device: String, package: String, revision: String) async -> Data? {
        await cache.read(device: device, namespace: "icon", id: package, revision: revision)
    }
    func has(device: String, package: String, revision: String) async -> Bool {
        await cache.has(device: device, namespace: "icon", id: package, revision: revision)
    }
    func write(_ data: Data, device: String, package: String, revision: String) async {
        try? await cache.write(data, device: device, namespace: "icon", id: package, revision: revision)
    }
}

private actor NotificationDecodeWorker {
    static let shared = NotificationDecodeWorker()
    func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard !Task.isCancelled, data.count <= NotificationCollectionLimits.detailBytes,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= NotificationCollectionLimits.sourcePixelLimit / height
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
    }
}

enum NotificationImageDecoder {
    @MainActor static func decode(_ data: Data, maxPixels: Int = NotificationCollectionLimits.iconPixels) async
        -> NSImage?
    {
        guard !Task.isCancelled else { return nil }
        let image = await NotificationDecodeWorker.shared.decode(data, maxPixels: maxPixels)
        guard !Task.isCancelled, let image else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

struct NotificationIconRecency {
    private(set) var packages: [String] = []
    mutating func touch(_ package: String, limit: Int = NotificationCollectionLimits.iconCount) -> String? {
        packages.removeAll { $0 == package }
        packages.append(package)
        return packages.count > limit ? packages.removeFirst() : nil
    }
}
