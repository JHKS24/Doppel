import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

enum MirrorCommandFailure: Error, Equatable, Sendable { case closed, overflow, writeFailed, timedOut }

final class MirrorCommandWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "local.androidrelay.renderer-writer")
    private let lock = NSLock()
    private let failure: @Sendable (MirrorCommandFailure) -> Void
    private var pendingBytes = 0
    private var accepting = true
    private var closed = false
    private var reported = false
    private let timeout: TimeInterval
    private let configured: Bool
    static let maximumBytes = 65_536

    init(
        _ handle: FileHandle, timeout: TimeInterval = 1,
        failure: @escaping @Sendable (MirrorCommandFailure) -> Void
    ) {
        precondition(timeout.isFinite && timeout > 0)
        self.handle = handle
        self.timeout = timeout
        self.failure = failure
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        var ok = flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
        #if canImport(Darwin)
            ok = ok && fcntl(fd, F_SETNOSIGPIPE, 1) == 0
        #endif
        configured = ok
    }

    func submit(_ data: Data) throws {
        try lock.withLock { try enqueue(data) }
    }

    func finish(with final: Data) throws {
        try lock.withLock {
            try enqueue(final)
            accepting = false
            queue.async { [self] in
                lock.withLock { closed = true }
                try? handle.close()
            }
        }
    }

    private func enqueue(_ data: Data) throws {
        guard accepting && !closed else { throw MirrorCommandFailure.closed }
        guard configured else { throw MirrorCommandFailure.writeFailed }
        guard !data.isEmpty, data.count <= Self.maximumBytes - pendingBytes else {
            throw MirrorCommandFailure.overflow
        }
        pendingBytes += data.count
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let buffer = ErasableCommand(data)
        queue.async { [self, buffer] in
            let count = buffer.bytes.count
            defer {
                buffer.clear()
                lock.withLock { pendingBytes -= count }
            }
            if let result = write(buffer.bytes, deadline: deadline) { fail(result) }
        }
    }

    func close() {
        let first = lock.withLock {
            let first = !closed
            accepting = false
            closed = true
            return first
        }
        if first { queue.async { [handle] in try? handle.close() } }
    }

    private func fail(_ reason: MirrorCommandFailure) {
        let publish = lock.withLock {
            let publish = !reported && !closed
            reported = true
            return publish
        }
        close()
        if publish { failure(reason) }
    }

    private func write(_ data: Data, deadline: TimeInterval) -> MirrorCommandFailure? {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                if lock.withLock({ closed }) { return nil }
                if ProcessInfo.processInfo.systemUptime >= deadline { return .timedOut }
                #if canImport(Darwin)
                    let count = Darwin.write(
                        handle.fileDescriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                #else
                    let count = Glibc.write(
                        handle.fileDescriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                #endif
                if count > 0 {
                    offset += count
                    continue
                }
                if count < 0 && errno == EINTR { continue }
                if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&descriptor, 1, 25)
                    continue
                }
                return errno == EPIPE ? .closed : .writeFailed
            }
            return nil
        }
    }
}

private final class ErasableCommand: @unchecked Sendable {
    var bytes: Data
    init(_ bytes: Data) { self.bytes = bytes.withUnsafeBytes { Data($0) } }
    func clear() {
        bytes.resetBytes(in: 0..<bytes.count)
        bytes.removeAll(keepingCapacity: false)
    }
    deinit { clear() }
}
