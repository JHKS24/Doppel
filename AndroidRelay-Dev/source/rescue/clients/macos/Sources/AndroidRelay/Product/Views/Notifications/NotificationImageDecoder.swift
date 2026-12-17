import AppKit
import ImageIO

protocol NotificationIconStorage: Sendable {
    func read(device: String, package: String, revision: String) async -> Data?
    func write(_ data: Data, device: String, package: String, revision: String) async
}

struct NotificationPreviewIconStorage: NotificationIconStorage {
    func read(device: String, package: String, revision: String) async -> Data? {
        await PreviewDiskCache.shared.read(device: device, namespace: "icon", id: package, revision: revision)
    }
    func write(_ data: Data, device: String, package: String, revision: String) async {
        try? await PreviewDiskCache.shared.write(
            data, device: device, namespace: "icon", id: package, revision: revision)
    }
}

private actor NotificationDecodeWorker {
    static let shared = NotificationDecodeWorker()
    private static let sourcePixelLimit = 16_777_216
    func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard data.count <= NotificationCollectionLimits.detailBytes,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= Self.sourcePixelLimit / height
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
