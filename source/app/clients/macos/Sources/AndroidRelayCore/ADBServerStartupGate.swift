import CryptoKit
import Darwin
import Foundation
import os

public enum ADBServerStartupGate {
    private final class HelperExecutionLease: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptor: Int32?
        init(_ descriptor: Int32) { self.descriptor = descriptor }
        func release() {
            let descriptor = lock.withLock { () -> Int32? in
                let value = self.descriptor
                self.descriptor = nil
                return value
            }
            if let descriptor {
                _ = flock(descriptor, LOCK_UN)
                close(descriptor)
            }
        }
        deinit { release() }
    }

    public static func trustIdentity() -> String? {
        guard Bundle.main.bundleIdentifier == RelayIdentity.current.bundleIdentifier else { return nil }
        let key =
            RelayIdentity.current.isClone
            ? RelayIdentity.current.adbDirectory.appendingPathComponent(".android/adbkey")
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".android/adbkey")
        return ADBServerOwnership.trustIdentity(key: key)
    }
    public static func helperExecutionIdentity(executableURL: URL) -> String? {
        let environment = ProcessInfo.processInfo.environment
        guard executableURL.lastPathComponent == "adb", isNativeExecutable(executableURL),
            let port = localPort(environment), port == RelayIdentity.current.adbPort,
            let key = usesForeignServer ? "foreign" : trustIdentity(), (try? reuseServer(port: port)) != nil,
            let server = ADBServerOwnership.listenerOwner(port: port)
        else { return nil }
        let fields = [
            "doppel-helper-adb-server-v1", String(port), String(server.pid),
            String(server.started), server.executable, executableURL.standardizedFileURL.path, key,
        ]
        return SHA256.hash(data: Data(fields.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    public enum Failure: Error, Equatable {
        case serverConflict(version: Int?, unverifiedTool: Bool = false), existingKeyMissing, verificationTimeout
    }
    static func validateServerVersion(_ version: Int?) throws {
        guard version == 41 else { throw Failure.serverConflict(version: version) }
    }
    static func reuseServer(port: UInt16, deadline: ContinuousClock.Instant? = nil) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.serverConflict(version: nil) }
        defer { close(fd) }
        func remaining() -> Int32 {
            guard let deadline else { return 500 }
            return Int32(max(0, min(500, (ContinuousClock.now.duration(to: deadline) / .milliseconds(1)).rounded(.up))))
        }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        guard connectLoopback(fd, port: port, timeout: remaining()) else {
            throw Failure.serverConflict(version: nil)
        }
        let query = Array("000chost:version".utf8)
        guard query.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == query.count else {
            throw Failure.serverConflict(version: nil)
        }
        var data = [UInt8](repeating: 0, count: 12)
        var offset = 0
        var readable = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while offset < data.count {
            let wait = remaining()
            guard wait > 0, poll(&readable, 1, wait) > 0 else { throw Failure.serverConflict(version: nil) }
            let length = data.count - offset
            let count = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress!.advanced(by: offset), length, 0) }
            guard count > 0 else { throw Failure.serverConflict(version: nil) }
            offset += count
        }
        guard String(decoding: data.prefix(8), as: UTF8.self) == "OKAY0004" else {
            throw Failure.serverConflict(version: nil)
        }
        try validateServerVersion(Int(String(decoding: data.suffix(4), as: UTF8.self), radix: 16))
    }
    public static func passiveStatus(until deadline: ContinuousClock.Instant) -> Bool {
        guard let port = localPort(ProcessInfo.processInfo.environment) else { return false }
        return (try? reuseServer(port: port, deadline: deadline)) != nil
    }
    private static let shared = OSAllocatedUnfairLock(initialState: false)
    public static var usesForeignServer: Bool { shared.withLock { $0 } }
    enum Use {
        case ordinary, wireless, exclusive, restart
        static func client(_ arguments: [String]) -> Self {
            let operation = arguments.dropFirst(arguments.first == "-s" ? 2 : 0).first
            switch operation {
            case "connect", "disconnect", "pair", "tcpip": return .wireless
            case "start-server", "kill-server": return .exclusive
            default: return .ordinary
            }
        }
        func allow(owned: Bool) throws {
            if owned { return }
            switch self {
            case .ordinary: return
            case .wireless: throw CancellationError()
            case .exclusive, .restart: throw Failure.serverConflict(version: 41)
            }
        }
    }
    public static func restartOwned(executableURL: URL) async throws {
        try await prepare(executableURL: executableURL, use: .restart)
    }
    public static func prepare(executableURL: URL, engineURL: URL? = nil) async throws {
        try await prepare(executableURL: executableURL, engineURL: engineURL, use: .ordinary)
    }

    public static func acquireHelperExecutionLease(executableURL: URL) async throws
        -> @Sendable () -> Void
    {
        let environment = ProcessInfo.processInfo.environment
        guard executableURL.lastPathComponent == "adb", isNativeExecutable(executableURL),
            let port = localPort(environment)
        else {
            throw Failure.serverConflict(version: nil)
        }
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.storageName, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let descriptor: Int32 = try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(
                    with: Result {
                        try acquireLock(directory.appendingPathComponent("adb-start-\(port).lock"))
                    })
            }
        }
        let lease = HelperExecutionLease(descriptor)
        return { lease.release() }
    }
    static func prepare(executableURL: URL, engineURL: URL? = nil, use: Use) async throws {
        if let engineURL, !isNativeExecutable(engineURL) { return }
        guard executableURL.lastPathComponent == "adb", isNativeExecutable(executableURL),
            let port = localPort(ProcessInfo.processInfo.environment)
        else {
            if use == .restart || use == .exclusive { throw Failure.serverConflict(version: nil) }
            return
        }
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.storageName, isDirectory: true)
        let handoffMarker = directory.appendingPathComponent("adb-legacy-handoff-5037.json")
        let ownershipReceipt = directory.appendingPathComponent("adb-server-\(port)-owner.json")
        let environment = startupEnvironment(ProcessInfo.processInfo.environment)
        let ownsServer = { () async throws -> Bool in
            guard RelayIdentity.current.isClone else { return true }
            let owned = try await ADBServerOwnership.owns(
                ownershipReceipt, port: port, environment: environment, executable: executableURL)
            shared.withLock { $0 = !owned }
            try use.allow(owned: owned)
            return owned
        }
        let currentExecutable = {
            !RelayIdentity.current.isClone
                || ADBServerOwnership.isCurrentExecutable(
                    ownershipReceipt, executable: executableURL)
        }
        if use != .restart {
            do {
                if try await reuseRunningServer(
                    executableURL: executableURL, bundleURL: Bundle.main.bundleURL,
                    identity: .current, port: port, validate: { try reuseServer(port: port) },
                    needsInspection: { owned in
                        ADBServerHandoff.needsStartupInspection(
                            port: port, marker: handoffMarker,
                            ownsServer: owned, currentExecutable: !owned || currentExecutable())
                    },
                    ownsServer: ownsServer)
                {
                    return
                }
            } catch Failure.serverConflict where !listening(port: port) {}
        }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let descriptor: Int32 = try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(
                    with: Result { try acquireLock(directory.appendingPathComponent("adb-start-\(port).lock")) })
            }
        }
        defer {
            _ = flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        try Task.checkCancellation()
        try prepareServerHome(identity: .current, directory: RelayIdentity.current.adbDirectory)
        if RelayIdentity.current.isClone, port == 5037,
            executableURL.path.hasPrefix(Bundle.main.bundleURL.path + "/Contents/")
        {
            try? await ADBServerHandoff.launchCleanup.run {
                try await ADBServerHandoff.cleanStaleClients(port: port, bundle: Bundle.main.bundleURL)
            }
            try Task.checkCancellation()
        }
        if use == .restart {
            try await stopForRestart(
                isListening: listening(port: port), ownsServer: ownsServer,
                owner: {
                    guard let data = try? Data(contentsOf: ownershipReceipt),
                        let receipt = try? JSONDecoder().decode(ADBServerOwnership.Receipt.self, from: data),
                        let owner = ADBServerHandoff.owner(receipt.owner.pid), owner.started == receipt.owner.started
                    else { return nil }
                    return owner
                }, stop: ADBServerHandoff.stop)
        }
        if listening(port: port) {
            try reuseServer(port: port)
            if try await reuseAfterInspection(
                ownsServer: ownsServer, currentExecutable: currentExecutable,
                retire: {
                    guard RelayIdentity.current.isClone, port == 5037,
                        executableURL.path.hasPrefix(Bundle.main.bundleURL.path + "/Contents/")
                    else { return false }
                    return try await ADBServerHandoff.retireIfUnclaimed(
                        marker: handoffMarker,
                        inspect: {
                            try await ADBServerHandoff.inspect(
                                port: port, bundle: Bundle.main.bundleURL, executable: executableURL)
                        },
                        stop: ADBServerHandoff.stop)
                })
            {
                return
            }
            if listening(port: port) {
                try reuseServer(port: port)
                _ = try await ownsServer()
                return
            }
        }
        let startedAfter = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        let process = Process()
        process.executableURL = executableURL
        process.arguments =
            RelayIdentity.current.isClone
            ? RelayIdentity.current.adbStartArguments : ["-P", String(port), "start-server"]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let timeout = DispatchWorkItem {
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        }
        defer {
            timeout.cancel()
            process.terminationHandler = nil
        }
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try Task.checkCancellation()
                    try process.run()
                    RelayRuntimeMetrics.shared.record("process.adb.startServer")
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8, execute: timeout)
                    if Task.isCancelled, process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
                } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        }
        try await reconcileStartup(
            status: status, isListening: { listening(port: port) },
            validate: { try reuseServer(port: port) }
        ) {
            if RelayIdentity.current.isClone {
                try await ADBServerOwnership.record(
                    ownershipReceipt, port: port, executable: executableURL,
                    startedAfter: startedAfter, environment: environment)
                shared.withLock { $0 = false }
            }
        }
    }
    static func reconcileStartup(
        status: Int32, isListening: @Sendable () -> Bool,
        validate: @Sendable () throws -> Void, record: @escaping @Sendable () async throws -> Void
    ) async throws {
        if isListening() {
            try validate()
            try await Task.detached { try await record() }.value
        }
        try Task.checkCancellation()
        guard status == 0, isListening() else { throw ProductError.notConnected }
    }
    static func prepareServerHome(identity: RelayIdentity, directory: URL) throws {
        guard identity.isClone else { return }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }
    static func stopForRestart(
        isListening: Bool, ownsServer: () async throws -> Bool,
        owner: () -> ADBServerHandoff.Owner?,
        stop: (ADBServerHandoff.Owner) async throws -> Void
    ) async throws {
        guard isListening else { return }
        guard try await ownsServer(), let owner = owner() else { throw Failure.serverConflict(version: 41) }
        try await stop(owner)
    }
    static func reuseAfterInspection(
        ownsServer: () async throws -> Bool, currentExecutable: () -> Bool,
        retire: () async throws -> Bool
    ) async throws -> Bool {
        guard try await ownsServer(), !currentExecutable() else { return true }
        if try await retire() { return false }
        _ = try await ownsServer()
        return true
    }
    static func reuseRunningServer(
        executableURL: URL, bundleURL: URL, identity: RelayIdentity, port: UInt16,
        validate: () throws -> Void, needsInspection: (Bool) -> Bool,
        ownsServer: () async throws -> Bool = { true }
    ) async throws -> Bool {
        try validate()
        let owned = identity.isClone ? try await ownsServer() : true
        if !owned { return true }
        if identity.isClone && port == 5037
            && executableURL.path.hasPrefix(bundleURL.path + "/Contents/") && needsInspection(owned)
        {
            return false
        }
        return true
    }
    static func prepareTracking(
        executableURL: URL, startup: (URL) async throws -> Void = { try await prepare(executableURL: $0) }
    ) async throws {
        try await startup(executableURL)
    }
    static func waitForPreparation(timeout: TimeInterval, prepare: @escaping @Sendable () async throws -> Void) throws {
        let completed = DispatchSemaphore(value: 0)
        let result = StartupResult()
        let operation = Task.detached {
            do {
                try await prepare()
                result.store(.success(()))
            } catch { result.store(.failure(error)) }
            completed.signal()
        }
        guard completed.wait(timeout: .now() + timeout) == .success else {
            operation.cancel()
            throw CommandRunnerError.timeout
        }
        try result.load().get()
    }
    private final class StartupResult: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Result<Void, Error> = .success(())
        func store(_ next: Result<Void, Error>) { lock.withLock { value = next } }
        func load() -> Result<Void, Error> { lock.withLock { value } }
    }
    static func startupEnvironment(_ inherited: [String: String]) -> [String: String] {
        var environment = RelayIdentity.current.adbEnvironment(inherited)
        if RelayIdentity.current.isClone {
            environment.removeValue(forKey: "ANDROID_ADB_SERVER_ADDRESS")
        }
        if environment["ADB_TCP_KEEPALIVE_INTERVAL"] == nil {
            environment["ADB_TCP_KEEPALIVE_INTERVAL"] = "60"
        }
        if environment["ADB_LIBUSB"] == nil {
            environment["ADB_LIBUSB"] = "1"
        }
        return environment
    }
    static func ensureServer(
        lockURL: URL, lockTimeout: TimeInterval = 8, isRunning: () -> Bool, start: () throws -> Void
    ) throws {
        if isRunning() { return }
        let descriptor = try acquireLock(lockURL, timeout: lockTimeout)
        defer {
            _ = flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        guard !isRunning() else { return }
        try start()
        guard isRunning() else { throw ProductError.notConnected }
    }
    private static func acquireLock(_ lockURL: URL, timeout: TimeInterval = 8) throws -> Int32 {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ProductError.notConnected }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw ProductError.notConnected
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let failure = errno
            guard failure == EINTR || failure == EWOULDBLOCK else {
                close(descriptor)
                throw ProductError.notConnected
            }
            guard ContinuousClock.now < deadline else {
                close(descriptor)
                throw CommandRunnerError.timeout
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return descriptor
    }
    static func localPort(_ environment: [String: String]) -> UInt16? {
        if RelayIdentity.current.isClone { return RelayIdentity.current.adbPort }
        if let socket = environment["ADB_SERVER_SOCKET"] {
            let parts = socket.split(separator: ":")
            guard parts.first == "tcp" else { return nil }
            if parts.count == 2 { return UInt16(parts[1]) }
            guard parts.count == 3, ["localhost", "127.0.0.1"].contains(String(parts[1])) else { return nil }
            return UInt16(parts[2])
        }
        return environment["ANDROID_ADB_SERVER_PORT"].flatMap(UInt16.init) ?? 5037
    }
    private static func isNativeExecutable(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 4) else { return false }
        return [
            Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xca, 0xfe, 0xba, 0xbe]),
            Data([0xca, 0xfe, 0xba, 0xbf]),
        ].contains(bytes)
    }
    private static func listening(port: UInt16) -> Bool {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return false }
        defer { close(socketFD) }
        return connectLoopback(socketFD, port: port, timeout: 100)
    }
    private static func connectLoopback(_ socketFD: Int32, port: UInt16, timeout: Int32) -> Bool {
        guard fcntl(socketFD, F_SETFL, O_NONBLOCK) == 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var descriptor = pollfd(fd: socketFD, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, timeout) > 0 else { return false }
        var error: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(socketFD, SOL_SOCKET, SO_ERROR, &error, &size) == 0 && error == 0
    }
}
