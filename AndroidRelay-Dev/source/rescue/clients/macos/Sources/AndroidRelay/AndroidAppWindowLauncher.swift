import AndroidRelayCore
import AppKit
import Combine
import Foundation

@MainActor
final class AndroidAppWindowLauncher: ObservableObject {
    var keyboardLanguageWindow: KeyboardLanguageSync.Window? {
        guard mirroring.options.keyboardLanguageSync, !mirroring.options.viewOnlyProjection,
            let focused = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            let (package, handle) = handles.first(where: { $0.value.processID == focused }),
            packageStates[package] == .live, launcher.isRunning(handle),
            let device = requested[package]?.deviceID, device == connection.currentMainDeviceID,
            streams[package]?.viewOnlyProjection != true
        else { return nil }
        return .init(
            id: handle.id, device: device,
            toggle: { [weak self] in
                guard let self, self.keyboardLanguageWindow?.id == handle.id else { throw MirrorCommandFailure.closed }
                try self.launcher.switchKeyboardLanguage(handle)
            })
    }
    func updateKeyboardLanguageSync(_ enabled: Bool) {
        for handle in handles.values { try? launcher.setKeyboardLanguageSync(enabled, to: handle) }
    }
    enum Failure: Equatable {
        case gateway(GatewayError), command(MirrorCommandFailure), preparation(ScreenOperationFailure)
        case launch(AndroidApplicationLaunchError)
        case invalidPackage, engineUnavailable, firstFrameTimeout, terminated
        static func classify(_ error: Error) -> Self {
            if let error = error as? GatewayError { return .gateway(error) }
            if let error = error as? MirrorCommandFailure { return .command(error) }
            if let error = error as? AndroidApplicationLaunchError { return .launch(error) }
            return .preparation(.classify(error))
        }
    }
    enum PackageState: Equatable {
        case preparing, waitingForFrame, live, failed(Failure)
    }
    @Published private(set) var packageStates: [String: PackageState] = [:]
    @Published private(set) var states: [String: String] = [:]
    @Published private(set) var commandFailures: [String: MirrorCommandFailure] = [:]
    @Published private(set) var gatewayFailures: [String: GatewayError] = [:]
    private var firstFrameTimeouts: [String: Task<Void, Never>] = [:]
    private var firstFrameRemaining: [String: Duration] = [:]
    private var firstFrameStarted: [String: ContinuousClock.Instant] = [:]
    private var directVideoPaused: Set<String> = []
    private var handles: [String: ExternalProcessHandle] = [:]
    private var streams: [String: ScreenStreamSession] = [:]
    private var pendingStarts: [String: UUID] = [:]
    private var launchIDs: [String: UUID] = [:]
    private var generation = UUID()
    private var requested: [String: (name: String, deviceID: String, activate: Bool, wake: Bool)] = [:]
    var onRestorationIntentChanged: (() -> Void)?
    var restorationApplications: [ScreenRestorationIntentStore.Application] {
        requested.map { .init(package: $0.key, name: $0.value.name) }
    }
    func restore(_ application: ScreenRestorationIntentStore.Application, deviceID: String) {
        guard AndroidPackageName.isValid(application.package) else { return }
        mirroring.protection.prepareForOpening(respectingPreference: true)
        requested[application.package] = (application.name, deviceID, false, false)
        showPresentationState(.preparing, for: application.package)
    }
    func refreshTransientFailures(deviceID: String) {
        for (package, request) in requested where request.deviceID == deviceID && handles[package] == nil {
            switch packageStates[package] {
            case .failed(.gateway(let error)) where ScreenOperationFailure.gateway(error).offersConnectionRepair:
                showPresentationState(.preparing, for: package)
            case .failed(.preparation(let failure)) where failure.offersConnectionRepair || failure == .notConnected:
                showPresentationState(.preparing, for: package)
            case .failed(.terminated), .failed(.firstFrameTimeout): showPresentationState(.preparing, for: package)
            default: break
            }
        }
    }
    func showPresentationState(_ state: PackageState?, for packageName: String) {
        packageStates[packageName] = state
        commandFailures[packageName] = nil
        gatewayFailures[packageName] = nil
        switch state {
        case .preparing: states[packageName] = L10n.render("연결 준비 중")
        case .waitingForFrame: states[packageName] = L10n.render("첫 화면 기다리는 중")
        case .live: states[packageName] = L10n.render("영상 수신 중")
        case .failed(let failure):
            if case .gateway(let error) = failure { gatewayFailures[packageName] = error }
            if case .command(let error) = failure { commandFailures[packageName] = error }
            switch failure {
            case .firstFrameTimeout: states[packageName] = L10n.render("첫 화면 수신 실패")
            case .terminated, .gateway(.closed): states[packageName] = L10n.render("연결 끊김, 복구 대기")
            default: states[packageName] = L10n.render("시작 실패")
            }
        case nil: states[packageName] = nil
        }
    }
    var hasRequests: Bool { !requested.isEmpty }
    var hasPendingRecovery: Bool {
        requested.keys.contains { key in
            if case .failed = packageStates[key] { return false }
            return handles[key].map { !launcher.isRunning($0) } ?? true
        }
    }
    func hasRequests(for deviceID: String) -> Bool { requested.values.contains { $0.deviceID == deviceID } }
    @discardableResult func retainLiveResources(for deviceID: String) -> Bool {
        let keep = Set(
            requested.keys.filter { package in
                guard requested[package]?.deviceID == deviceID, let handle = handles[package],
                    launcher.isRunning(handle)
                else { return false }
                return streams[package] == nil || streams[package]?.ownsLiveGatewayResource == true
            })
        guard !keep.isEmpty else { return false }
        for package in requested.keys.filter({ !keep.contains($0) }) {
            let previous = packageStates[package]
            fail(.terminated, package: package)
            if case .failed = previous {
                showPresentationState(previous, for: package)
            } else {
                showPresentationState(.preparing, for: package)
            }
        }
        return true
    }
    func preparationFailed(_ error: Error, deviceID: String) {
        for (package, request) in requested where request.deviceID == deviceID && handles[package] == nil {
            fail(.classify(error), package: package)
        }
    }
    func stopAll(
        preservingIntent: Bool = false, preservingProtection: Bool = false,
        reason: MirrorCloseReason = .transportFailure
    ) {
        let previousStates = packageStates
        if !preservingIntent {
            requested.removeAll()
            if reason != .applicationQuit { onRestorationIntentChanged?() }
        }
        firstFrameTimeouts.values.forEach { $0.cancel() }
        firstFrameTimeouts.removeAll()
        firstFrameRemaining.removeAll()
        firstFrameStarted.removeAll()
        directVideoPaused.removeAll()
        packageStates.removeAll()
        states.removeAll()
        generation = UUID()
        pendingStarts.removeAll()
        launchIDs.removeAll()
        for handle in handles.values {
            mirroring.protection.detach(
                owner: handle.id, preservingForHandoff: preservingProtection,
                reason: preservingIntent ? .recovery : reason)
            launcher.terminate(handle)
        }
        handles.removeAll()
        streams.values.forEach { $0.stop() }
        streams.removeAll()
        commandFailures.removeAll()
        gatewayFailures.removeAll()
        if preservingIntent {
            for package in requested.keys {
                if case .failed = previousStates[package] {
                    showPresentationState(previousStates[package], for: package)
                } else {
                    showPresentationState(.preparing, for: package)
                }
            }
        }
        if !preservingIntent { mirroring.protection.cancelUnownedHandoff(reason: reason) }
    }
    private let connection: any MirrorConnectionProviding
    private let mirroring: MirroringController
    private let activity: ActivityCenter
    private let launcher: ExternalLauncher
    private let firstFrameTimeout: Duration
    private let waitForFirstFrameTimeout: @MainActor (Duration) async throws -> Void

    init(
        connection: any MirrorConnectionProviding,
        mirroring: MirroringController,
        activity: ActivityCenter,
        launcher: ExternalLauncher = ExternalLauncher(),
        firstFrameTimeout: Duration = .seconds(20),
        waitForFirstFrameTimeout: @escaping @MainActor (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.connection = connection
        self.mirroring = mirroring
        self.activity = activity
        self.launcher = launcher
        self.firstFrameTimeout = firstFrameTimeout
        self.waitForFirstFrameTimeout = waitForFirstFrameTimeout
        launcher.onCommandFailure = { [weak self] owner, reason in
            guard let self, let package = handles.first(where: { $0.value == owner })?.key else { return }
            fail(.command(reason), package: package)
        }
    }

    private func fail(_ failure: Failure, package: String) {
        launchIDs.removeValue(forKey: package)
        pendingStarts.removeValue(forKey: package)
        clearFirstFrameTimeout(for: package)
        if let handle = handles.removeValue(forKey: package) {
            mirroring.protection.detach(
                owner: handle.id, failed: true,
                preservingForHandoff: requested[package] != nil, reason: .transportFailure)
            launcher.terminate(handle)
        }
        streams.removeValue(forKey: package)?.stop()
        showPresentationState(.failed(failure), for: package)
    }

    private func clearFirstFrameTimeout(for package: String) {
        firstFrameTimeouts.removeValue(forKey: package)?.cancel()
        firstFrameRemaining.removeValue(forKey: package)
        firstFrameStarted.removeValue(forKey: package)
        directVideoPaused.remove(package)
    }
    private func reconcileFirstFrameTimeout(for package: String, handle: ExternalProcessHandle) {
        guard packageStates[package] == .waitingForFrame, handles[package] == handle else {
            clearFirstFrameTimeout(for: package)
            return
        }
        if streams[package]?.videoIsPaused ?? directVideoPaused.contains(package) {
            if let started = firstFrameStarted.removeValue(forKey: package),
                let remaining = firstFrameRemaining[package]
            {
                firstFrameRemaining[package] = max(.zero, remaining - started.duration(to: .now))
            }
            firstFrameTimeouts.removeValue(forKey: package)?.cancel()
            return
        }
        guard firstFrameTimeouts[package] == nil, let remaining = firstFrameRemaining[package] else { return }
        firstFrameStarted[package] = .now
        let token = generation
        firstFrameTimeouts[package] = Task { @MainActor [weak self, waitForFirstFrameTimeout] in
            do { try await waitForFirstFrameTimeout(remaining) } catch { return }
            guard let self, !Task.isCancelled, generation == token, handles[package] == handle,
                !(streams[package]?.videoIsPaused ?? directVideoPaused.contains(package)),
                packageStates[package] == .waitingForFrame
            else { return }
            fail(.firstFrameTimeout, package: package)
            activity.report(AndroidAppWindowError.firstFrameTimeout)
        }
    }

    private func receivedFirstFrame(for package: String, handle: ExternalProcessHandle) {
        guard handles[package] == handle, launcher.isRunning(handle) else { return }
        clearFirstFrameTimeout(for: package)
        showPresentationState(.live, for: package)
        if let request = requested[package] {
            requested[package] = (request.name, request.deviceID, false, false)
        }
    }

    private func reportActionFailure(_ error: Error, package: String, handle: ExternalProcessHandle) {
        let streamHealthy =
            streams[package].map { $0.ownsLiveGatewayResource && $0.failureReason == nil }
            ?? (connection.selectedDevice?.isReady == true)
        if packageStates[package] == .live, launcher.isRunning(handle), streamHealthy {
            gatewayFailures[package] = error as? GatewayError
            commandFailures[package] = error as? MirrorCommandFailure
        } else {
            fail(.classify(error), package: package)
        }
        activity.report(error)
    }

    func request(packageName: String, displayName: String, deviceID: String, activateApplication: Bool = true) {
        guard AndroidPackageName.isValid(packageName), !deviceID.isEmpty else { return }
        requested[packageName] = (displayName, deviceID, activateApplication, true)
        onRestorationIntentChanged?()
        if handles[packageName] == nil { showPresentationState(.preparing, for: packageName) }
        if let handle = handles[packageName], let stream = streams[packageName], stream.isGateway {
            let token = generation
            Task { [weak self] in
                do {
                    if activateApplication {
                        try await stream.startGatewayApplication(packageName)
                    } else {
                        try await stream.wakeGatewayDisplay()
                    }
                    guard let self, generation == token, handles[packageName] == handle else { return }
                    launcher.activate(handle)
                } catch {
                    guard let self, generation == token, handles[packageName] == handle else { return }
                    reportActionFailure(error, package: packageName, handle: handle)
                }
            }
            return
        }
        if let handle = handles[packageName], let serial = connection.selectedDevice?.serial,
            let adb = connection.tool(.adb).executableURL
        {
            let token = generation
            Task { [weak self] in
                guard let self, generation == token, handles[packageName] == handle else { return }
                do {
                    let client = ADBClient(executableURL: adb, runner: LiveCommandRunner())
                    if activateApplication {
                        try await client.activateApplication(serial: serial, packageName: packageName)
                    } else {
                        try await client.wakeDisplay(serial: serial)
                    }
                    guard generation == token, handles[packageName] == handle else { return }
                    if let request = requested[packageName] {
                        requested[packageName] = (request.name, request.deviceID, false, false)
                    }
                    launcher.activate(handle)
                } catch {
                    guard generation == token, handles[packageName] == handle else { return }
                    reportActionFailure(error, package: packageName, handle: handle)
                }
            }
        }
    }

    func resumeRequested(deviceID: String) async {
        for (package, request) in requested where request.deviceID == deviceID {
            if case .failed = packageStates[package] { continue }
            await launch(
                packageName: package, displayName: request.name, activateApplication: request.activate,
                wakeDevice: request.wake)
        }
    }

    func launch(packageName: String, displayName: String, activateApplication: Bool = true, wakeDevice: Bool? = nil)
        async
    {
        guard handles[packageName] == nil, pendingStarts[packageName] == nil else { return }
        commandFailures[packageName] = nil
        gatewayFailures[packageName] = nil
        let pending = UUID()
        pendingStarts[packageName] = pending
        launchIDs[packageName] = pending
        showPresentationState(.preparing, for: packageName)
        defer {
            if pendingStarts[packageName] == pending { pendingStarts.removeValue(forKey: packageName) }
            if launchIDs[packageName] == pending, handles[packageName] == nil {
                launchIDs.removeValue(forKey: packageName)
                streams.removeValue(forKey: packageName)?.stop()
                showPresentationState(requested[packageName] == nil ? nil : .preparing, for: packageName)
            }
        }
        guard AndroidPackageName.isValid(packageName) else {
            fail(.invalidPackage, package: packageName)
            activity.report(AndroidAppWindowError.invalidPackage)
            return
        }
        let gatewayDevice = mirroring.preparedGatewayDeviceID
        let device = connection.selectedDevice
        guard gatewayDevice != nil || device?.isReady == true,
            let serial = gatewayDevice.map({ "gateway:" + $0 }) ?? device?.serial
        else {
            fail(.preparation(.notConnected), package: packageName)
            activity.report(ProductError.notConnected)
            return
        }
        guard let scrcpyURL = connection.tool(.scrcpy).executableURL else {
            fail(.engineUnavailable, package: packageName)
            activity.report(AndroidAppWindowError.engineUnavailable)
            return
        }
        let application = AndroidApplication(name: displayName, packageName: packageName, isSystem: false)
        let token = generation
        do {
            let stream: (ScreenStreamSession, ScreenStreamSession.Launch)?
            if gatewayDevice != nil {
                stream = try await mirroring.prepareAdditionalStream?(mirroring.options.safePhysicalScreen)
            } else {
                stream = try await mirroring.prepareRelayStream?(serial)
            }
            guard generation == token, pendingStarts[packageName] == pending else {
                stream?.0.stop()
                return
            }
            if gatewayDevice != nil && stream == nil { throw GatewayError.closed }
            if let stream {
                streams[packageName] = stream.0
                stream.0.onTransportFailure = { [weak self] in
                    guard let self, generation == token, launchIDs[packageName] == pending else { return }
                    fail(.gateway(.closed), package: packageName)
                }
                if wakeDevice ?? activateApplication, stream.0.isGateway { try await stream.0.wakeGatewayDisplay() }
            }
            guard generation == token, pendingStarts[packageName] == pending else {
                stream?.0.stop()
                return
            }
            var firstFrameArrived = false
            let handle = try await launcher.launchScrcpyApp(
                executableURL: scrcpyURL,
                serial: serial,
                application: application,
                options: mirroring.options.safePhysicalScreen,
                stream: stream?.1,
                activateApplication: activateApplication,
                wakeDevice: wakeDevice,
                onWindowClosed: { [weak self] in
                    guard let self, generation == token, launchIDs[packageName] == pending else { return }
                    launchIDs.removeValue(forKey: packageName)
                    requested.removeValue(forKey: packageName)
                    onRestorationIntentChanged?()
                    streams.removeValue(forKey: packageName)?.stop()
                    clearFirstFrameTimeout(for: packageName)
                    if let current = handles.removeValue(forKey: packageName) {
                        mirroring.protection.detach(owner: current.id, reason: .user)
                    }
                    showPresentationState(nil, for: packageName)
                },
                onFirstFrame: { [weak self] in
                    guard let self, generation == token, launchIDs[packageName] == pending else { return }
                    firstFrameArrived = true
                    guard let current = handles[packageName] else { return }
                    receivedFirstFrame(for: packageName, handle: current)
                },
                onTermination: { [weak self] status in
                    guard let self, generation == token, launchIDs[packageName] == pending else { return }
                    launchIDs.removeValue(forKey: packageName)
                    streams.removeValue(forKey: packageName)?.stop()
                    clearFirstFrameTimeout(for: packageName)
                    if let current = handles.removeValue(forKey: packageName) {
                        mirroring.protection.detach(
                            owner: current.id, failed: status != 0, preservingForHandoff: status != 0)
                    }
                    if status == 0 {
                        requested.removeValue(forKey: packageName)
                        onRestorationIntentChanged?()
                    }
                    showPresentationState(status == 0 ? nil : .failed(.terminated), for: packageName)
                }
            )
            guard generation == token, pendingStarts[packageName] == pending, launchIDs[packageName] == pending,
                gatewayDevice == mirroring.preparedGatewayDeviceID,
                gatewayDevice != nil || connection.selectedDevice?.serial == serial
            else {
                launcher.terminate(handle)
                stream?.0.stop()
                return
            }
            handles[packageName] = handle
            try launcher.setKeyboardLanguageSync(mirroring.options.keyboardLanguageSync, to: handle)
            if stream?.0.isGateway != true, wakeDevice ?? activateApplication,
                let adbURL = connection.tool(.adb).executableURL
            {
                Task { [weak self] in
                    guard let self, generation == token, handles[packageName] == handle,
                        connection.selectedDevice?.serial == serial
                    else { return }
                    do {
                        try await ADBClient(executableURL: adbURL, runner: LiveCommandRunner()).wakeDisplay(
                            serial: serial)
                    } catch {
                        guard generation == token, handles[packageName] == handle else { return }
                        reportActionFailure(error, package: packageName, handle: handle)
                    }
                }
            }
            showPresentationState(.waitingForFrame, for: packageName)
            firstFrameRemaining[packageName] = firstFrameTimeout
            stream?.0.onCaptureStateChange = { [weak self] _ in
                guard let self, generation == token, handles[packageName] == handle else { return }
                reconcileFirstFrameTimeout(for: packageName, handle: handle)
            }
            if stream == nil {
                launcher.observeVideoVisibility(handle) { [weak self] paused in
                    guard let self, generation == token, handles[packageName] == handle else { return }
                    if paused { directVideoPaused.insert(packageName) } else { directVideoPaused.remove(packageName) }
                    reconcileFirstFrameTimeout(for: packageName, handle: handle)
                }
            }
            reconcileFirstFrameTimeout(for: packageName, handle: handle)
            if firstFrameArrived { receivedFirstFrame(for: packageName, handle: handle) }
            Task { [weak self] in
                if gatewayDevice != nil, let self, let streamSession = stream?.0,
                    let gateway = streamSession.guardConnection,
                    generation == token, handles[packageName] == handle, launcher.isRunning(handle)
                {
                    let activityDeviceID = connection.currentMainDeviceID
                    mirroring.protection.attach(
                        owner: handle.id, gateway: gateway, serial: serial, processID: handle.processID,
                        wakeRemote: { [weak streamSession] in
                            guard let streamSession else { throw GatewayError.closed }
                            try await streamSession.wakeGatewayDisplay()
                        },
                        sleepRemote: { [weak streamSession] in
                            guard let streamSession else { throw GatewayError.closed }
                            for action: UInt8 in [0, 1] {
                                try await streamSession.control(
                                    Data([0, action, 0, 0, 0, 223]) + Data(repeating: 0, count: 8))
                            }
                        },
                        phoneAwake: { [weak self, weak streamSession] in
                            MirroringController.phoneAwake(
                                displayAwake: streamSession?.displayAwake,
                                interactive: self?.mirroring.phoneInteractive?())
                        },
                        phoneActivity: { [weak self] in
                            guard let self, generation == token, handles[packageName] == handle,
                                activityDeviceID != nil, connection.currentMainDeviceID == activityDeviceID,
                                let utility = mirroring.gatewayUtility
                            else { return nil }
                            let report = try? await utility(.phoneActivity, serial)
                            guard generation == token, handles[packageName] == handle,
                                connection.currentMainDeviceID == activityDeviceID
                            else { return nil }
                            return report?.phoneActivity.flatMap(ScreenGuardActivity.parse)
                        },
                        deviceID: connection.currentMainDeviceID,
                        ready: { [weak self] in self?.packageStates[packageName] == .live },
                        refreshCapture: { [launcher] in try launcher.refreshCapture(handle) },
                        verification: launcher.guardVerification(handle)
                    ) { [weak self] in
                        guard let self else { return false }
                        return launcher.isRunning(handle) && handles[packageName] == handle
                    }
                    return
                }
                guard gatewayDevice == nil, let self,
                    let route = await connection.protectionSnapshot(fallbackSerial: serial),
                    generation == token, handles[packageName] == handle, launcher.isRunning(handle)
                else { return }
                mirroring.protection.attach(
                    owner: handle.id, adbURL: route.executableURL, serial: route.device.serial,
                    processID: handle.processID, deviceID: connection.currentMainDeviceID,
                    ready: { [weak self] in self?.packageStates[packageName] == .live },
                    refreshCapture: { [launcher] in try launcher.refreshCapture(handle) },
                    verification: launcher.guardVerification(handle)
                ) { [weak self] in
                    guard let self else { return false }
                    return launcher.isRunning(handle) && handles[packageName] == handle
                }
            }
            activity.update(L10n.render("\(displayName) 화면 열기를 요청했어요"))
        } catch {
            guard generation == token, pendingStarts[packageName] == pending else { return }
            fail(.classify(error), package: packageName)
            activity.report(error)
        }
    }
}

private enum AndroidAppWindowError: LocalizedError {
    case invalidPackage
    case engineUnavailable
    case firstFrameTimeout

    var errorDescription: String? {
        switch self {
        case .invalidPackage: L10n.render("Android 앱 패키지명이 올바르지 않아요.")
        case .engineUnavailable: L10n.render("사용 가능한 Android 장치와 scrcpy가 필요해요.")
        case .firstFrameTimeout: L10n.render("앱의 첫 영상 프레임을 받지 못했어요.")
        }
    }
}
