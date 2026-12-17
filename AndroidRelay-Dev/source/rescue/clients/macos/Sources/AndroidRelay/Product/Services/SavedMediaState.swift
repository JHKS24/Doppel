import Foundation

enum SavedMediaFailure: Error, Equatable {
    case missing, inaccessible, unsupportedMedia, storage, removedDevice, confirmationRequired
}
enum SavedMediaAvailability: Equatable, Sendable { case available(SavedMediaVersion), missing, inaccessible }
struct SavedMediaCacheKey: Hashable {
    let id: UUID
    let version: SavedMediaVersion
}
struct SavedMediaVersion: Hashable, Sendable {
    let volume: UInt64
    let inode: UInt64
    let bytes: UInt64
    let modified: Date
    let created: Date
    static func inspect(_ item: SavedPhoto) -> SavedMediaAvailability {
        do {
            let url: URL
            if let bookmark = item.bookmark {
                var stale = false
                url = try URL(
                    resolvingBookmarkData: bookmark, options: [.withSecurityScope], bookmarkDataIsStale: &stale)
            } else {
                url = URL(fileURLWithPath: item.path)
            }
            if url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) { return .missing }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                let inode = attributes[.systemFileNumber] as? NSNumber,
                let volume = attributes[.systemNumber] as? NSNumber,
                let size = attributes[.size] as? NSNumber,
                let modified = attributes[.modificationDate] as? Date
            else { return .inaccessible }
            return .available(
                SavedMediaVersion(
                    volume: volume.uint64Value, inode: inode.uint64Value,
                    bytes: size.uint64Value, modified: modified, created: attributes[.creationDate] as? Date ?? modified
                ))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch { return .inaccessible }
    }
}

enum SavedMediaRegistration: Equatable { case registered, failed(SavedMediaFailure) }
