import Darwin
import Foundation

public final class ApplicationInstanceLock {
    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    deinit {
        flock(descriptor, LOCK_UN)
        Darwin.close(descriptor)
    }

    public static func acquire(at url: URL) throws -> ApplicationInstanceLock? {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            Darwin.close(descriptor)
            if code == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        let lease = ApplicationInstanceLock(descriptor: descriptor)
        let owner = Array("\(getpid())\n".utf8)
        guard ftruncate(descriptor, 0) == 0,
            owner.withUnsafeBytes({ Darwin.write(descriptor, $0.baseAddress, $0.count) }) == owner.count
        else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return lease
    }

    public static func ownerPID(at url: URL) -> Int32? {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
            let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0
        else { return nil }
        return pid
    }
}
