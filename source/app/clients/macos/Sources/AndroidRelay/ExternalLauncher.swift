import AndroidRelayCore
import AppKit
import Foundation
import os

struct ExternalProcessHandle: Equatable {
    let id: UUID
    let processID: Int32
}

@MainActor struct MirrorRendererVerification {
    let begin: () async throws -> Void
    let black: () async throws -> Void
    let beginContent: () throws -> Void
    let content: () async throws -> Void
    let end: () -> Void
}

extension MirrorEngineDiagnostics {
    static let shared = MirrorEngineDiagnostics()
}

@MainActor
final class ExternalLauncher: MirrorFrameEvidenceLaunching, MirrorVideoVisibilityLaunching, MirrorSecureButtonDrawing {
    private let inheritedEnvironment: [String: String]
    private let prepareADB: (URL, URL) async throws -> Void
    private let chromeStore: MirrorChromeStore

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        diagnostics: MirrorEngineDiagnostics = .shared,
        chromeStore: MirrorChromeStore = .shared(),
        prepareADB: @escaping (URL, URL) async throws -> Void = {
            try await ADBServerStartupGate.prepare(executableURL: $0, engineURL: $1)
        }
    ) {
        inheritedEnvironment = environment
        self.prepareADB = prepareADB
        self.chromeStore = chromeStore
        engineDiagnostics = diagnostics
    }

    private var processes: [UUID: Process] = [:]
    private var diagnosticPipes: [UUID: FileHandle] = [:]
    private var unlockReaders: [UUID: FileHandle] = [:]
    private var unlockParsers: [UUID: RecordedUnlockPacketParser] = [:]
    var onRecordedUnlock: (@MainActor (ExternalProcessHandle, RecordedUnlockPacket?) -> Void)?
    private var commandInputs: [UUID: MirrorCommandWriter] = [:]
    var onCommandFailure: (@MainActor (ExternalProcessHandle, MirrorCommandFailure) -> Void)?
    var onDecoderSelection: (@MainActor (ExternalProcessHandle, MirrorDecoderSelection) -> Void)?
    private var diagnosticParsers: [UUID: MirrorDiagnosticParser] = [:]
    private var inputTraceParsers: [UUID: InputCoordinateTrace.Parser] = [:]
    private var visibilityParsers: [UUID: ScreenVideoSuspension.Parser] = [:]
    private var visibilityCallbacks: [UUID: @MainActor @Sendable (Bool) -> Void] = [:]
    private var visibilityStates: [UUID: Bool] = [:]
    private var uiParsers: [UUID: MirrorUIReceiptParser] = [:]
    private var uiCallbacks: [UUID: @MainActor (MirrorUIEvent) -> Void] = [:]
    let engineDiagnostics: MirrorEngineDiagnostics
    private var readiness: [UUID: ScreenEngineReadiness] = [:]
    private var firstFrameCallbacks: [UUID: @MainActor () -> Void] = [:]
    private var frameReceiptParsers: [UUID: MirrorFrameReceiptParser] = [:]
    private var frameWaiters: [UUID: (token: String, completion: @MainActor () -> Void)] = [:]
    private var closeParsers: [UUID: ScreenEngineReadiness] = [:]
    private var closeCallbacks: [UUID: @MainActor () -> Void] = [:]
    private var guardParsers: [UUID: GuardRendererReceiptParser] = [:]
    private var guardReceipts: [UUID: (token: String, phases: Set<String>)] = [:]

    func launchScrcpy(
        executableURL: URL,
        serial: String,
        options: ScrcpyOptions,
        stream: ScreenStreamSession.Launch? = nil,
        wakeDevice: Bool = true,
        mirrorUI: MirrorUIPayload? = nil,
        presentOnStart: Bool = true,
        onUIEvent: @escaping @MainActor (MirrorUIEvent) -> Void = { _ in },
        onWindowClosed: @escaping @MainActor () -> Void = {},
        onFirstFrame: @escaping @MainActor () -> Void = {},
        onTermination: @escaping @MainActor (Int32) -> Void
    ) async throws -> ExternalProcessHandle {
        var screenOptions = options.safePhysicalScreen
        screenOptions.audioEnabled = false
        var arguments = screenOptions.arguments(serial: serial)
        if !wakeDevice { arguments.append("--no-power-on") }
        if let stream { arguments += ["--tunnel-host=127.0.0.1", "--tunnel-port=\(stream.port)"] }
        return try await launch(
            executableURL: executableURL,
            arguments: arguments,
            stream: stream,
            mirrorUI: mirrorUI, presentOnStart: presentOnStart, onUIEvent: onUIEvent,
            scrollSensitivity: options.scrollSensitivity,
            trackpadSensitivity: options.trackpadSensitivity,
            onWindowClosed: onWindowClosed,
            onFirstFrame: onFirstFrame,
            onTermination: onTermination
        )
    }

    func launchScrcpyApp(
        executableURL: URL,
        serial: String,
        application: AndroidApplication,
        options: ScrcpyOptions,
        stream: ScreenStreamSession.Launch? = nil,
        activateApplication: Bool = true,
        wakeDevice: Bool? = nil,
        onWindowClosed: @escaping @MainActor () -> Void = {},
        onFirstFrame: @escaping @MainActor () -> Void = {},
        onTermination: @escaping @MainActor (Int32) -> Void = { _ in }
    ) async throws -> ExternalProcessHandle {
        var screenOptions = options.safePhysicalScreen
        screenOptions.audioEnabled = false
        var arguments = AndroidAppMirrorArguments.make(
            serial: serial,
            application: application,
            options: screenOptions,
            activateApplication: activateApplication,
            wakeDevice: wakeDevice
        )
        if let stream { arguments += ["--tunnel-host=127.0.0.1", "--tunnel-port=\(stream.port)"] }
        return try await launch(
            executableURL: executableURL, arguments: arguments, stream: stream,
            scrollSensitivity: options.scrollSensitivity,
            trackpadSensitivity: options.trackpadSensitivity,
            onWindowClosed: onWindowClosed,
            onFirstFrame: onFirstFrame, onTermination: onTermination)
    }

    func isRunning(_ handle: ExternalProcessHandle) -> Bool { processes[handle.id]?.isRunning == true }

    func observeVideoVisibility(
        _ handle: ExternalProcessHandle,
        changed: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        guard isRunning(handle) else { return }
        visibilityCallbacks[handle.id] = changed
        changed(visibilityStates[handle.id] ?? false)
    }

    func activate(_ handle: ExternalProcessHandle) {
        guard isRunning(handle) else { return }
        try? sendCommand("SHOW_WINDOW", to: handle)
        NSRunningApplication(processIdentifier: handle.processID)?.activate(options: [.activateAllWindows])
    }

    func launchAudio(
        executableURL: URL, serial: String, androidSDK: Int, captureMode: AudioCaptureMode,
        onReady: @escaping @MainActor () -> Void,
        onTermination: @escaping @MainActor (Int32) -> Void
    ) async throws -> ExternalProcessHandle {
        try await launch(
            executableURL: executableURL,
            arguments: AudioShareArguments.make(serial: serial, androidSDK: androidSDK, captureMode: captureMode),
            scrollSensitivity: 1, trackpadSensitivity: 1, readinessMarker: "ANDROID_RELAY_AUDIO_READY_V1",
            onFirstFrame: onReady, onTermination: onTermination)
    }
    func launchGatewayAudio(
        executableURL: URL, stream: ScreenStreamSession.Launch,
        onReady: @escaping @MainActor () -> Void,
        onTermination: @escaping @MainActor (Int32) -> Void
    ) async throws -> ExternalProcessHandle {
        try await launch(
            executableURL: executableURL,
            arguments: [
                "--no-video", "--no-control", "--no-window", "--audio-codec=opus",
                "--tunnel-host=127.0.0.1", "--tunnel-port=\(stream.port)",
            ],
            stream: stream, scrollSensitivity: 1, trackpadSensitivity: 1,
            readinessMarker: "ANDROID_RELAY_AUDIO_READY_V1", onFirstFrame: onReady, onTermination: onTermination)
    }

    func refreshCapture(_ handle: ExternalProcessHandle) throws {
        try sendCommand("RESET_VIDEO", to: handle)
    }

    func awaitPresentedFrame(
        _ handle: ExternalProcessHandle,
        completion: @escaping @MainActor () -> Void
    ) throws {
        guard isRunning(handle) else { throw MirrorCommandFailure.closed }
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
        frameWaiters[handle.id] = (token, completion)
        do { try sendCommand("AWAIT_FRAME " + token, to: handle) } catch {
            frameWaiters[handle.id] = nil
            throw error
        }
    }

    func rotateDevice(_ handle: ExternalProcessHandle) throws {
        try sendCommand("ROTATE_DEVICE", to: handle)
    }

    func guardVerification(_ handle: ExternalProcessHandle) -> MirrorRendererVerification {
        var token = ""
        return MirrorRendererVerification(
            begin: { [weak self] in
                guard let self else { throw ScreenGuardError.unavailable }
                token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
                guardReceipts[handle.id] = (token, [])
                try sendCommand("GUARD_HOLD " + token, to: handle)
                try await waitForGuard(handle, token: token, phase: "held")
            },
            black: { [weak self] in
                guard let self else { throw ScreenGuardError.unavailable }
                try await waitForGuard(handle, token: token, phase: "black")
            },
            beginContent: { [weak self] in
                guard let self else { throw ScreenGuardError.unavailable }
                try sendCommand("GUARD_CONTENT " + token, to: handle)
            },
            content: { [weak self] in
                guard let self else { throw ScreenGuardError.unavailable }
                try await waitForGuard(handle, token: token, phase: "content")
            },
            end: { [weak self] in
                guard let self, guardReceipts[handle.id]?.token == token else { return }
                try? sendCommand("GUARD_END " + token, to: handle)
                guardReceipts[handle.id] = nil
            })
    }

    private func waitForGuard(_ handle: ExternalProcessHandle, token: String, phase: String) async throws {
        let deadline = ContinuousClock.now + MirrorTiming.rendererReceipt
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard isRunning(handle), let receipt = guardReceipts[handle.id], receipt.token == token,
                !receipt.phases.contains("expired")
            else { throw ScreenGuardError.unavailable }
            if receipt.phases.contains(phase) { return }
            try await Task.sleep(for: MirrorTiming.rendererReceiptPoll)
        }
        throw ScreenGuardError.rejected(phase == "black" ? "mirror_cover_missing" : "mac_capture_failed")
    }

    func sendMirrorUIState(_ payload: MirrorUIPayload, to handle: ExternalProcessHandle) {
        guard let encoded = payload.encoded else { return }
        try? sendCommand("UI_STATE " + encoded, to: handle)
    }

    func drawSecureButtons(_ reading: SecureButtonReading, to handle: ExternalProcessHandle) throws {
        guard isRunning(handle) else { return }
        try sendCommand("SECURE_BUTTONS " + reading.encoded, to: handle)
    }

    func setKeyboardLanguageSync(_ enabled: Bool, to handle: ExternalProcessHandle) throws {
        try sendCommand(enabled ? "KEYBOARD_SYNC 1" : "KEYBOARD_SYNC 0", to: handle)
    }
    func switchKeyboardLanguage(_ handle: ExternalProcessHandle) throws {
        try sendCommand("KEYBOARD_SWITCH", to: handle)
    }

    func sendRecordedUnlock(_ packet: RecordedUnlockPacket, to handle: ExternalProcessHandle) throws {
        guard let process = processes[handle.id], process.isRunning, process.processIdentifier == handle.processID,
            let writer = commandInputs[handle.id]
        else { throw MirrorCommandFailure.closed }
        var bytes = packet.command()
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        try writer.submit(bytes)
    }

    private func receiveRecordedUnlock(_ bytes: Data, id: UUID) {
        guard let process = processes[id], let parser = unlockParsers[id] else { return }
        if bytes.isEmpty {
            onRecordedUnlock?(.init(id: id, processID: process.processIdentifier), nil)
            closeRecordedUnlock(id)
            return
        }
        parser.consume(bytes) { [weak self] packet in
            self?.onRecordedUnlock?(.init(id: id, processID: process.processIdentifier), packet)
        }
        if parser.failed {
            onRecordedUnlock?(.init(id: id, processID: process.processIdentifier), nil)
            closeRecordedUnlock(id)
        }
    }
    private func closeRecordedUnlock(_ id: UUID) {
        if let parser = unlockParsers.removeValue(forKey: id) { parser.clear() }
        if let file = unlockReaders.removeValue(forKey: id) {
            file.readabilityHandler = nil
            try? file.close()
        }
    }

    private func sendCommand(_ command: String, to handle: ExternalProcessHandle) throws {
        guard let process = processes[handle.id], process.isRunning,
            process.processIdentifier == handle.processID,
            let writer = commandInputs[handle.id]
        else {
            onCommandFailure?(handle, .closed)
            throw MirrorCommandFailure.closed
        }
        let data = Data((command + "\n").utf8)
        do { try writer.submit(data) } catch {
            onCommandFailure?(handle, (error as? MirrorCommandFailure) ?? .writeFailed)
            throw error
        }
    }

    func terminate(_ handle: ExternalProcessHandle) {
        guard let process = processes[handle.id], process.isRunning else { return }
        closeCallbacks.removeValue(forKey: handle.id)
        closeParsers.removeValue(forKey: handle.id)
        frameWaiters.removeValue(forKey: handle.id)
        commandInputs.removeValue(forKey: handle.id)?.close()
        process.terminate()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, processes[handle.id] === process, process.isRunning,
                process.processIdentifier == handle.processID, (uiParsers[handle.id]?.pendingScreenshots ?? 0) == 0
            else { return }
            Darwin.kill(handle.processID, SIGKILL)
        }
    }

    private func launch(
        executableURL: URL,
        arguments: [String],
        stream: ScreenStreamSession.Launch? = nil,
        mirrorUI: MirrorUIPayload? = nil,
        presentOnStart: Bool = true,
        onUIEvent: @escaping @MainActor (MirrorUIEvent) -> Void = { _ in },
        scrollSensitivity: Double,
        trackpadSensitivity: Double,
        readinessMarker: String = "ANDROID_RELAY_FIRST_FRAME_V1",
        onWindowClosed: @escaping @MainActor () -> Void = {},
        onFirstFrame: @escaping @MainActor () -> Void,
        onTermination: @escaping @MainActor (Int32) -> Void
    ) async throws -> ExternalProcessHandle {
        if stream?.gatewayProfile == nil, let adb = ToolDiscovery.locate(.adb, environment: inheritedEnvironment) {
            try await prepareADB(adb, executableURL)
        }
        try Task.checkCancellation()
        let process = Process()
        let id = UUID()
        process.executableURL = executableURL
        process.arguments = arguments
        let unlock = Pipe()
        process.standardOutput = unlock
        unlockReaders[id] = unlock.fileHandleForReading
        unlockParsers[id] = RecordedUnlockPacketParser()
        unlock.fileHandleForReading.readabilityHandler = { [weak self] file in
            let resume = file.readabilityHandler
            file.readabilityHandler = nil
            var bytes = (try? ScreenGuardPipe.readChunk(from: file)) ?? Data()
            let privateBytes = RecordedUnlockReadBuffer(bytes)
            bytes.resetBytes(in: 0..<bytes.count)
            Task { @MainActor in
                defer { privateBytes.clear() }
                self?.receiveRecordedUnlock(privateBytes.bytes, id: id)
                if self?.unlockReaders[id] === file, !privateBytes.bytes.isEmpty {
                    file.readabilityHandler = resume
                }
            }
        }
        let commands = Pipe()
        process.standardInput = commands
        commandInputs[id] = MirrorCommandWriter(commands.fileHandleForWriting) { [weak self] reason in
            Task { @MainActor in
                guard let self, let owned = self.processes[id] else { return }
                self.onCommandFailure?(ExternalProcessHandle(id: id, processID: owned.processIdentifier), reason)
                await self.engineDiagnostics.append(Data((MirrorDiagnosticEvent.commandFailed.rawValue + "\n").utf8))
            }
        }
        diagnosticParsers[id] = MirrorDiagnosticParser(
            presentationTrace: inheritedEnvironment["ANDROID_RELAY_PRESENT_TRACE"] == "1",
            zeroCopy: inheritedEnvironment["ANDROID_RELAY_ZERO_COPY"] != "0")
        inputTraceParsers[id] = InputCoordinateTrace.Parser()
        visibilityParsers[id] = ScreenVideoSuspension.Parser()
        visibilityCallbacks[id] = stream?.videoVisibility
        let diagnostics = Pipe()
        process.standardError = diagnostics
        let reader = diagnostics.fileHandleForReading
        diagnosticPipes[id] = reader
        readiness[id] = ScreenEngineReadiness(marker: readinessMarker)
        guardParsers[id] = GuardRendererReceiptParser()
        firstFrameCallbacks[id] = onFirstFrame
        frameReceiptParsers[id] = MirrorFrameReceiptParser()
        closeParsers[id] = ScreenEngineReadiness(marker: "ANDROID_RELAY_WINDOW_CLOSED_V1")
        closeCallbacks[id] = onWindowClosed
        if mirrorUI != nil {
            uiParsers[id] = MirrorUIReceiptParser()
            uiCallbacks[id] = onUIEvent
        }
        let output = OSAllocatedUnfairLock(initialState: (pending: Data(), ended: false))
        reader.readabilityHandler = { [weak self] file in
            let hasBytes = output.withLock { state in
                guard !state.ended else { return false }
                let bytes = (try? ScreenGuardPipe.readChunk(from: file)) ?? Data()
                guard !bytes.isEmpty else {
                    file.readabilityHandler = nil
                    return false
                }
                state.pending.append(bytes)
                return true
            }
            guard hasBytes else { return }
            Task { @MainActor in
                let bytes = output.withLock { state in
                    let bytes = state.pending
                    state.pending.removeAll()
                    return bytes
                }
                self?.recordEngineOutput(bytes, id: id)
            }
        }

        let allowed = Set([
            "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ",
            "ADB", "ANDROID_HOME", "ANDROID_SDK_ROOT", "ADB_SERVER_SOCKET",
            "ANDROID_ADB_SERVER_ADDRESS", "ANDROID_ADB_SERVER_PORT", "ADB_VENDOR_KEYS",
        ])
        var environment = RelayIdentity.current.adbEnvironment(inheritedEnvironment.filter { allowed.contains($0.key) })
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["ANDROID_RELAY_COMMANDS"] = "1"
        environment["ANDROID_RELAY_ROTATE_LABEL"] = L10n.render("폰 화면 돌리기")
        environment.removeValue(forKey: "ANDROID_RELAY_UI_STATE")
        environment["ANDROID_RELAY_CHROME"] = MirrorRendererLook.wire(chromeStore.load())
        environment.merge(MirrorChromeStore.engineEnvironment(for: .current)) { _, owned in owned }
        environment.removeValue(forKey: "ANDROID_RELAY_BACKGROUND")
        if let zeroCopy = inheritedEnvironment["ANDROID_RELAY_ZERO_COPY"], zeroCopy == "0" || zeroCopy == "1" {
            environment["ANDROID_RELAY_ZERO_COPY"] = zeroCopy
        }
        if inheritedEnvironment["ANDROID_RELAY_SOFTWARE_DECODE"] == "1" {
            environment["ANDROID_RELAY_SOFTWARE_DECODE"] = "1"
        }
        MirrorPresentTrace.pass(from: inheritedEnvironment, to: &environment)
        if let encoded = mirrorUI?.encoded { environment["ANDROID_RELAY_UI_STATE"] = encoded }
        if !presentOnStart {
            environment["ANDROID_RELAY_BACKGROUND"] = "1"
            environment["SDL_WINDOW_ACTIVATE_WHEN_SHOWN"] = "0"
        }
        environment["ANDROID_RELAY_SCROLL_SCALE"] = String(ScrcpyOptions.normalizedScrollSensitivity(scrollSensitivity))
        environment["ANDROID_RELAY_TRACKPAD_SCALE"] = String(
            ScrcpyOptions.normalizedTrackpadSensitivity(trackpadSensitivity))
        if let stream { environment["ANDROID_RELAY_SCID"] = stream.scid }
        if let profile = stream?.gatewayProfile { environment["ANDROID_RELAY_GATEWAY_PROFILE"] = profile }
        if stream?.authority != nil { environment["ANDROID_RELAY_PRIVATE_HANDOFF"] = "1" }
        if stream != nil { environment["ANDROID_RELAY_COALESCE_MOVE"] = "1" }
        if let stream, stream.usesPredecodedVideo {
            environment["ANDROID_RELAY_GOOGLE_MEDIA"] = "1"
            environment["ANDROID_RELAY_VIDEO_BACKEND"] = "google"
            environment["ANDROID_RELAY_GOOGLE_PHYSICAL_WIDTH"] = String(stream.googlePhysicalWidth)
            environment["ANDROID_RELAY_GOOGLE_PHYSICAL_HEIGHT"] = String(stream.googlePhysicalHeight)
        }
        if let adb = ToolDiscovery.locate(.adb, environment: inheritedEnvironment) {
            environment["ADB"] = adb.path
        }
        let engineDirectory = executableURL.deletingLastPathComponent()
        let serverCandidates = [
            engineDirectory.deletingLastPathComponent().appending(path: "Resources/scrcpy-server"),
            engineDirectory.appending(path: "scrcpy-server"),
        ]
        if let engineServer = serverCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            environment["SCRCPY_SERVER_PATH"] = engineServer.path
        }
        if let iconDirectory = Bundle.main.resourceURL?.appending(path: "ScrcpyIcons").path,
            FileManager.default.fileExists(atPath: iconDirectory)
        {
            environment["SCRCPY_ICON_DIR"] = iconDirectory
        }
        let traceRequested = InputCoordinateTrace.runtimeEnabled(environment: inheritedEnvironment)
        let traceSupported =
            stream.map(\.inputTraceSupported)
            ?? InputCoordinateTrace.adbServerSupported(
                environment["SCRCPY_SERVER_PATH"].map { URL(fileURLWithPath: $0) })
        environment["ANDROID_RELAY_INPUT_TRACE"] = traceRequested && traceSupported ? "1" : "0"
        let suspensionSupported =
            stream.map(\.videoSuspensionSupported)
            ?? ScreenVideoSuspension.adbServerSupported(
                environment["SCRCPY_SERVER_PATH"].map { URL(fileURLWithPath: $0) })
        environment[ScreenVideoSuspension.environmentKey] = suspensionSupported ? "1" : "0"
        if suspensionSupported && stream?.videoVisibility != nil {
            environment[ScreenVideoSuspension.environmentKey] = "owner"
        }
        if !suspensionSupported {
            Task { await engineDiagnostics.append(Data("video_suspension unavailable selected_video_owner\n".utf8)) }
        }
        if traceRequested && !traceSupported {
            Task { await engineDiagnostics.append(Data("input_trace unavailable phone_server_capability\n".utf8)) }
        }
        process.environment = environment

        let exit = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { completed in
            exit.continuation.yield(completed.terminationStatus)
            exit.continuation.finish()
        }
        processes[id] = process
        do {
            let handoff = try stream?.authority?.begin()
            try await BackgroundWork.run { try process.run() }
            commands.fileHandleForReading.closeFile()
            diagnostics.fileHandleForWriting.closeFile()
            unlock.fileHandleForWriting.closeFile()
            if let handoff { try commandInputs[id]?.submit(handoff) }
        } catch {
            closeRecordedUnlock(id)
            unlock.fileHandleForWriting.closeFile()
            processes.removeValue(forKey: id)
            diagnosticPipes.removeValue(forKey: id)
            diagnosticParsers.removeValue(forKey: id)
            inputTraceParsers.removeValue(forKey: id)
            visibilityParsers.removeValue(forKey: id)
            visibilityCallbacks.removeValue(forKey: id)
            visibilityStates.removeValue(forKey: id)
            readiness.removeValue(forKey: id)
            uiParsers.removeValue(forKey: id)
            uiCallbacks.removeValue(forKey: id)
            guardParsers.removeValue(forKey: id)
            guardReceipts.removeValue(forKey: id)
            firstFrameCallbacks.removeValue(forKey: id)
            frameReceiptParsers.removeValue(forKey: id)
            frameWaiters.removeValue(forKey: id)
            closeParsers.removeValue(forKey: id)
            closeCallbacks.removeValue(forKey: id)
            commandInputs.removeValue(forKey: id)?.close()
            if process.isRunning {
                process.terminate()
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            output.withLock { $0.ended = true }
            reader.readabilityHandler = nil
            try? reader.close()
            throw error
        }
        Task { @MainActor [weak self] in
            for await status in exit.stream {
                if let reader = self?.diagnosticPipes[id] {
                    reader.readabilityHandler = nil
                    var bytes = output.withLock { state in
                        state.ended = true
                        let bytes = state.pending
                        state.pending.removeAll()
                        return bytes
                    }
                    do {
                        let tail = try await BackgroundWork.run {
                            var tail = Data()
                            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
                            let deadline = ProcessInfo.processInfo.systemUptime + 0.2
                            while true {
                                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                                guard remaining > 0 else { break }
                                let ready = Darwin.poll(&descriptor, 1, Int32(ceil(remaining * 1_000)))
                                if ready < 0 {
                                    if errno == EINTR { continue }
                                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                                }
                                guard ready > 0 else { break }
                                let chunk = try ScreenGuardPipe.readChunk(from: reader)
                                guard !chunk.isEmpty else { break }
                                tail.append(chunk)
                            }
                            return tail
                        }
                        bytes.append(tail)
                    } catch { ProductDiagnostics.shared.recordFailure(error) }
                    self?.recordEngineOutput(bytes, id: id)
                }
                self?.closeRecordedUnlock(id)
                self?.processes.removeValue(forKey: id)
                self?.readiness.removeValue(forKey: id)
                self?.uiParsers.removeValue(forKey: id)
                self?.uiCallbacks.removeValue(forKey: id)
                self?.guardParsers.removeValue(forKey: id)
                self?.guardReceipts.removeValue(forKey: id)
                self?.firstFrameCallbacks.removeValue(forKey: id)
                self?.frameReceiptParsers.removeValue(forKey: id)
                self?.frameWaiters.removeValue(forKey: id)
                self?.closeParsers.removeValue(forKey: id)
                self?.closeCallbacks.removeValue(forKey: id)
                self?.commandInputs.removeValue(forKey: id)?.close()
                self?.diagnosticParsers.removeValue(forKey: id)
                self?.inputTraceParsers.removeValue(forKey: id)
                self?.visibilityParsers.removeValue(forKey: id)
                self?.visibilityCallbacks.removeValue(forKey: id)
                self?.visibilityStates.removeValue(forKey: id)
                if let self {
                    Task {
                        await self.engineDiagnostics.append(
                            Data((MirrorDiagnosticEvent.terminated.rawValue + "\n").utf8))
                        await self.engineDiagnostics.flush()
                    }
                }
                if let reader = self?.diagnosticPipes.removeValue(forKey: id) {
                    try? reader.close()
                }
                onTermination(status)
            }
        }
        Task { await engineDiagnostics.append(Data((MirrorDiagnosticEvent.launched.rawValue + "\n").utf8)) }
        return ExternalProcessHandle(id: id, processID: process.processIdentifier)
    }

    private func recordEngineOutput(_ data: Data, id: UUID) {
        guard !data.isEmpty else { return }
        if closeParsers[id]?.consume(data) == true {
            closeCallbacks.removeValue(forKey: id)?()
        }
        guard diagnosticPipes[id] != nil else { return }
        for paused in visibilityParsers[id]?.append(data) ?? [] {
            visibilityStates[id] = paused
            visibilityCallbacks[id]?(paused)
        }
        for event in uiParsers[id]?.append(data) ?? [] { uiCallbacks[id]?(event) }
        for receipt in guardParsers[id]?.append(data) ?? [] {
            if guardReceipts[id]?.token == receipt.token { guardReceipts[id]?.phases.insert(receipt.phase) }
        }
        for token in frameReceiptParsers[id]?.append(data) ?? [] {
            if frameWaiters[id]?.token == token, processes[id]?.isRunning == true {
                frameWaiters.removeValue(forKey: id)?.completion()
            }
        }
        if readiness[id]?.consume(data) == true, processes[id]?.isRunning == true {
            firstFrameCallbacks.removeValue(forKey: id)?()
        }
        let traces = inputTraceParsers[id]?.append(data) ?? []
        if !traces.isEmpty {
            Task { await engineDiagnostics.append(Data((traces.joined(separator: "\n") + "\n").utf8)) }
        }
        let events = diagnosticParsers[id]?.append(data) ?? []
        let benchReceipts = diagnosticParsers[id]?.benchReceipts ?? []
        if !benchReceipts.isEmpty {
            Task { await engineDiagnostics.append(Data((benchReceipts.joined(separator: "\n") + "\n").utf8)) }
        }
        if let process = processes[id] {
            for event in events {
                if let selection = event.decoderSelection {
                    onDecoderSelection?(ExternalProcessHandle(id: id, processID: process.processIdentifier), selection)
                }
            }
        }
        if !events.isEmpty {
            Task {
                await self.engineDiagnostics.append(Data(events.map { $0.rawValue + "\n" }.joined().utf8))
                if events.contains(.windowClosed) { await self.engineDiagnostics.flush() }
            }
        }
    }

}

enum MirrorRendererLook {
    static func wire(_ settings: MirrorChromeSettings) -> String { settings.wire }
}

private final class RecordedUnlockReadBuffer: @unchecked Sendable {
    var bytes: Data
    init(_ bytes: Data) { self.bytes = bytes.withUnsafeBytes { Data($0) } }
    func clear() {
        bytes.resetBytes(in: 0..<bytes.count)
        bytes.removeAll(keepingCapacity: false)
    }
    deinit { clear() }
}
