import AndroidRelayCore
import Foundation
import ImageIO
import UserNotifications

struct RelayNotificationIcon {
    let attachment: UNNotificationAttachment
    private let directory: URL
    init(png: Data) throws {
        guard png.count <= 262_144, png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
            let source = CGImageSourceCreateWithData(png as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            (1...256).contains(width), (1...256).contains(height)
        else { throw CocoaError(.fileReadCorruptFile) }
        let folder = AppTemporaryFiles.url(prefix: "android-relay-icon-")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            let file = folder.appending(path: "app-icon.png")
            try png.write(to: file, options: [.atomic])
            attachment = try UNNotificationAttachment(
                identifier: "source-app-icon", url: file,
                options: [UNNotificationAttachmentOptionsThumbnailHiddenKey: false])
            directory = folder
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
    func removeStagingFile() { try? FileManager.default.removeItem(at: directory) }
}
