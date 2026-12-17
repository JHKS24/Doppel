import Darwin
import Foundation

final class ADBProcessTrustCache: @unchecked Sendable {
    static let shared = ADBProcessTrustCache()
    private struct FileIdentity: Equatable {
        let path: String
        let device: dev_t, inode: ino_t, size: off_t
        let modifiedSeconds: Int, modifiedNanoseconds: Int, changedSeconds: Int, changedNanoseconds: Int
        init?(_ url: URL) {
            path = url.resolvingSymlinksInPath().path
            var value = stat()
            guard stat(path, &value) == 0, value.st_mode & S_IFMT == S_IFREG else { return nil }
            device = value.st_dev
            inode = value.st_ino
            size = value.st_size
            modifiedSeconds = value.st_mtimespec.tv_sec
            modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec
            changedNanoseconds = value.st_ctimespec.tv_nsec
        }
    }
    private struct Identity: Equatable {
        let owner: ADBServerHandoff.Owner
        let expected: FileIdentity, running: FileIdentity
        init?(_ owner: ADBServerHandoff.Owner, _ executable: URL) {
            guard let expected = FileIdentity(executable),
                let running = FileIdentity(URL(fileURLWithPath: owner.executable))
            else { return nil }
            self.owner = owner
            self.expected = expected
            self.running = running
        }
    }
    private let lock = NSLock()
    private var entries: [Int32: Identity] = [:]
    func trusted(
        _ owner: ADBServerHandoff.Owner, executable: URL, allowValidation: Bool,
        validate: () -> Bool
    ) -> Bool {
        guard let identity = Identity(owner, executable) else {
            lock.withLock { entries[owner.pid] = nil }
            return false
        }
        if lock.withLock({ entries[owner.pid] == identity }) { return true }
        lock.withLock { entries[owner.pid] = nil }
        guard allowValidation, validate(), Identity(owner, executable) == identity else { return false }
        lock.withLock {
            if entries.count >= 16 { entries.removeAll() }
            entries[owner.pid] = identity
        }
        return true
    }
}
