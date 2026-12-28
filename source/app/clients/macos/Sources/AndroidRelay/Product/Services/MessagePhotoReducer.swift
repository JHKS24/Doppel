import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MessagePhotoReducer {
    static let longestSide = 2_560
    static let shortestSide = 640
    private static let qualities = [0.85, 0.7, 0.55]

    static func canReduce(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            CGImageSourceGetStatus(source) == .statusComplete,
            let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .image)
        else { return false }
        let count = CGImageSourceGetCount(source)
        return count == 1 || count > 1 && (type.conforms(to: .heic) || type.conforms(to: .heif))
    }

    static func reduce(_ url: URL, to maximum: Int) -> Data? {
        guard maximum > 0, canReduce(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let decoded = CGImageSourceCreateThumbnailAtIndex(
                source, CGImageSourceGetPrimaryImageIndex(source),
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: longestSide,
                ] as CFDictionary)
        else { return nil }
        var side = max(decoded.width, decoded.height)
        while true {
            guard let image = scaled(decoded, side: side) else { return nil }
            for quality in qualities {
                if let data = jpeg(image, quality: quality), data.count <= maximum { return data }
            }
            guard side > shortestSide else { return nil }
            side = max(shortestSide, side * 3 / 4)
        }
    }

    private static func scaled(_ image: CGImage, side: Int) -> CGImage? {
        let ratio = Double(side) / Double(max(image.width, image.height))
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(frame)
        context.interpolationQuality = .high
        context.draw(image, in: frame)
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
