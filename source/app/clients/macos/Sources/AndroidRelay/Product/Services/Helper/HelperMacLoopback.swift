import Darwin
import Foundation

enum HelperSignInFailure: String, Error, Sendable {
    case cancelled, denied, timedOut, stateMismatch, invalidGrant, invalidClient, idTokenInvalid, offline,
        serverUnavailable, storeError
}
enum HelperSignInPhase: Equatable, Sendable {
    case idle, waiting(expiresAt: Int64), finishing, failed(HelperSignInFailure)
}
enum HelperSignOutResult: String, Sendable { case revoked, unconfirmed }

final class HelperMacLoopback: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var closed = false
    let redirectURI: String
    let expiresAt: Int64
    private let now: @Sendable () -> Int64
    init(now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) throws {
        self.now = now
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw HelperSignInFailure.serverUnavailable }
        fd = socket
        var noSig: Int32 = 1
        _ = setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &noSig, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        guard "127.0.0.1".withCString({ inet_pton(AF_INET, $0, &address.sin_addr) }) == 1 else {
            Darwin.close(socket)
            throw HelperSignInFailure.serverUnavailable
        }
        let bound = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(socket, 1) == 0 else {
            Darwin.close(socket)
            throw HelperSignInFailure.serverUnavailable
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(socket, $0, &length) }
        }
        guard named == 0 else {
            Darwin.close(socket)
            throw HelperSignInFailure.serverUnavailable
        }
        redirectURI = "http://127.0.0.1:\(UInt16(bigEndian:address.sin_port))/auth/callback"
        expiresAt = now() + 300_000
    }
    func cancel() {
        lock.withLock {
            if !closed {
                closed = true
                Darwin.close(fd)
            }
        }
    }
    private var isClosed: Bool { lock.withLock { closed } }
    func awaitCallback(state: String) async throws -> [String: String] {
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) { try self.wait(state: state) }.value
        } onCancel: {
            self.cancel()
        }
    }
    private func wait(state: String) throws -> [String: String] {
        defer { cancel() }
        while !isClosed && now() < expiresAt {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, 500)
            if ready == 0 { continue }
            if ready < 0 { throw isClosed ? HelperSignInFailure.cancelled : HelperSignInFailure.serverUnavailable }
            var address = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let peer = withUnsafeMutablePointer(to: &address) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &size) }
            }
            guard peer >= 0 else { continue }
            defer { Darwin.close(peer) }
            guard address.sin_addr.s_addr == Darwin.inet_addr("127.0.0.1") else { continue }
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            _ = setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while data.count < 8192 && !data.contains(10) {
                let received = Darwin.recv(peer, &buffer, buffer.count, 0)
                if received <= 0 { break }
                data.append(contentsOf: buffer.prefix(received))
            }
            let line = String(data: data, encoding: .utf8)?.components(separatedBy: "\r\n").first ?? ""
            let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[0] == "GET", let url = URLComponents(string: "http://127.0.0.1" + parts[1]),
                url.path == "/auth/callback", url.fragment == nil
            else {
                respond(peer, status: "404 Not Found", message: "Not found")
                continue
            }
            let values = Dictionary(
                url.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { first, _ in first })
            guard values["state"] == state else {
                respond(
                    peer, status: "400 Bad Request",
                    message: "로그인을 마치지 못했어요. Doppel에서 다시 해 주세요.<br>Sign-in did not finish. Try again in Doppel.")
                throw HelperSignInFailure.stateMismatch
            }
            respond(peer, status: "200 OK", message: "Doppel로 돌아가세요.<br>Return to Doppel.")
            return values
        }
        throw isClosed ? HelperSignInFailure.cancelled : HelperSignInFailure.timedOut
    }
    private func respond(_ peer: Int32, status: String, message: String) {
        let body = "<!doctype html><meta charset=\"utf-8\"><p>\(message)</p>"
        let reply =
            "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Security-Policy: default-src 'none'\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
            + body
        let bytes = Array(reply.utf8)
        bytes.withUnsafeBytes { raw in _ = Darwin.send(peer, raw.baseAddress, raw.count, 0) }
    }
}
