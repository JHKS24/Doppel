import AndroidRelayCore
import Darwin
import Foundation

@MainActor final class LocalGuardProcessSession {
    enum Proof: String {
        case visible, physical, hidden
        fileprivate var command: String {
            switch self {
            case .visible: "PROBE_OK\n"
            case .physical: "PHYSICAL_OK\n"
            case .hidden: "CAPTURE_OK\n"
            }
        }
    }
    enum Failure: Sendable { case helperError, heartbeatLost, unavailable, stopTimedOut }
    enum Event: Sendable { case reply(ScreenGuardReply), released(ScreenGuardReply), failure(Failure) }
    private enum State { case idle, running, stopping, closed }
    private let process = Process()
    private let stopGrace: Duration
    private let hardStopTimeout: Duration
    private var state: State = .idle
    private var output: FileHandle?
    private var input: MirrorCommandWriter?
    private var decoder = ScreenGuardLines()
    private var reader: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var exitTask: Task<Void, Never>?
    private var pulses: GuardPulseDriver?
    private var confirmedRelease = false
    private var releaseReply: ScreenGuardReply?
    private var releaseWaiter: CheckedContinuation<ScreenGuardReply?, Never>?
    private var event: (@MainActor (Event) -> Void)?
    var isRunning: Bool { process.isRunning }
    init(
        executableURL: URL, arguments: [String], stopGrace: Duration = MirrorTiming.helperStopGrace,
        hardStopTimeout: Duration = MirrorTiming.helperStopGrace + MirrorTiming.closeReceiptDrain,
        event: @escaping @MainActor (Event) -> Void
    ) {
        precondition(stopGrace > .zero && hardStopTimeout > stopGrace)
        self.stopGrace = stopGrace
        self.hardStopTimeout = hardStopTimeout
        self.event = event
        process.executableURL = executableURL
        process.arguments = arguments
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
    }
    func start() async throws {
        guard state == .idle else { throw ScreenGuardError.unavailable }
        let incoming = Pipe()
        let outgoing = Pipe()
        process.standardInput = incoming
        process.standardOutput = outgoing
        process.standardError = FileHandle.nullDevice
        output = outgoing.fileHandleForReading
        let stream = AsyncStream<Data>(bufferingPolicy: .bufferingOldest(32)) { continuation in
            outgoing.fileHandleForReading.readabilityHandler = { [weak self] handle in
                do {
                    let bytes = try ScreenGuardPipe.readChunk(from: handle)
                    if case .dropped = continuation.yield(bytes) {
                        handle.readabilityHandler = nil
                        continuation.finish()
                        Task { @MainActor in self?.fail(.helperError) }
                    } else if bytes.isEmpty {
                        handle.readabilityHandler = nil
                        continuation.finish()
                    }
                } catch {
                    handle.readabilityHandler = nil
                    continuation.finish()
                    Task { @MainActor in self?.fail(.helperError) }
                }
            }
        }
        reader = Task { [weak self] in
            for await bytes in stream {
                guard !Task.isCancelled else { return }
                self?.receive(bytes)
            }
        }
        process.terminationHandler = { [weak self] _ in Task { @MainActor in self?.childExited() } }
        state = .running
        input = MirrorCommandWriter(incoming.fileHandleForWriting) { [weak self] _ in
            Task { @MainActor in self?.fail(.heartbeatLost) }
        }
        do {
            let process = process
            try await BackgroundWork.run { try process.run() }
            guard state == .running else { throw CancellationError() }
            incoming.fileHandleForReading.closeFile()
            outgoing.fileHandleForWriting.closeFile()
            RelayRuntimeMetrics.shared.record("process.guard.adb")
        } catch {
            incoming.fileHandleForReading.closeFile()
            outgoing.fileHandleForWriting.closeFile()
            if state == .stopping, process.isRunning { throw error }
            if process.isRunning {
                process.terminate()
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            cleanup()
            throw error
        }
    }
    func send(_ proof: Proof) throws {
        guard state == .running, let input else { throw ScreenGuardError.unavailable }
        try input.submit(Data(proof.command.utf8))
    }
    func beginPulses(delayed: @escaping @Sendable () -> Void) throws {
        guard state == .running, let input else { throw ScreenGuardError.unavailable }
        pulses?.stop()
        pulses = GuardPulseDriver(
            input: input,
            failed: { [weak self] in
                Task { @MainActor in
                    guard let self, self.state == .running else { return }
                    self.fail(.heartbeatLost)
                }
            }, delayed: delayed)
    }
    func requestStop() {
        guard state == .running else { return }
        state = .stopping
        pausePulses()
        if let input { do { try input.finish(with: Data("STOP\n".utf8)) } catch { input.close() } }
        input = nil
        let deadline = ContinuousClock.now + hardStopTimeout
        stopTask = Task { [self] in
            do {
                try await Task.sleep(for: stopGrace)
                if releaseWaiter == nil, process.isRunning { process.terminate() }
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch { return }
            guard state != .closed else { return }
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            if !confirmedRelease { event?(.failure(.stopTimedOut)) }
            cleanup()
        }
    }
    func retire() {
        event = nil
        requestStop()
        if state == .idle { cleanup() }
    }
    func stopAndWaitForRelease() async -> ScreenGuardReply? {
        event = nil
        if confirmedRelease || state == .closed { return releaseReply }
        return await withCheckedContinuation { continuation in
            releaseWaiter = continuation
            requestStop()
            if state == .idle { cleanup() }
        }
    }
    func pausePulses() {
        pulses?.stop()
        pulses = nil
    }
    private func receive(_ bytes: Data) {
        guard state == .running || state == .stopping else { return }
        if bytes.isEmpty {
            releaseWaiter?.resume(returning: releaseReply)
            releaseWaiter = nil
            if !confirmedRelease { fail(.unavailable) }
            if !process.isRunning { cleanup() }
            return
        }
        do {
            for reply in try decoder.append(bytes) {
                guard state == .running || state == .stopping else { return }
                if reply.phase == "released" {
                    guard !confirmedRelease else { continue }
                    confirmedRelease = true
                    releaseReply = reply
                    releaseWaiter?.resume(returning: reply)
                    releaseWaiter = nil
                    event?(.released(reply))
                    requestStop()
                } else if state == .running {
                    event?(.reply(reply))
                }
            }
        } catch { fail(.helperError) }
    }
    private func fail(_ failure: Failure) {
        guard state == .running || state == .stopping else { return }
        event?(.failure(failure))
        retire()
    }
    private func childExited() {
        guard state != .closed else { return }
        exitTask = Task { [weak self] in
            do { try await Task.sleep(for: MirrorTiming.closeReceiptDrain) } catch { return }
            guard let self, state != .closed else { return }
            if !confirmedRelease { fail(.unavailable) }
            cleanup()
        }
    }
    private func cleanup() {
        releaseWaiter?.resume(returning: releaseReply)
        releaseWaiter = nil
        state = .closed
        event = nil
        reader?.cancel()
        reader = nil
        exitTask?.cancel()
        exitTask = nil
        stopTask?.cancel()
        stopTask = nil
        pulses?.stop()
        pulses = nil
        output?.readabilityHandler = nil
        try? output?.close()
        output = nil
        input?.close()
        input = nil
        decoder = ScreenGuardLines()
        process.terminationHandler = nil
    }
    deinit {
        output?.readabilityHandler = nil
        try? output?.close()
        input?.close()
        process.terminationHandler = nil
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }
}
