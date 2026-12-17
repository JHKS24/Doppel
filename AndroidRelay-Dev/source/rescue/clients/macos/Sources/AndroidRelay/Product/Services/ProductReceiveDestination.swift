import AndroidRelayCore
import AppKit
import Foundation

@MainActor enum ProductReceiveDestination {
    private static let key = "receive.destination.bookmark"
    static func directory() throws -> URL {
        if let bookmark = UserDefaults.standard.data(forKey: key) {
            var stale = false
            let url = try URL(
                resolvingBookmarkData: bookmark, options: [.withSecurityScope], bookmarkDataIsStale: &stale)
            if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope) {
                UserDefaults.standard.set(refreshed, forKey: key)
            }
            return url
        }
        let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.name, isDirectory: true)
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        return url
    }
    static var displayPath: String { (try? directory().path) ?? L10n.render("저장 폴더를 다시 선택해 주세요") }
    @discardableResult static func choose() throws -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.render("저장 폴더 선택")
        panel.directoryURL = try? directory()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        UserDefaults.standard.set(try url.bookmarkData(options: .withSecurityScope), forKey: key)
        return url
    }
}
