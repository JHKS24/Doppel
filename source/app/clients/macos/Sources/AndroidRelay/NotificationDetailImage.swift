import AndroidRelayCore
import Foundation
import ImageIO

enum NotificationDetailImage {
    static func prepare(_ detail: ProductNotificationDetail) async -> ProductNotificationDetail {
        guard !detail.png.isEmpty else { return detail }
        let bytes = await Task.detached(priority: .utility) { boundedPNG(detail.png) }.value
        return ProductNotificationDetail(
            id: detail.id, body: detail.body, png: bytes ?? Data(),
            imageStatus: bytes == nil ? .failed : .available)
    }
    static func boundedPNG(_ data: Data) -> Data? {
        guard data.count <= 262_144,
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= NotificationCollectionLimits.sourcePixelLimit / height,
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512, kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), output.length <= 1_048_576 else { return nil }
        return output as Data
    }
}
