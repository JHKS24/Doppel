import AndroidRelayCore
import AppKit
import Foundation

struct AudioShareLease: Equatable, Sendable {
    let deviceID: String
    let serial: String
    let androidSDK: Int?
    var tunnelID: String? = nil
    var gateway: GatewayConnection? = nil
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.deviceID == rhs.deviceID && lhs.serial == rhs.serial && lhs.androidSDK == rhs.androidSDK
            && lhs.tunnelID == rhs.tunnelID && lhs.gateway?.route == rhs.gateway?.route
            && lhs.gateway?.router === rhs.gateway?.router
    }
}

@MainActor protocol AudioProcessLaunching: AnyObject {
    func launchAudio(
        executableURL: URL, serial: String, androidSDK: Int, captureMode: AudioCaptureMode,
        onReady: @escaping @MainActor () -> Void,
        onTermination: @escaping @MainActor (Int32) -> Void
    ) async throws -> ExternalProcessHandle
    func terminate(_ handle: ExternalProcessHandle)
    func launchGatewayAudio(
        executableURL: URL, stream: ScreenStreamSession.Launch,
        onReady: @escaping @MainActor () -> Void,
        onTermination: @escaping @MainActor (Int32) -> Void
    ) async throws -> ExternalProcessHandle
}
extension AudioProcessLaunching {
    func launchGatewayAudio(
        executableURL: URL, stream: ScreenStreamSession.Launch,
        onReady: @escaping @MainActor () -> Void,
        onTermination: @escaping @MainActor (Int32) -> Void
    ) async throws -> ExternalProcessHandle {
        throw GatewayError.unsupportedProfile
    }
}

extension ExternalLauncher: AudioProcessLaunching {}

@MainActor final class AudioSharingController: ObservableObject {
    enum State: Equatable { case off, connecting, sharing, failed(String) }
    @Published private(set) var isRequested = false
    @Published private(set) var state: State = .off
    @Published private(set) var gatewayFailure: GatewayError?
    private var deviceID: String?
    private var route: ProductScreenRoute?
    private(set) var captureMode: AudioCaptureMode = .compatible
    private var generation = UUID()
    private var lease: AudioShareLease?
    private var stream: ScreenStreamSession?
    private var handle: ExternalProcessHandle?
    private var startup: Task<Void, Never>?
    private var readyTimeout: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var retryDelay: TimeInterval = 0.5
    private var terminationObserver: NSObjectProtocol?
    private let launcher: any AudioProcessLaunching
    private let sleep: @MainActor (TimeInterval) async throws -> Void
    private let engineURL: () -> URL?
    private let resolve: (String, ProductScreenRoute) async throws -> AudioShareLease
    private let release: (AudioShareLease) async -> Void

    init(
        launcher: any AudioProcessLaunching = ExternalLauncher(),
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        engineURL: @escaping () -> URL?,
        resolve: @escaping (String, ProductScreenRoute) async throws -> AudioShareLease,
        release: @escaping (AudioShareLease) async -> Void
    ) {
        self.launcher = launcher
        self.engineURL = engineURL
        self.sleep = sleep
        self.resolve = resolve
        self.release = release
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
    }

    var failure: String? { if case .failed(let message) = state { message } else { nil } }
    var reconnectingTitle: String? { retry == nil ? nil : L10n.render("오디오 다시 연결 중") }
    var failureDetail: String {
        if !isRequested, let failure { return failure }
        return AudioSharePresentation.failureDetail(gatewayFailure, mode: captureMode)
    }

    func effectiveCaptureMode(_ requested: AudioCaptureMode) -> AudioCaptureMode {
        guard let lease, lease.gateway == nil, let sdk = lease.androidSDK else { return requested }
        return AudioShareArguments.effectiveCaptureMode(requested, androidSDK: sdk)
    }

    var label: String {
        switch state {
        case .off: L10n.render("오디오 공유 켜기")
        case .connecting: L10n.render("오디오 연결 중, 누르면 끄기")
        case .sharing: L10n.render("오디오 공유 끄기")
        case .failed(let message): reconnectingTitle ?? message
        }
    }

    func start(deviceID: String, route: ProductScreenRoute, captureMode: AudioCaptureMode = .compatible) {
        stop()
        retryDelay = 0.5
        self.deviceID = deviceID
        self.captureMode = captureMode
        isRequested = true
        connect(route)
    }

    func stop() {
        endSession()
        isRequested = false
        deviceID = nil
        state = .off
    }

    func reconcile(
        deviceID currentDevice: String?, route nextRoute: ProductScreenRoute?, permitted: Bool,
        captureMode nextCaptureMode: AudioCaptureMode = .compatible
    ) {
        guard isRequested else {
            guard case .failed = state, nextCaptureMode != captureMode else { return }
            if permitted, gatewayFailure != nil, let currentDevice, let nextRoute {
                start(deviceID: currentDevice, route: nextRoute, captureMode: nextCaptureMode)
            } else {
                captureMode = nextCaptureMode
                state = .off
            }
            return
        }
        guard permitted, currentDevice == deviceID else {
            stop()
            return
        }
        guard let nextRoute else { return }
        if effectiveCaptureMode(nextCaptureMode) == effectiveCaptureMode(captureMode) {
            captureMode = nextCaptureMode
            let sameRoute = route == nextRoute
            route = nextRoute
            if stream?.ownsLiveGatewayResource == true || sameRoute && (handle != nil || startup != nil || retry != nil)
            {
                return
            }
        }
        endSession()
        captureMode = nextCaptureMode
        connect(nextRoute)
    }

    private func connect(_ nextRoute: ProductScreenRoute) {
        guard isRequested, let deviceID else { return }
        route = nextRoute
        gatewayFailure = nil
        guard let executable = engineURL() else {
            giveUp(L10n.render("오디오 엔진을 찾지 못했어요."))
            return
        }
        state = .connecting
        let token = generation
        startup = Task { [weak self] in
            guard let self else { return }
            defer { if token == generation { startup = nil } }
            do {
                let acquired = try await resolve(deviceID, nextRoute)
                guard token == generation, isRequested, !Task.isCancelled else {
                    await release(acquired)
                    return
                }
                guard acquired.deviceID == deviceID else {
                    await release(acquired)
                    throw ProductError.changedDevice
                }
                lease = acquired
                let onReady: @MainActor () -> Void = { [weak self] in
                    guard let self, self.generation == token, self.isRequested else { return }
                    self.readyTimeout?.cancel()
                    self.readyTimeout = nil
                    self.state = .sharing
                    self.retryDelay = 0.5
                }
                let onTermination: @MainActor (Int32) -> Void = { [weak self] _ in
                    guard let self, self.generation == token, self.isRequested else { return }
                    self.fail(L10n.render("오디오 연결이 종료됐어요. 다시 켜 주세요."))
                }
                let launched: ExternalProcessHandle
                if let gateway = acquired.gateway {
                    let session = ScreenStreamSession(gateway: gateway) { onTermination(-1) }
                    stream = session
                    let launch = try await session.startGateway(
                        options: ScrcpyOptions(), audioOnly: true, captureMode: captureMode)
                    guard token == generation, isRequested, !Task.isCancelled else {
                        session.stop()
                        throw CancellationError()
                    }
                    launched = try await launcher.launchGatewayAudio(
                        executableURL: executable, stream: launch,
                        onReady: onReady, onTermination: onTermination)
                } else {
                    guard let sdk = acquired.androidSDK else { throw GatewayError.unsupportedProfile }
                    guard sdk >= 30 else {
                        giveUp(L10n.render("소리 공유는 Android 11 이상에서 쓸 수 있어요."))
                        return
                    }
                    launched = try await launcher.launchAudio(
                        executableURL: executable, serial: acquired.serial,
                        androidSDK: sdk, captureMode: effectiveCaptureMode(captureMode), onReady: onReady,
                        onTermination: onTermination)
                }
                guard token == generation, isRequested else {
                    launcher.terminate(launched)
                    return
                }
                handle = launched
                if state == .connecting {
                    readyTimeout = Task { [weak self, sleep] in
                        do { try await sleep(ConnectionEnginePolicy.audioReadySeconds) } catch { return }
                        guard let self, self.generation == token, self.state == .connecting else { return }
                        self.fail(L10n.render("지금은 폰 오디오를 받을 수 없어요."))
                    }
                }
            } catch {
                guard token == generation, isRequested else { return }
                let gatewayError = error as? GatewayError
                let unsupported =
                    lease?.gateway != nil
                    && (gatewayError == .unsupportedProfile
                        || captureMode == .systemOutput && gatewayError == .rejected(.permission))
                if case ProductError.changedDevice = error {
                    giveUp(error.localizedDescription)
                } else if unsupported {
                    giveUp(AudioSharePresentation.failureDetail(gatewayError, mode: captureMode))
                } else {
                    fail(error.localizedDescription)
                }
                gatewayFailure = gatewayError
            }
        }
    }

    private func giveUp(_ message: String) {
        stop()
        state = .failed(message)
    }

    private func fail(_ message: String) {
        let previousRoute = route
        endSession()
        state = .failed(message)
        guard isRequested, let previousRoute else { return }
        route = previousRoute
        let delay = retryDelay
        retryDelay = min(5, retryDelay * 2)
        retry = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard let self, self.isRequested, let route = self.route else { return }
            self.retry = nil
            self.connect(route)
        }
    }

    private func endSession() {
        generation = UUID()
        startup?.cancel()
        startup = nil
        retry?.cancel()
        retry = nil
        readyTimeout?.cancel()
        readyTimeout = nil
        stream?.stop()
        stream = nil
        if let handle { launcher.terminate(handle) }
        handle = nil
        route = nil
        if let lease {
            self.lease = nil
            let release = self.release
            Task { await release(lease) }
        }
    }
}
