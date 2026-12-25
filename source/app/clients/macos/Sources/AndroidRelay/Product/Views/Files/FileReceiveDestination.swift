import AndroidRelayCore
import Foundation

extension ProductReceiveDestination {
    static let fileDestinationBookmarkKey = "receive.destination.bookmark"

    static func directoryAsync(creating: Bool = true) async throws -> URL {
        while !Task.isCancelled {
            let bookmark = UserDefaults.standard.data(forKey: fileDestinationBookmarkKey)
            let task = Task.detached(priority: .utility) {
                try FileReceiveDestinationResolver.resolve(bookmark: bookmark, creating: creating)
            }
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard UserDefaults.standard.data(forKey: fileDestinationBookmarkKey) == bookmark else { continue }
            if let refreshed = result.refreshedBookmark {
                UserDefaults.standard.set(refreshed, forKey: fileDestinationBookmarkKey)
            }
            return result.url
        }
        throw CancellationError()
    }

    static func displayPathAsync() async -> String {
        (try? await directoryAsync(creating: false).path) ?? L10n.render("저장 폴더를 다시 선택해 주세요")
    }
}

enum FileReceiveDestinationResolver {
    struct Result: Sendable {
        let url: URL
        let refreshedBookmark: Data?
    }
    static func resolve(bookmark: Data?, defaultDirectory: URL? = nil, creating: Bool = true) throws -> Result {
        try Task.checkCancellation()
        if let bookmark {
            var stale = false
            let url = try URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope], bookmarkDataIsStale: &stale)
            return Result(url: url, refreshedBookmark: stale ? try? url.bookmarkData(options: .withSecurityScope) : nil)
        }
        let url =
            defaultDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.name, isDirectory: true)
        if creating {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        return Result(url: url, refreshedBookmark: nil)
    }
}
