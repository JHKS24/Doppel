import Darwin
import Foundation
import Security

enum ADBProvisioningTransport {
    static func run(executable: URL, arguments: [String], input: Data) async throws -> CommandResult {
        guard arguments.count == 5, arguments[0] == "-s", arguments[2] == "shell", arguments[3] == "-T",
            arguments[4].hasSuffix(" --provision-v2"), input.count <= 16_388,
            let port = ADBServerStartupGate.localPort(ProcessInfo.processInfo.environment)
        else {
            throw ConnectionEngineError.insecureProvisioning
        }
        try await ADBServerStartupGate.prepare(executableURL: executable, use: .exclusive)
        let connection = ADBProvisioningConnection()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(
                        with: Result {
                            try connection.run(port: port, serial: arguments[1], command: arguments[4], input: input) {
                                fd in
                                guard let pid = listener(port: port) else { return false }
                                return allowsConnection(fd, pid: pid, executable: executable)
                            }
                        })
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }
    private static func listener(port: UInt16) -> Int32? {
        ADBServerOwnership.listenerOwner(port: port)?.pid
    }
    static func allowsConnection(_ fd: Int32, pid: Int32, executable: URL) -> Bool {
        guard !Thread.isMainThread, let before = ADBServerHandoff.owner(pid), ownsConnection(fd, pid: pid) else {
            return false
        }
        do {
            try ADBServerStartupGate.waitForPreparation(timeout: 3) {
                guard try await trustedProcess(before, executable: executable) else {
                    throw ConnectionEngineError.insecureProvisioning
                }
            }
        } catch { return false }
        guard ADBServerHandoff.owner(pid) == before else { return false }
        return ownsConnection(fd, pid: pid)
    }
    static func trustedProcess(
        _ process: ADBServerHandoff.Owner, executable: URL,
        purpose: ADBProcessTrustCache.Purpose = .connection,
        cache: ADBProcessTrustCache = .shared,
        owner: @escaping @Sendable (Int32) -> ADBServerHandoff.Owner? = ADBServerHandoff.owner,
        validate: @escaping @Sendable (Int32, URL) -> Bool = validateSignature
    ) async throws -> Bool {
        try await cache.trusted(process, executable: executable, purpose: purpose, current: owner, validate: validate)
    }
    private static func validateSignature(_ pid: Int32, executable: URL) -> Bool {
        var expected: SecStaticCode?
        var host: SecCode?
        var hostStatic: SecStaticCode?
        var peer: SecCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(executable as CFURL, [], &expected) == errSecSuccess, let expected,
            SecStaticCodeCheckValidity(expected, [], nil) == errSecSuccess,
            SecCodeCopySelf([], &host) == errSecSuccess, let host,
            SecCodeCopyStaticCode(host, [], &hostStatic) == errSecSuccess, let hostStatic,
            let signer = certificate(expected), signer == certificate(hostStatic),
            SecCodeCopyDesignatedRequirement(expected, [], &requirement) == errSecSuccess, let requirement,
            SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &peer)
                == errSecSuccess,
            let peer
        else { return false }
        return SecCodeCheckValidity(peer, [], requirement) == errSecSuccess
    }
    private static func certificate(_ code: SecStaticCode) -> Data? {
        var raw: CFDictionary?
        guard
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
            let info = raw as? [CFString: Any], let certs = info[kSecCodeInfoCertificates] as? [SecCertificate],
            let first = certs.first
        else { return nil }
        return SecCertificateCopyData(first) as Data
    }
    static func ownsConnection(_ fd: Int32, pid: Int32) -> Bool {
        var local = sockaddr_in()
        var remote = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard
            withUnsafeMutablePointer(
                to: &local, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } })
                == 0
        else { return false }
        size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard
            withUnsafeMutablePointer(
                to: &remote, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &size) } })
                == 0,
            local.sin_family == AF_INET, remote.sin_family == AF_INET,
            remote.sin_addr.s_addr == inet_addr("127.0.0.1")
        else { return false }
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0, needed <= 1_048_576 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / MemoryLayout<proc_fdinfo>.stride + 32)
        let count = fds.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { return false }
        for item in fds.prefix(Int(count) / MemoryLayout<proc_fdinfo>.stride)
        where item.proc_fdtype == PROX_FDTYPE_SOCKET {
            var socket = socket_fdinfo()
            let result = withUnsafeMutablePointer(to: &socket) {
                proc_pidfdinfo(pid, item.proc_fd, PROC_PIDFDSOCKETINFO, $0, Int32(MemoryLayout<socket_fdinfo>.size))
            }
            guard result == MemoryLayout<socket_fdinfo>.size, socket.psi.soi_family == AF_INET,
                socket.psi.soi_kind == SOCKINFO_TCP,
                socket.pfi.fi_status & UInt32(PROC_FP_SHARED) == 0
            else { continue }
            let tcp = socket.psi.soi_proto.pri_tcp
            let ip = tcp.tcpsi_ini
            if tcp.tcpsi_state == TSI_S_ESTABLISHED,
                UInt16(truncatingIfNeeded: ip.insi_lport) == remote.sin_port,
                UInt16(truncatingIfNeeded: ip.insi_fport) == local.sin_port,
                ip.insi_laddr.ina_46.i46a_addr4.s_addr == remote.sin_addr.s_addr,
                ip.insi_faddr.ina_46.i46a_addr4.s_addr == local.sin_addr.s_addr
            {
                return true
            }
        }
        return false
    }
}

final class ADBProvisioningConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var cancelled = false
    func cancel() {
        lock.withLock {
            cancelled = true
            if descriptor >= 0 { _ = shutdown(descriptor, SHUT_RDWR) }
        }
    }
    func run(
        port: UInt16, serial: String, command: String, input: Data,
        authorize: (Int32) -> Bool
    ) throws -> CommandResult {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ConnectionEngineError.insecureProvisioning }
        defer {
            lock.withLock {
                descriptor = -1
                close(fd)
            }
        }
        try lock.withLock {
            if cancelled { throw CancellationError() }
            descriptor = fd
        }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        guard
            withUnsafePointer(
                to: &address,
                {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }) == 0
        else { throw ConnectionEngineError.insecureProvisioning }
        let deadline = ContinuousClock.now + .seconds(30)
        func transfer(_ option: Int32, _ operation: () -> Int) throws -> Int {
            while true {
                if lock.withLock({ cancelled }) { throw CancellationError() }
                let left = Int((ContinuousClock.now.duration(to: deadline) / .microseconds(1)).rounded(.up))
                guard left > 0 else { throw CommandRunnerError.timeout }
                var timeout = timeval(tv_sec: left / 1_000_000, tv_usec: Int32(left % 1_000_000))
                guard setsockopt(fd, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                    throw ConnectionEngineError.provisioningUnconfirmed
                }
                let count = operation()
                if count > 0 { return count }
                let code = errno
                if count < 0 && code == EINTR { continue }
                if lock.withLock({ cancelled }) { throw CancellationError() }
                if count < 0 && code == EWOULDBLOCK || ContinuousClock.now >= deadline {
                    throw CommandRunnerError.timeout
                }
                throw ConnectionEngineError.provisioningUnconfirmed
            }
        }
        func write(_ data: Data) throws {
            var offset = 0
            while offset < data.count {
                let count = try transfer(SO_SNDTIMEO) {
                    data.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: offset), data.count - offset, 0) }
                }
                offset += count
            }
        }
        func read(_ length: Int) throws -> Data {
            var data = Data(count: length)
            var offset = 0
            while offset < length {
                let count = try transfer(SO_RCVTIMEO) {
                    data.withUnsafeMutableBytes { recv(fd, $0.baseAddress!.advanced(by: offset), length - offset, 0) }
                }
                offset += count
            }
            return data
        }
        func request(_ service: String) throws {
            let data = Data(service.utf8)
            guard data.count <= 65535 else { throw V2Error.size }
            try write(Data(String(format: "%04x", data.count).utf8) + data)
            guard try read(4) == Data("OKAY".utf8) else { throw ConnectionEngineError.provisioningUnconfirmed }
        }
        try request("host:transport:" + serial)
        guard authorize(fd) else { throw ConnectionEngineError.insecureProvisioning }
        try request("shell,v2,raw:" + command)
        func packet(_ kind: UInt8, _ body: Data) throws {
            var length = UInt32(body.count).littleEndian
            try write(Data([kind]) + withUnsafeBytes(of: &length) { Data($0) } + body)
        }
        try packet(0, input)
        try packet(4, Data())
        var output = Data()
        var total = 0
        while true {
            let header = try read(5)
            let length = header.dropFirst().reversed().reduce(0) { ($0 << 8) | Int($1) }
            guard length <= 16_388, total <= 32_776 - length else { throw V2Error.size }
            total += length
            let body = try read(length)
            switch header[0] {
            case 1: output.append(body)
            case 2: break
            case 3:
                guard body.count == 1 else { throw V2Error.invalid }
                return CommandResult(
                    exitCode: Int32(body[0]), standardOutput: "", standardError: "", standardOutputBytes: output)
            default: throw V2Error.invalid
            }
        }
    }
}
