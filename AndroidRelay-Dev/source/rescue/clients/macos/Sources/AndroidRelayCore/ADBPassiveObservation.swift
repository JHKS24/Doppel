import Foundation
import Network

public struct ADBPassiveObservation: Sendable, Equatable {
    public let ready: Bool?
    public let ownership: String?
    public init(ready: Bool?, ownership: String?) {
        self.ready = ready
        self.ownership = ownership
    }
}

extension ADBServerStartupGate {
    public static func passiveObservation(executableURL: URL?) async throws -> ADBPassiveObservation {
        let environment = ProcessInfo.processInfo.environment
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(RelayIdentity.current.storageName, isDirectory: true)
        return try await passiveObservation(
            executableURL: executableURL, environment: environment, directory: directory,
            version: { port in
                let reader = ADBPassiveVersionRead(port: port)
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { reader.start($0) }
                } onCancel: {
                    reader.cancel()
                }
            },
            ownership: { file, port, settings, executable in
                ADBServerOwnership.cachedProbeOwnership(file, port: port, environment: settings, executable: executable)
            })
    }

    static func passiveObservation(
        executableURL: URL?, environment: [String: String], directory: URL,
        version: (UInt16) async throws -> Bool,
        ownership: (URL, UInt16, [String: String], URL) -> Bool?
    ) async throws -> ADBPassiveObservation {
        try Task.checkCancellation()
        guard let port = localPort(environment), port > 0 else { return .init(ready: nil, ownership: nil) }
        let ready = try await version(port)
        try Task.checkCancellation()
        guard let executableURL else { return .init(ready: ready, ownership: nil) }
        let file = directory.appendingPathComponent("adb-server-\(port)-owner.json")
        let owned = ownership(file, port, startupEnvironment(environment), executableURL)
        return .init(ready: ready, ownership: owned.map { $0 ? "owned" : "unverified" })
    }
}

final class ADBPassiveVersionRead: @unchecked Sendable {
    private let lock = NSLock(), connection: NWConnection
    private let queue = DispatchQueue(label: "local.androidrelay.helper-probe.adb")
    private var continuation: CheckedContinuation<Bool, Error>?
    private var timer: DispatchWorkItem?
    private var finished = false
    private var querySent = false
    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }
    func start(_ value: CheckedContinuation<Bool, Error>) {
        let started = lock.withLock { () -> Bool in
            guard !finished else { return false }
            continuation = value
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready: self.readVersion()
                case .failed, .waiting(.posix(.ECONNREFUSED)): self.finish(.success(false))
                case .cancelled: self.finish(.failure(CancellationError()))
                default: break
                }
            }
            let timeout = DispatchWorkItem { [weak self] in self?.finish(.success(false)) }
            timer = timeout
            queue.asyncAfter(deadline: .now() + 10, execute: timeout)
            connection.start(queue: queue)
            return true
        }
        if !started { value.resume(throwing: CancellationError()) }
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func readVersion() {
        guard
            lock.withLock({
                if finished || querySent { return false }
                querySent = true
                return true
            })
        else { return }
        connection.send(
            content: Data("000chost:version".utf8),
            completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                guard error == nil else {
                    self.finish(.success(false))
                    return
                }
                self.connection.receive(minimumIncompleteLength: 12, maximumLength: 12) {
                    [weak self] bytes, _, _, error in
                    guard let self else { return }
                    guard error == nil, let bytes, bytes.count == 12,
                        String(decoding: bytes.prefix(8), as: UTF8.self) == "OKAY0004",
                        Int(String(decoding: bytes.suffix(4), as: UTF8.self), radix: 16) == 41
                    else {
                        self.finish(.success(false))
                        return
                    }
                    self.finish(.success(true))
                }
            })
    }
    private func finish(_ result: Result<Bool, Error>) {
        let completion = lock.withLock { () -> (Bool, CheckedContinuation<Bool, Error>?) in
            guard !finished else { return (false, nil) }
            finished = true
            timer?.cancel()
            timer = nil
            defer { continuation = nil }
            return (true, continuation)
        }
        guard completion.0 else { return }
        connection.cancel()
        completion.1?.resume(with: result)
    }
}
