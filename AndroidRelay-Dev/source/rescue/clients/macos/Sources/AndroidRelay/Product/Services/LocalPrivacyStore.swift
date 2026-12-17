import AndroidRelayCore
import Darwin
import Foundation

enum LocalPrivacyStore {
    enum LegacyState: Equatable, Sendable { case absent, confirmationRequired(bytes: Int), unsupported, failed }
    private static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/companion-cache-v1.json")
    }
    static func legacyState(at url: URL? = nil) -> LegacyState {
        let url = url ?? defaultURL
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return errno == ENOENT ? .absent : .failed }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .unsupported }
        return .confirmationRequired(bytes: Int(clamping: info.st_size))
    }
    static func deleteLegacyMessageCache(confirmed: Bool, at url: URL? = nil) throws -> Bool {
        guard confirmed else { return false }
        let url = url ?? defaultURL
        switch legacyState(at: url) {
        case .absent: return false
        case .confirmationRequired:
            guard Darwin.unlink(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return true
        case .unsupported, .failed: throw CocoaError(.fileWriteNoPermission)
        }
    }
}
