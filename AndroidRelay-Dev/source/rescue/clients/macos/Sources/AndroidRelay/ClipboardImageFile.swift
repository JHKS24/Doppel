import AndroidRelayCore
import Foundation
import ImageIO

enum ClipboardImageFile {
    static func png(at url: URL) throws -> Data {
        try Task.checkCancellation()
        let handle: FileHandle
        do { handle = try TransferContract.openRegularFile(at: url) } catch is TransferContractError {
            throw ProductError.invalidFile
        }
        defer { try? handle.close() }
        var input = Data()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= ClipboardTuning.maximumImageBytes - input.count else { throw ProductError.invalidFile }
            input.append(chunk)
        }
        guard
            let source = CGImageSourceCreateWithData(
                input as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= ClipboardTuning.maximumImagePixels / height
        else { throw ProductError.invalidFile }
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        else { throw ProductError.invalidFile }
        try Task.checkCancellation()
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw ProductError.invalidFile
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), output.length <= ClipboardTuning.maximumImageBytes else {
            throw ProductError.invalidFile
        }
        try Task.checkCancellation()
        return output as Data
    }
}
