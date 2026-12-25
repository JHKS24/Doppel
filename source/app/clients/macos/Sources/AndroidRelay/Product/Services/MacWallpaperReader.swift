import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct MacWallpaperSource: Equatable, Sendable {
    let url: URL
    let dark: Bool

    @MainActor static func current() -> Self? {
        let screens = NSScreen.screens
        let builtIn = screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(number.uint32Value) != 0
        }
        guard let screen = builtIn ?? screens.first,
            let url = NSWorkspace.shared.desktopImageURL(for: screen), url.isFileURL
        else { return nil }
        return Self(url: url, dark: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark")
    }
}

struct MacWallpaperImage: Sendable {
    static let clear = Self()
    let jpeg: Data?
    let sha256: String

    private init() {
        jpeg = nil
        sha256 = ""
    }

    init(jpeg: Data) {
        self.jpeg = jpeg
        sha256 = SHA256.hash(data: jpeg).map { String(format: "%02x", $0) }.joined()
    }
}

actor MacWallpaperReader {
    enum Event { case connected, home, desktop }
    static let maximumBytes = 48_000
    private struct Stamp: Equatable {
        let source: MacWallpaperSource
        let fileNumber: UInt64
        let modified: Date
        let size: UInt64

        init?(_ source: MacWallpaperSource) {
            guard source.url.isFileURL else { return nil }
            let resolved = source.url.resolvingSymlinksInPath()
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                let number = attributes[.systemFileNumber] as? NSNumber,
                let date = attributes[.modificationDate] as? Date,
                let bytes = attributes[.size] as? NSNumber
            else { return nil }
            self.source = MacWallpaperSource(url: resolved, dark: source.dark)
            fileNumber = number.uint64Value
            modified = date
            size = bytes.uint64Value
        }
    }
    private var cached: (Stamp, MacWallpaperImage)?
    private var initial: Stamp?

    func image(for source: MacWallpaperSource?, event: Event = .home) -> MacWallpaperImage? {
        let stamp = source.flatMap(Stamp.init)
        guard let url = stamp?.source.url ?? source?.url, url.isFileURL, !url.hasDirectoryPath,
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) != true
        else {
            initial = nil
            return .clear
        }
        if event == .connected {
            initial = stamp
            return nil
        }
        if event == .desktop, stamp == initial { return nil }
        initial = nil
        guard let stamp else { return nil }
        if let cached, cached.0 == stamp { return cached.1 }
        guard let image = autoreleasepool(invoking: { Self.thumbnail(stamp.source) }) else { return nil }
        cached = (stamp, image)
        return image
    }

    private static func thumbnail(_ input: MacWallpaperSource) -> MacWallpaperImage? {
        guard
            let source = CGImageSourceCreateWithURL(
                input.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true,
            CGImageSourceGetCount(source) > 0
        else { return nil }
        let index = frame(in: source, dark: input.dark)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { return nil }
        let rotated = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let scale = min(1, 640 / Double(rotated ? height : width), 1_600 / Double(rotated ? width : height))
        let side = max(1, Int((Double(max(width, height)) * scale).rounded()))
        for limit in [side, side * 9 / 10, side / 2, side / 4] where limit > 0 {
            var options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let factor = [8, 4, 2].first(where: { max(width, height) / $0 >= limit }) {
                options[kCGImageSourceSubsampleFactor] = factor
            }
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                return nil
            }
            if image.width <= 640, image.height <= 1_600, let result = jpeg(image) { return result }
        }
        return nil
    }

    private static func jpeg(_ image: CGImage) -> MacWallpaperImage? {
        for quality in [0.82, 0.68, 0.54, 0.40, 0.26, 0.12, 0.0] {
            let data = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(
                output, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(output) else { return nil }
            if data.length <= maximumBytes { return MacWallpaperImage(jpeg: data as Data) }
        }
        return nil
    }

    private static func frame(in source: CGImageSource, dark: Bool) -> Int {
        let count = CGImageSourceGetCount(source)
        guard count > 1, let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return 0 }
        for key in ["apr", "solar", "h24"] {
            let path = "apple_desktop:\(key)" as CFString
            guard let value = CGImageMetadataCopyStringValueWithPath(metadata, nil, path) as String?,
                let data = Data(base64Encoded: value, options: .ignoreUnknownCharacters),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            let appearance = plist["ap"] as? [String: Any] ?? plist
            if let index = appearance[dark ? "d" : "l"] as? Int, (0..<count).contains(index) { return index }
        }
        return 0
    }
}
