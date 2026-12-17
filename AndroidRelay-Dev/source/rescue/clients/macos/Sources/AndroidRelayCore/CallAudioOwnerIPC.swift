import Darwin
import Foundation

public struct CallAudioOwnerRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case moveToMac, moveToPhone }
    public let action: Action
    public let call: CallIdentity
    public let expiresAtUptime: TimeInterval
    public init(
        action: Action, call: CallIdentity, expiresAtUptime: TimeInterval = ProcessInfo.processInfo.systemUptime + 15
    ) {
        self.action = action
        self.call = call
        self.expiresAtUptime = expiresAtUptime
    }
    public func validate() throws {
        let remaining = expiresAtUptime - ProcessInfo.processInfo.systemUptime
        guard remaining > 0, remaining <= 15 else { throw V2Error.expired }
        guard call.sourceEpoch.count == 32, call.sourceEpoch.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
            let generation = Int64(call.generation), generation >= 0, String(generation) == call.generation
        else { throw V2Error.invalid }
    }
}
public enum CallAudioOwnerReply: String, Codable, Sendable {
    case macConfirmed, phoneControlled, unknown, staleCall, unavailable
}

public final class CallAudioOwnerIPC: @unchecked Sendable {
    private let fd: Int32
    private let ownership: ApplicationInstanceLock
    private let path: String
    private let lock = NSLock()
    private var stopped = false
    public init(directory: URL, handle: @escaping @Sendable (CallAudioOwnerRequest) async -> CallAudioOwnerReply) throws
    {
        let url = directory.appending(path: "call-audio.sock")
        guard
            let ownership = try ApplicationInstanceLock.acquire(at: directory.appending(path: "call-audio-owner.lock"))
        else {
            throw V2Error.busy
        }
        self.ownership = ownership
        path = url.path
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw V2Error.closed }
        do {
            var address = try Self.address(path)
            unlink(path)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard result == 0, chmod(path, 0o600) == 0, listen(fd, 4) == 0 else { throw V2Error.closed }
        } catch {
            Darwin.close(fd)
            throw error
        }
        let listener = fd
        let isStopped: @Sendable () -> Bool = { [weak self] in
            guard let self else { return true }
            return self.lock.withLock { self.stopped }
        }
        DispatchQueue(label: "local.androidrelay.call-audio-owner").async {
            while !isStopped() {
                let client = LocalSocketAccept.next(
                    stopped: isStopped,
                    accept: { Darwin.accept(listener, nil, nil) })
                if client < 0 { return }
                guard Self.sameUser(client) else {
                    Darwin.close(client)
                    continue
                }
                Self.deadline(client)
                do {
                    let request = try JSONDecoder().decode(CallAudioOwnerRequest.self, from: Self.read(client))
                    try request.validate()
                    let completed = DispatchSemaphore(value: 0)
                    let socket = CallAudioClientSocket(client)
                    let operation = Task {
                        let result = await handle(request)
                        if let data = try? JSONEncoder().encode(result) { try? Self.write(client, data) }
                        socket.close()
                        completed.signal()
                    }
                    if completed.wait(
                        timeout: .now() + max(0, request.expiresAtUptime - ProcessInfo.processInfo.systemUptime))
                        == .timedOut
                    {
                        operation.cancel()
                        socket.shutdown()
                    }
                } catch { Darwin.close(client) }
            }
        }
    }
    public func stop() {
        guard
            lock.withLock({
                if stopped { return false }
                stopped = true
                return true
            })
        else { return }
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
        unlink(path)
    }
    deinit { stop() }
    public static func request(_ request: CallAudioOwnerRequest, directory: URL) async -> CallAudioOwnerReply {
        await Task.detached(priority: .userInitiated) {
            do {
                try request.validate()
                let fd = socket(AF_UNIX, SOCK_STREAM, 0)
                guard fd >= 0 else { return .unavailable }
                defer { Darwin.close(fd) }
                Self.deadline(fd)
                var address = try Self.address(directory.appending(path: "call-audio.sock").path)
                let status = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                guard status == 0, sameUser(fd) else { return .unavailable }
                try write(fd, JSONEncoder().encode(request))
                return try JSONDecoder().decode(CallAudioOwnerReply.self, from: read(fd))
            } catch { return .unavailable }
        }.value
    }
    private static func address(_ path: String) throws -> sockaddr_un {
        var value = sockaddr_un()
        value.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: value.sun_path) else { throw V2Error.size }
        value.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &value.sun_path) { $0.copyBytes(from: bytes) }
        return value
    }
    private static func sameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }
    private static func deadline(_ fd: Int32) {
        var duration = timeval(tv_sec: 15, tv_usec: 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &duration, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &duration, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    }
    private static func read(_ fd: Int32) throws -> Data {
        func bytes(_ count: Int) throws -> Data {
            var value = Data(count: count)
            var offset = 0
            while offset < count {
                let read = value.withUnsafeMutableBytes {
                    recv(fd, $0.baseAddress!.advanced(by: offset), count - offset, 0)
                }
                guard read > 0 else { throw V2Error.closed }
                offset += read
            }
            return value
        }
        let header = try bytes(4)
        let count = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...4_096).contains(count) else { throw V2Error.size }
        return try bytes(count)
    }
    private static func write(_ fd: Int32, _ value: Data) throws {
        guard (1...4_096).contains(value.count) else { throw V2Error.size }
        let count = UInt32(value.count)
        let data =
            Data([UInt8(count >> 24), UInt8((count >> 16) & 255), UInt8((count >> 8) & 255), UInt8(count & 255)])
            + value
        var offset = 0
        while offset < data.count {
            let sent = data.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: offset), data.count - offset, 0) }
            guard sent > 0 else { throw V2Error.closed }
            offset += sent
        }
    }
}

private final class CallAudioClientSocket: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32?
    init(_ descriptor: Int32) { self.descriptor = descriptor }
    func shutdown() {
        lock.withLock { if let descriptor { Darwin.shutdown(descriptor, SHUT_RDWR) } }
    }
    func close() {
        lock.withLock {
            guard let descriptor else { return }
            self.descriptor = nil
            Darwin.close(descriptor)
        }
    }
}
