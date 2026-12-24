import Darwin
import Foundation

final class ADBLogRetention: @unchecked Sendable {
    static let shared = ADBLogRetention()
    static let limit = 4 * 1_024 * 1_024
    static let retained = 1_024 * 1_024
    private let queue = DispatchQueue(label: "local.androidrelay.adb-log", qos: .utility)
    private var source: DispatchSourceFileSystemObject?

    func start(_ file: URL) {
        queue.async { self.watch(file) }
    }

    static func trim(_ file: URL) {
        let fd = open(file.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        trim(fd)
    }

    private func watch(_ file: URL) {
        guard source == nil else { return }
        let fd = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return }
        guard Self.size(fd) != nil else {
            close(fd)
            return
        }
        let monitor = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.extend, .delete, .rename, .revoke], queue: queue)
        monitor.setCancelHandler { close(fd) }
        monitor.setEventHandler { [weak self] in
            guard let self, let source = self.source else { return }
            if !source.data.intersection([.delete, .rename, .revoke]).isEmpty {
                source.cancel()
                self.source = nil
                self.watch(file)
            } else {
                Self.trim(fd)
            }
        }
        source = monitor
        monitor.resume()
        Self.trim(fd)
    }

    private static func size(_ fd: Int32) -> off_t? {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(), info.st_nlink == 1
        else { return nil }
        return info.st_size
    }

    private static func trim(_ fd: Int32) {
        guard let total = size(fd), total > limit else { return }
        var tail = Data(count: retained)
        let count = tail.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, total - off_t($0.count)) }
        guard count == retained else { return }
        if let line = tail.firstIndex(of: 10), line + 1 < tail.endIndex { tail.removeFirst(line + 1) }
        let written = tail.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
        guard written == tail.count else { return }
        _ = ftruncate(fd, off_t(written))
    }

    deinit { source?.cancel() }
}
