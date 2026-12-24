import AndroidRelayCore
import CoreGraphics
import Foundation
import ImageIO

enum NotificationCustomIconImporter {
    enum Failure: Error, Equatable {
        case notRegularFile, inputTooLarge, unreadable, unsupportedImage, imageTooLarge, encodeFailed

        var message: String {
            switch self {
            case .notRegularFile: L10n.render("일반 파일만 아이콘으로 쓸 수 있어요.")
            case .inputTooLarge: L10n.render("10MB보다 큰 파일은 아이콘으로 쓸 수 없어요.")
            case .unreadable: L10n.render("파일을 읽지 못했어요.")
            case .unsupportedImage: L10n.render("PNG, JPEG, HEIC 이미지만 쓸 수 있어요.")
            case .imageTooLarge: L10n.render("이미지가 너무 커요. 긴 변은 16,384픽셀 이하, 전체는 16,777,216화소 이하로 골라 주세요.")
            case .encodeFailed: L10n.render("아이콘을 만들지 못했어요.")
            }
        }
    }

    static let maxInputBytes = 10 * 1_024 * 1_024
    static let maxOutputBytes = 262_144
    static let maxSourceSide = 16_384
    static let outputSide = 256
    private static let fallbackSides = [256, 192, 128, 96]
    private static let acceptedTypes: Set<String> = ["public.png", "public.jpeg", "public.heic", "public.heif"]

    static func normalizedPNG(from url: URL) async throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let job = Task.detached(priority: .userInitiated) { try normalize(url) }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }

    private static func normalize(_ url: URL) throws -> Data {
        try Task.checkCancellation()
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw Failure.notRegularFile }
        if let size = values?.fileSize, size > maxInputBytes { throw Failure.inputTooLarge }

        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: maxInputBytes + 1) ?? Data()
        } catch { throw Failure.unreadable }
        guard !data.isEmpty else { throw Failure.unreadable }
        guard data.count <= maxInputBytes else { throw Failure.inputTooLarge }
        try Task.checkCancellation()

        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) >= 1,
            let type = CGImageSourceGetType(source) as String?, acceptedTypes.contains(type)
        else { throw Failure.unsupportedImage }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            width > 0, height > 0
        else { throw Failure.unsupportedImage }
        guard width <= maxSourceSide, height <= maxSourceSide,
            width <= NotificationCollectionLimits.sourcePixelLimit / height
        else { throw Failure.imageTooLarge }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: outputSide,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            thumbnail.width > 0, thumbnail.height > 0
        else { throw Failure.unsupportedImage }
        try Task.checkCancellation()

        for side in fallbackSides {
            try Task.checkCancellation()
            let png = try encodeSRGBPNG(thumbnail, maxSide: side)
            if png.count <= maxOutputBytes { return png }
        }
        throw Failure.encodeFailed
    }

    private static func encodeSRGBPNG(_ image: CGImage, maxSide: Int) throws -> Data {
        let scale = min(1, CGFloat(maxSide) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.encodeFailed }
        context.interpolationQuality = .high
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rendered = context.makeImage() else { throw Failure.encodeFailed }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw Failure.encodeFailed
        }
        CGImageDestinationAddImage(destination, rendered, nil)
        guard CGImageDestinationFinalize(destination), output.length > 0 else { throw Failure.encodeFailed }
        return output as Data
    }
}
