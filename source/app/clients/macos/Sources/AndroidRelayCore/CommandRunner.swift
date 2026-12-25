import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

public struct CommandResult: Equatable, Sendable {
    public let exitCode: Int32
    public let standardOutput: String
    public let standardError: String
    public let standardOutputBytes: Data

    public init(exitCode: Int32, standardOutput: String, standardError: String, standardOutputBytes: Data? = nil) {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.standardOutputBytes = standardOutputBytes ?? Data(standardOutput.utf8)
    }

    public var combinedOutput: String {
        [standardOutput, standardError]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum CommandRunnerError: LocalizedError, Sendable {
    case timeout
    case oversizedOutput
    case launchFailed(String)
    case commandFailed(executable: String, exitCode: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .timeout:
            L10n.render("응답 시간이 초과됐어요. 연결을 확인한 뒤 다시 시도해 주세요.")
        case .oversizedOutput:
            L10n.render("응답이 너무 커요. 조회 범위를 줄여 다시 시도해 주세요.")
        case .launchFailed(let message):
            L10n.render("프로세스를 시작하지 못했어요: \(message)")
        case .commandFailed(let executable, let exitCode, let message):
            L10n.render("\(executable) 실행 실패 (\(exitCode)): \(message)")
        }
    }
}

public protocol CommandRunning: Sendable {
    func provision(executableURL: URL, arguments: [String], standardInput: Data) async throws -> CommandResult
    var adbServiceDiscovery: (any ADBServiceDiscovering)? { get }
    var localProductTransport: (any LocalProductRequestTransport)? { get }
    func run(executableURL: URL, arguments: [String], standardInput: Data) async throws -> CommandResult
    func run(executableURL: URL, arguments: [String]) async throws -> CommandResult
    func run(
        executableURL: URL,
        arguments: [String],
        standardOutputURL: URL
    ) async throws -> CommandResult
}

extension CommandRunning {
    public func provision(executableURL: URL, arguments: [String], standardInput: Data) async throws -> CommandResult {
        throw ConnectionEngineError.insecureProvisioning
    }
    public var adbServiceDiscovery: (any ADBServiceDiscovering)? { nil }
    public var localProductTransport: (any LocalProductRequestTransport)? { nil }
    public func run(executableURL: URL, arguments: [String], standardInput: Data) async throws -> CommandResult {
        throw ConnectionEngineError.phoneUpdateRequired
    }
    public func run(
        executableURL: URL,
        arguments: [String],
        standardOutputURL: URL
    ) async throws -> CommandResult {
        let result = try await run(executableURL: executableURL, arguments: arguments)
        try Data(result.standardOutput.utf8).write(to: standardOutputURL, options: .atomic)
        return CommandResult(exitCode: result.exitCode, standardOutput: "", standardError: result.standardError)
    }
}

public struct LiveCommandRunner: CommandRunning {
    static func launchFailure(_ error: Error) -> Error {
        if error is ADBServerStartupGate.Failure || error is CancellationError { return error }
        return CommandRunnerError.launchFailed(error.localizedDescription)
    }
    public func provision(executableURL: URL, arguments: [String], standardInput: Data) async throws -> CommandResult {
        try await ADBProvisioningTransport.run(executable: executableURL, arguments: arguments, input: standardInput)
    }
    public var adbServiceDiscovery: (any ADBServiceDiscovering)? { SystemADBServiceDiscovery() }
    private let timeout: TimeInterval
    private let streamingTimeout: TimeInterval
    private let outputLimit: Int
    private let environment: [String: String]?

    public init(
        timeout: TimeInterval = 35,
        streamingTimeout: TimeInterval = 3_600,
        outputLimit: Int = 16 * 1_024 * 1_024,
        environment: [String: String]? = nil
    ) {
        self.timeout = Self.clamped(timeout, fallback: 35, maximum: 3_600)
        self.streamingTimeout = Self.clamped(streamingTimeout, fallback: 3_600, maximum: 86_400)
        self.outputLimit = max(1, outputLimit)
        self.environment = environment
    }

    public func run(executableURL: URL, arguments: [String]) async throws -> CommandResult {
        try await runProcess(executableURL, arguments, destination: nil, deadline: timeout)
    }

    public func run(executableURL: URL, arguments: [String], standardOutputURL: URL) async throws -> CommandResult {
        try await runProcess(executableURL, arguments, destination: standardOutputURL, deadline: streamingTimeout)
    }

    public func run(executableURL: URL, arguments: [String], standardInput: Data) async throws -> CommandResult {
        guard standardInput.count <= 16_388 else { throw CommandRunnerError.oversizedOutput }
        return try await runProcess(executableURL, arguments, destination: nil, deadline: timeout, input: standardInput)
    }

    private func runProcess(
        _ url: URL, _ arguments: [String], destination: URL?, deadline: TimeInterval, input: Data? = nil
    ) async throws -> CommandResult {
        let run = AsyncCommandRun(limit: outputLimit, environment: environment)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                run.start(
                    url: url, arguments: arguments, destination: destination, input: input, timeout: deadline,
                    continuation: continuation)
            }
        } onCancel: {
            run.cancel()
        }
    }

    private static func clamped(_ value: TimeInterval, fallback: TimeInterval, maximum: TimeInterval) -> TimeInterval {
        value.isFinite ? max(0.05, min(value, maximum)) : fallback
    }
}

private final class AsyncCommandRun: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.androidrelay.command")
    private let process = Process()
    private var clientToken: UUID?
    private let limit: Int
    private let environment: [String: String]?
    private var continuation: CheckedContinuation<CommandResult, Error>?
    private var output = Data(), errorOutput = Data()
    private var readers: [FileHandle] = []
    private var destination: FileHandle?
    private var inputWriter: FileHandle?
    private var inputPending = false
    private var inputFailure: Error?
    private var streamsRemaining = 0
    private var exited = false
    private var cancelled = false
    private var failure: Error?
    private var timer: DispatchWorkItem?
    private var preparation: Task<Void, Never>?
    init(limit: Int, environment: [String: String]?) {
        self.limit = limit
        self.environment = environment
    }

    func start(
        url: URL, arguments: [String], destination: URL?, input: Data?, timeout: TimeInterval,
        continuation: CheckedContinuation<CommandResult, Error>
    ) {
        queue.async {
            self.continuation = continuation
            guard !self.cancelled else {
                self.finish(throwing: CancellationError())
                return
            }
            let timer = DispatchWorkItem { [weak self] in self?.abort(CommandRunnerError.timeout) }
            self.timer = timer
            self.queue.asyncAfter(deadline: .now() + timeout, execute: timer)
            self.preparation = Task {
                let prepared: Result<Void, Error>
                do {
                    try await ADBServerStartupGate.prepare(executableURL: url, use: .client(arguments))
                    prepared = .success(())
                } catch { prepared = .failure(error) }
                self.queue.async {
                    guard self.continuation != nil, !self.cancelled else { return }
                    do {
                        try prepared.get()
                        self.process.executableURL = url
                        self.process.arguments = arguments
                        let inputPipe = input == nil ? nil : Pipe()
                        self.inputWriter = inputPipe?.fileHandleForWriting
                        self.process.standardInput = inputPipe as Any? ?? FileHandle.nullDevice
                        #if canImport(Darwin)
                            if let inputPipe {
                                _ = fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                            }
                        #endif
                        defer {
                            try? inputPipe?.fileHandleForReading.close()
                            if input == nil { try? inputPipe?.fileHandleForWriting.close() }
                        }
                        if let destination {
                            if !FileManager.default.fileExists(atPath: destination.path) {
                                guard
                                    FileManager.default.createFile(
                                        atPath: destination.path, contents: nil,
                                        attributes: [.posixPermissions: 0o600])
                                else { throw CocoaError(.fileWriteUnknown) }
                            }
                            let attributes = try destination.resourceValues(forKeys: [
                                .isSymbolicLinkKey, .isRegularFileKey,
                            ])
                            guard attributes.isSymbolicLink != true, attributes.isRegularFile == true else {
                                throw CocoaError(.fileWriteInvalidFileName)
                            }
                            let handle = try FileHandle(forWritingTo: destination)
                            try handle.truncate(atOffset: 0)
                            self.destination = handle
                            self.process.standardOutput = handle
                        } else {
                            self.process.standardOutput = self.pipe(isError: false)
                        }
                        self.process.standardError = self.pipe(isError: true)
                        self.process.terminationHandler = { [weak self] _ in
                            guard let self else { return }
                            self.queue.async {
                                self.exited = true
                                self.completeIfDrained()
                            }
                        }
                        if let environment = self.environment {
                            self.process.environment = environment
                        } else if url.lastPathComponent == "adb" {
                            self.process.environment = RelayIdentity.current.adbEnvironment(
                                ProcessInfo.processInfo.environment)
                        }
                        try self.process.run()
                        if url.lastPathComponent == "adb" {
                            self.clientToken = ADBClientLifetime.shared.insert(self.process)
                        }
                        if let inputPipe, let input {
                            try? inputPipe.fileHandleForReading.close()
                            let handle = inputPipe.fileHandleForWriting
                            self.inputWriter = nil
                            self.inputPending = true
                            DispatchQueue.global(qos: .utility).async {
                                var writeFailure: Error?
                                do {
                                    try handle.write(contentsOf: input)
                                    try handle.close()
                                } catch {
                                    writeFailure = error
                                    try? handle.close()
                                }
                                let failure = writeFailure
                                self.queue.async {
                                    self.inputPending = false
                                    self.inputFailure = failure
                                    self.completeIfDrained()
                                }
                            }
                        }
                        RelayRuntimeMetrics.shared.record(
                            url.lastPathComponent == "adb" ? "process.command.adb" : "process.command.other")
                        (self.process.standardOutput as? Pipe)?.fileHandleForWriting.closeFile()
                        (self.process.standardError as? Pipe)?.fileHandleForWriting.closeFile()
                    } catch {
                        let failure = LiveCommandRunner.launchFailure(error)
                        if self.process.isRunning { self.abort(failure) } else { self.finish(throwing: failure) }
                    }
                }
            }
        }
    }

    private func pipe(isError: Bool) -> Pipe {
        let pipe = Pipe()
        streamsRemaining += 1
        readers.append(pipe.fileHandleForReading)
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            guard let self else { return }
            self.queue.async {
                guard self.continuation != nil else { return }
                if bytes.isEmpty {
                    self.streamsRemaining -= 1
                    self.completeIfDrained()
                } else if self.output.count + self.errorOutput.count + bytes.count > self.limit {
                    self.abort(CommandRunnerError.oversizedOutput)
                } else if isError {
                    self.errorOutput.append(bytes)
                } else {
                    self.output.append(bytes)
                }
            }
        }
        return pipe
    }

    func cancel() {
        queue.async {
            self.cancelled = true
            self.abort(CancellationError())
        }
    }
    private func abort(_ error: Error) {
        if failure == nil { failure = error }
        preparation?.cancel()
        preparation = nil
        if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) } else { exited = true }
        if exited { completeIfDrained() }
    }
    private func completeIfDrained() {
        guard exited, (streamsRemaining == 0 && !inputPending) || failure != nil else { return }
        finish(throwing: failure ?? (inputFailure != nil && process.terminationStatus == 0 ? inputFailure : nil))
    }
    private func finish(throwing error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        ADBClientLifetime.shared.remove(clientToken)
        clientToken = nil
        timer?.cancel()
        timer = nil
        process.terminationHandler = nil
        readers.forEach {
            $0.readabilityHandler = nil
            try? $0.close()
        }
        readers.removeAll()
        try? destination?.close()
        destination = nil
        try? inputWriter?.close()
        inputWriter = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(
                returning: CommandResult(
                    exitCode: process.terminationStatus,
                    standardOutput: String(decoding: output, as: UTF8.self),
                    standardError: String(decoding: errorOutput, as: UTF8.self), standardOutputBytes: output))
        }
    }
}
