import Darwin
import Foundation

struct ADBDeviceTrackDecoder {
    private var buffer = Data()
    mutating func append(_ data: Data) throws -> [[AndroidDevice]] {
        buffer.append(data)
        var snapshots: [[AndroidDevice]] = []
        var consumed = 0
        while buffer.count - consumed >= 4 {
            let header = buffer[consumed..<(consumed + 4)]
            guard header.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                let text = String(data: header, encoding: .ascii), let count = Int(text, radix: 16)
            else { throw CommandRunnerError.oversizedOutput }
            guard buffer.count - consumed >= count + 4 else { break }
            guard let payload = String(data: buffer[(consumed + 4)..<(consumed + count + 4)], encoding: .utf8)
            else { throw CommandRunnerError.oversizedOutput }
            snapshots.append(ADBDeviceParser.parse(payload))
            consumed += count + 4
        }
        if consumed > 0 { buffer = buffer.subdata(in: consumed..<buffer.endIndex) }
        guard buffer.count <= 65_539 else { throw CommandRunnerError.oversizedOutput }
        return snapshots
    }
}

protocol ADBDeviceTrackingProcess: AnyObject, Sendable {
    var isRunning: Bool { get }
    func start(
        executableURL: URL, arguments: [String],
        receive: @escaping @Sendable (Data) -> Void,
        terminated: @escaping @Sendable () -> Void) throws
    func closeOutput()
    func terminate()
    func forceTerminate()
}

final class SystemADBDeviceTrackingProcess: ADBDeviceTrackingProcess, @unchecked Sendable {
    private let process = Process()
    private var reader: FileHandle?
    private var clientToken: UUID?
    private let lifetimeLock = NSLock()
    private var exited = false
    private let lifetime: ADBClientLifetime
    init(lifetime: ADBClientLifetime = .shared) { self.lifetime = lifetime }
    var isRunning: Bool { process.isRunning }
    func start(
        executableURL: URL, arguments: [String],
        receive: @escaping @Sendable (Data) -> Void,
        terminated: @escaping @Sendable () -> Void
    ) throws {
        let output = Pipe()
        reader = output.fileHandleForReading
        process.executableURL = executableURL
        process.environment = RelayIdentity.current.adbEnvironment(ProcessInfo.processInfo.environment)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        reader?.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let bytes = lifetimeLock.withLock { () -> Data? in
                guard reader === handle else { return nil }
                let bytes = handle.availableData
                if bytes.isEmpty { handle.readabilityHandler = nil }
                return bytes
            }
            if let bytes { receive(bytes) }
        }
        process.terminationHandler = { [self] child in
            let token = lifetimeLock.withLock {
                exited = true
                let value = clientToken
                clientToken = nil
                return value
            }
            lifetime.remove(token)
            child.terminationHandler = nil
            terminated()
        }
        defer { output.fileHandleForWriting.closeFile() }
        do { try process.run() } catch {
            process.terminationHandler = nil
            closeOutput()
            throw error
        }
        let token = lifetime.insert(process)
        let alreadyExited = lifetimeLock.withLock {
            if exited { return true }
            clientToken = token
            return false
        }
        if alreadyExited { lifetime.remove(token) }
    }
    func closeOutput() {
        let output = lifetimeLock.withLock {
            let old = reader
            reader = nil
            return old
        }
        output?.readabilityHandler = nil
        try? output?.close()
    }
    func terminate() { process.terminate() }
    func forceTerminate() { Darwin.kill(process.processIdentifier, SIGKILL) }
}

public final class ADBDeviceTracker: @unchecked Sendable {
    public typealias Updates = AsyncThrowingStream<[AndroidDevice], Error>
    public let updates: Updates
    private let continuation: Updates.Continuation
    private let queue = DispatchQueue(label: "local.androidrelay.devices")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let process: any ADBDeviceTrackingProcess
    private var decoder = ADBDeviceTrackDecoder()
    private var finished = false

    public convenience init(executableURL: URL) {
        self.init(
            executableURL: executableURL, process: SystemADBDeviceTrackingProcess(),
            prepare: { try await ADBServerStartupGate.prepareTracking(executableURL: $0) })
    }

    init(
        executableURL: URL, process: any ADBDeviceTrackingProcess,
        prepare: @escaping @Sendable (URL) async throws -> Void
    ) {
        self.process = process
        let pair = Updates.makeStream(bufferingPolicy: .bufferingNewest(1))
        updates = pair.stream
        continuation = pair.continuation
        queue.setSpecific(key: queueKey, value: true)
        continuation.onTermination = { [weak self] _ in self?.stop() }
        Task.detached(priority: .utility) { [weak self] in
            let prepared: Result<Void, Error>
            do {
                try await prepare(executableURL)
                prepared = .success(())
            } catch { prepared = .failure(error) }
            self?.queue.async { [weak self] in
                guard let self else { return }
                guard !self.finished else { return }
                do {
                    try prepared.get()
                    try self.process.start(
                        executableURL: executableURL, arguments: ["track-devices", "-l"],
                        receive: { [weak self] data in
                            guard let self else { return }
                            self.queue.async { self.receive(data) }
                        },
                        terminated: { [weak self] in
                            guard let self else { return }
                            self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                                self?.finish(CommandRunnerError.launchFailed("ADB device observer ended"))
                            }
                        })
                    RelayRuntimeMetrics.shared.record("process.devices.adb")
                } catch {
                    self.finish(LiveCommandRunner.launchFailure(error))
                }
            }
        }
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: queueKey) == true { finish(nil) } else { queue.sync { finish(nil) } }
    }

    deinit { stop() }

    private func receive(_ data: Data) {
        guard !finished else { return }
        guard !data.isEmpty else {
            finish(CommandRunnerError.launchFailed("ADB device observer ended"))
            return
        }
        do {
            for snapshot in try decoder.append(data) { continuation.yield(snapshot) }
        } catch { finish(error) }
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        process.closeOutput()
        if process.isRunning {
            process.terminate()
            if process.isRunning { process.forceTerminate() }
        }
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    }
}
