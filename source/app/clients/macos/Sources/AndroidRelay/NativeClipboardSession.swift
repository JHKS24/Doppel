import AndroidRelayCore
import Foundation

@MainActor final class NativeClipboardSession {
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var ready: CheckedContinuation<Void, Error>?
    private var timer: Task<Void, Never>?
    private var stopped = false
    private let onFailure: @MainActor () -> Void
    var isRunning: Bool { !stopped && process?.isRunning == true }
    init(onFailure: @escaping @MainActor () -> Void) { self.onFailure = onFailure }

    static func startPhoneOwned(
        adbURL: URL, serial: String, runner: any CommandRunning,
        stillSelected: @MainActor () -> Bool = { true }
    ) async throws {
        let result = try await runner.run(
            executableURL: adbURL,
            arguments: ["-s", serial, "shell", "pm", "path", RelayIdentity.current.companionPackage])
        guard result.exitCode == 0,
            let line = result.standardOutput.split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("package:") && $0.hasSuffix("/base.apk") })
        else { throw ProductError.notConnected }
        let path = String(line.dropFirst(8))
        _ = try ScreenGuardClient.shellCommand(apkPath: path, session: UUID().uuidString)
        try Task.checkCancellation()
        guard stillSelected() else { throw ProductError.changedDevice }
        let command =
            "CLASSPATH='\(path)' /system/bin/nohup /system/bin/app_process / "
            + "local.androidrelay.companion.clipboard.NativeClipboardMain --phone-owned "
            + "</dev/null >/dev/null 2>&1 & echo RELAY_HELPER_LAUNCHED"
        let started = try await runner.run(executableURL: adbURL, arguments: ["-s", serial, "shell", "-T", command])
        guard started.exitCode == 0, started.standardOutput.contains("RELAY_HELPER_LAUNCHED") else {
            throw ProductError.notConnected
        }
    }

    func start(adbURL: URL, serial: String, runner: any CommandRunning) async throws {
        let result = try await runner.run(
            executableURL: adbURL,
            arguments: ["-s", serial, "shell", "pm", "path", RelayIdentity.current.companionPackage])
        guard
            let line = result.standardOutput.split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("package:") && $0.hasSuffix("/base.apk") })
        else { throw ProductError.notConnected }
        let path = String(line.dropFirst(8))
        _ = try ScreenGuardClient.shellCommand(apkPath: path, session: UUID().uuidString)
        guard !Task.isCancelled, !stopped else { throw CancellationError() }
        try await ADBServerStartupGate.prepare(executableURL: adbURL)
        guard !Task.isCancelled, !stopped else { throw CancellationError() }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = adbURL
        process.environment = RelayIdentity.current.adbEnvironment(ProcessInfo.processInfo.environment)
        process.arguments = [
            "-s", serial, "shell", "-T",
            "CLASSPATH='\(path)' app_process / local.androidrelay.companion.clipboard.NativeClipboardMain",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = output.fileHandleForReading
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let bytes = (try? ScreenGuardPipe.readChunk(from: file)) ?? Data()
            if bytes.isEmpty { file.readabilityHandler = nil }
            Task { @MainActor in self?.receive(bytes) }
        }
        process.terminationHandler = { [weak self] _ in Task { @MainActor in self?.fail() } }
        try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.fail()
            }
            do {
                try process.run()
                RelayRuntimeMetrics.shared.record("process.clipboard.adb")
            } catch { fail(error) }
        }
    }
    func stop() {
        guard !stopped else { return }
        stopped = true
        timer?.cancel()
        timer = nil
        ready?.resume(throwing: CancellationError())
        ready = nil
        output?.readabilityHandler = nil
        try? input?.close()
        input = nil
        try? output?.close()
        output = nil
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
    }
    private func fail(_ error: any Error = ProductError.notConnected) {
        guard !stopped else { return }
        ready?.resume(throwing: error)
        ready = nil
        stop()
        onFailure()
    }
    private func receive(_ bytes: Data) {
        guard !stopped else { return }
        guard !bytes.isEmpty else {
            fail()
            return
        }
        buffer.append(bytes)
        guard buffer.count < 4096 else {
            fail()
            return
        }
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer.prefix(upTo: end))
            buffer.removeSubrange(...end)
            if let value = try? JSONSerialization.jsonObject(with: line) as? [String: Bool],
                value["clipboardReady"] == true
            {
                timer?.cancel()
                timer = nil
                ready?.resume()
                ready = nil
            }
        }
    }
}
