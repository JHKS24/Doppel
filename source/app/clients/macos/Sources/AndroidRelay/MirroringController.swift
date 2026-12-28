import AndroidRelayCore
import AppKit
import Combine
import Foundation

enum MirroringState: Equatable {
    case idle
    case preparing
    case awaitingFrame(processID: Int32)
    case running(processID: Int32)
    case screenOff(processID: Int32)
    case problem(processID: Int32)
    case stopping

    var isActive: Bool {
        switch self {
        case .preparing, .awaitingFrame, .running, .screenOff, .problem, .stopping: true
        case .idle: false
        }
    }

    func keepsFrameOnWake(internet: Bool, capture: ScreenFirstFramePolicy.Action?) -> Bool {
        guard case .running = self else { return false }
        return internet && capture == .ready
    }

    var hasScreen: Bool {
        switch self {
        case .running, .screenOff: true
        default: false
        }
    }

    var label: String {
        switch self {
        case .idle: L10n.render("화면 시작")
        case .preparing: L10n.render("폰에 연결 중")
        case .awaitingFrame: L10n.render("첫 화면을 기다리는 중 (최대 \(MirrorTiming.firstFrameSeconds)초)")
        case .running, .screenOff, .problem: L10n.render("화면 종료")
        case .stopping: L10n.render("종료 중")
        }
    }

    var statusLabel: String {
        switch self {
        case .idle: L10n.render("꺼짐")
        case .preparing: L10n.render("폰에 연결 중")
        case .awaitingFrame: L10n.render("첫 화면을 기다리는 중 (최대 \(MirrorTiming.firstFrameSeconds)초)")
        case .running: L10n.render("폰 화면 표시 중")
        case .screenOff: L10n.render("폰 화면이 꺼져 있어요")
        case .problem: L10n.render("폰 화면을 받지 못했어요")
        case .stopping: L10n.render("종료 중")
        }
    }
}

@MainActor
final class MirroringController: ObservableObject {
    var onKeyboardLanguageSyncChanged: ((Bool) -> Void)?
    private var launchedKeyboardMode: ScrcpyKeyboardMode?
    var keyboardLanguageWindow: KeyboardLanguageSync.Window? {
        guard options.keyboardLanguageSync, !options.viewOnlyProjection, streamSession?.viewOnlyProjection != true,
            launchedKeyboardMode == .uhid, let handle, case .running = state,
            let owner = keyboardLanguageOwner, owner.handle == handle.id,
            owner.deviceID == connection.currentMainDeviceID,
            owner.developer == developerADBModeEnabled,
            let launcher = launcher as? ExternalLauncher, launcher.isRunning(handle),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == handle.processID
        else { return nil }
        return .init(
            id: handle.id, device: owner.deviceID,
            toggle: { [weak self, weak launcher] in
                guard let self, let launcher, self.keyboardLanguageWindow?.id == handle.id else {
                    throw MirrorCommandFailure.closed
                }
                try launcher.switchKeyboardLanguage(handle)
            })
    }
    var onRecordedUnlockWindowChanged: (() -> Void)?
    var onRecordedUnlockReceipt: ((UUID, RecordedUnlockPacket?) -> Void)?
    var recordedUnlockWindow: RecordedUnlockWindow? {
        guard let handle, case .running = state, let owner = recordedUnlockOwner,
            owner.handle == handle.id, owner.deviceID == connection.currentMainDeviceID,
            !developerADBModeEnabled,
            let launcher = launcher as? ExternalLauncher, launcher.isRunning(handle),
            !options.viewOnlyProjection, options.mouseMode == .sdk,
            streamSession?.viewOnlyProjection != true, streamSession?.usesPredecodedVideo != true
        else { return nil }
        let deviceID = owner.deviceID
        return .init(
            openID: requestID, ownerID: handle.id, deviceID: deviceID, foreignServer: owner.foreignServer,
            send: { [weak self, weak launcher] packet in
                guard let self, let launcher else { throw RecordedUnlockFailure.disconnected }
                if packet.op != .end {
                    guard self.handle == handle, self.connection.currentMainDeviceID == deviceID,
                        case .running = self.state
                    else { throw RecordedUnlockFailure.disconnected }
                }
                try launcher.sendRecordedUnlock(packet, to: handle)
            })
    }
    var onDarknessChanged: ((MirrorDarkness) -> Void)?
    private var darkness: MirrorDarkness = .lit
    private var reportedDarkness: MirrorDarkness = .lit
    private func reportDarkness(repeating: Bool = false) {
        var current = MirrorDarkness.lit
        if case .running = state { current = darkness }
        guard repeating || current != reportedDarkness else { return }
        reportedDarkness = current
        onDarknessChanged?(current)
    }
    var secureButtonWindow: SecureButtonGuide.Window? {
        guard case .running = state, let handle, launcher.isRunning(handle),
            !options.viewOnlyProjection, streamSession?.viewOnlyProjection != true,
            let owner = keyboardLanguageOwner, owner.handle == handle.id,
            owner.deviceID == connection.currentMainDeviceID,
            owner.developer == developerADBModeEnabled, launcher is any MirrorSecureButtonDrawing
        else { return nil }
        return .init(
            id: handle.id, device: owner.deviceID,
            draw: { [weak launcher] reading in
                guard let launcher = launcher as? any MirrorSecureButtonDrawing else {
                    throw MirrorCommandFailure.closed
                }
                try launcher.drawSecureButtons(reading, to: handle)
            })
    }
    var onSensitivityChanged: ((MirrorSensitivity) -> Void)?
    var controlsProvider: (() -> MirrorControlsPresentation)?
    var onToolbarLayoutChanged: ((MirrorToolbarLayout) -> Void)?
    var onCommandRequested: ((RelayControlCommand) -> Void)?
    var linkProvider: (() -> MirrorLinkPresentation?)?
    var onLinkAction: ((MirrorLinkAction) -> Void)?
    var onQualityChosen: ((Int) -> Void)?
    func republishControls() { publishMirrorUI() }
    private var controlFeedback: String?
    private var controlFeedbackTask: Task<Void, Never>?
    func showControlFeedback(_ value: String) {
        controlFeedbackTask?.cancel()
        controlFeedback = value
        publishMirrorUI()
        controlFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, self.controlFeedback == value else { return }
            self.controlFeedback = nil
            self.publishMirrorUI()
        }
    }
    let protection: ScreenProtectionController
    @Published var options = ScrcpyOptions(turnDeviceScreenOff: true) {
        didSet {
            if oldValue.turnDeviceScreenOff != options.turnDeviceScreenOff {
                protection.enabled = options.turnDeviceScreenOff
            }
            protection.setSessionPermitted(!options.viewOnlyProjection)
            if oldValue.trackpadSensitivity != options.trackpadSensitivity
                || oldValue.scrollSensitivity != options.scrollSensitivity
                || oldValue.viewOnlyProjection != options.viewOnlyProjection
            {
                publishMirrorUI()
            }
            if oldValue.keyboardLanguageSync != options.keyboardLanguageSync {
                if let handle, let launcher = launcher as? ExternalLauncher {
                    try? launcher.setKeyboardLanguageSync(options.keyboardLanguageSync, to: handle)
                }
                onKeyboardLanguageSyncChanged?(options.keyboardLanguageSync)
            }
            if oldValue.keyboardLanguageSync != options.keyboardLanguageSync || oldValue.maxSize != options.maxSize
                || oldValue.videoBitRateMbps != options.videoBitRateMbps
                || oldValue.maxFPS != options.maxFPS || oldValue.videoCodec != options.videoCodec
                || oldValue.viewOnlyProjection != options.viewOnlyProjection
            {
                qualityPreferences.save(options)
            }
        }
    }
    var helperFirstFrameAdmitted: Bool { frameAdmission.hasPresentedFrame }
    private var helperFrameVerification: (operation: String, request: UUID, owner: UUID?, admitted: Bool)?
    private var launchedOptions: ScrcpyOptions?
    func helperBeginFrameVerification(_ operation: String) {
        helperFrameVerification = (operation, requestID, nil, false)
    }
    func helperEndFrameVerification(_ operation: String) {
        if helperFrameVerification?.operation == operation { helperFrameVerification = nil }
    }
    func helperScreenObservation(
        _ operation: String, desiredQuality: HelperJSON? = nil,
        desiredTransport: MobileScreenTransport? = nil
    ) async -> HelperRecoveryObservation {
        guard let observation = helperFrameVerification, observation.operation == operation,
            observation.request == requestID, wantsScreen
        else {
            return .init(
                state: .notVerified,
                details: .object([
                    "screenHealthy": .bool(false), "effect": .string("notVerified"), "reason": .string("screenClosed"),
                ]))
        }
        guard let current = handle, launcher.isRunning(current) else { return .init(state: .pending) }
        if observation.owner != current.id {
            helperFrameVerification?.owner = current.id
            helperFrameVerification?.admitted = false
            awaitFreshRendererFrame(current)
        }
        guard helperFrameVerification?.admitted == true, streamSession?.allowsFirstFrame != false, !phoneIsScreenOff
        else { return .init(state: .pending) }
        let quality: HelperJSON
        if let active = streamSession?.quality {
            quality = .object([
                "size": .int(Int64(active.requestedSize)), "bitrate": .int(Int64(active.requestedBitrate / 1_000_000)),
                "fps": .int(Int64(active.requestedFPS)), "codec": .string(active.requestedCodec.rawValue),
            ])
        } else if let active = launchedOptions {
            quality = .object([
                "size": .int(Int64(active.maxSize)), "bitrate": .int(Int64(active.videoBitRateMbps)),
                "fps": .int(Int64(active.maxFPS)), "codec": .string(active.videoCodec.rawValue),
            ])
        } else {
            quality = .null
        }
        let route: String
        switch activeRoute {
        case .directADB: route = "directADB"
        case .googleVideo: route = "realtime"
        case .separateVideo: route = "separateVideo"
        case nil: route = "unknown"
        }
        let path = desiredTransport == nil ? nil : await streamSession?.gatewayScreenPath()
        guard helperFrameVerification?.request == requestID, wantsScreen else { return .init(state: .notVerified) }
        guard handle == current, helperFrameVerification?.owner == current.id else { return .init(state: .pending) }
        let applied: Bool
        if let desiredQuality {
            applied = quality == desiredQuality
        } else if let desiredTransport {
            switch desiredTransport {
            case .automatic, .realtime: applied = activeRoute == .googleVideo
            case .directStream: applied = activeRoute == .separateVideo && (path == .directUDP || path == .relayedUDP)
            case .relay: applied = activeRoute == .separateVideo && (path == .publicRelay || path == .localRelay)
            }
        } else {
            applied = false
        }
        return .init(
            state: applied ? .passed : .notVerified,
            details: .object([
                "screenHealthy": .bool(true), "freshFrame": .bool(true),
                "effect": .string(applied ? "verified" : "appliesNextStart"),
                "activeOptions": quality, "activeTransport": .string(route),
                "activePath": path.map { .string(String(describing: $0)) } ?? .null,
            ]))
    }
    func helperQualitySnapshot() -> SettingBundle {
        SettingBundle(
            groupID: "mac.localQuality",
            values: .object([
                "size": .int(Int64(options.maxSize)), "bitrate": .int(Int64(options.videoBitRateMbps)),
                "fps": .int(Int64(options.maxFPS)), "codec": .string(options.videoCodec.rawValue),
            ]))
    }
    func helperWriteQuality(_ desired: SettingBundle, expecting: SettingBundle) throws -> SettingBundle {
        guard helperQualitySnapshot() == expecting else { throw HelperError.conflict }
        let v = desired.values
        guard let size = v["size"].int, let bitrate = v["bitrate"].int, let fps = v["fps"].int,
            let codec = ScrcpyVideoCodec(rawValue: v["codec"].string ?? "")
        else { throw HelperError.invalid }
        var copy = options
        copy.maxSize = Int(size)
        copy.videoBitRateMbps = Int(bitrate)
        copy.maxFPS = Int(fps)
        copy.videoCodec = codec
        options = copy
        return helperQualitySnapshot()
    }
    func setScreenProtectionEnabled(_ enabled: Bool) {
        options.turnDeviceScreenOff = enabled
        protection.enabled = enabled
    }
    private let preparationDiagnostics: ProductDiagnostics
    private let qualityPreferences: MirrorQualityPreferences
    @Published private(set) var screenOffRequest: MirrorScreenOffState = .idle {
        didSet { if screenOffRequest != oldValue { publishMirrorUI() } }
    }
    private var screenOffConfirmation: Task<Void, Never>?
    private let readDisplayState: (URL, String) async throws -> MirrorDisplayState?
    @Published private(set) var state: MirroringState = .idle {
        didSet {
            reconcileFirstFrameDeadline()
            publishMirrorUI()
            onRecordedUnlockWindowChanged?()
            reportDarkness()
        }
    }
    private var screenOffRecheck: Task<Void, Never>?
    private var screenOffRecheckPaused = false
    var screenOffRecheckInterval: Duration = .seconds(2)
    private var screenOffResumes = 0
    var deviceNameProvider: (() -> String?)?
    private var launchedTransportWarning: MirrorTransportWarning?
    var transportWarning: MirrorTransportWarning? {
        if handle != nil { return launchedTransportWarning }
        if developerADBTarget != nil { return nil }
        let device = readyDevice?.local
        return .forDevice(
            device, appOwnedLANBridge: device.map { connection.isLocalBridge($0.serial) } ?? false,
            verifiedTLSRoute: device.map { connection.isVerifiedTLSRoute($0.serial) } ?? false)
    }
    private(set) var developerADBTarget: DeveloperADBScreenTarget?
    private var developerADBModeEnabled = false
    @Published private(set) var developerADBWaiting = false
    var onWakeRequested: (() async -> Void)?
    var onDrawerRequested: (() -> Void)?
    var onFileDropped: ((URL, String) -> Void)?
    let drawer: MirrorDrawerController
    private let startupWindow: any MirrorStartupPresenting
    var startupPresenter: any MirrorStartupPresenting { startupWindow }
    private var protectionChanges = Set<AnyCancellable>()
    private var recoveryAttention = MirrorRecoveryAttention()
    private var heldHandle: ExternalProcessHandle?
    private var heldOwner: UUID?
    @Published private(set) var commandFailure: MirrorCommandFailure?
    @Published private(set) var commandRecovery: MirrorCommandRecovery?
    private var commandRecoveryTask: Task<Void, Never>?
    @Published private(set) var preparationFailure: ScreenOperationFailure?
    @Published private(set) var gatewayFailure: GatewayError?
    @Published private(set) var streamQuality: MirrorStreamQuality?
    var liveBitrateCap: MirrorLiveBitrateCap? { streamSession?.liveBitrateCap }
    func setLiveBitrateCap(_ megabits: Int, for carrier: MirrorVideoCarrier) async -> Bool {
        await streamSession?.setLiveBitrateCap(megabits, for: carrier) ?? false
    }
    private func chooseQuality(_ selection: (Int) -> Int?) {
        guard let stream = streamSession, let cap = stream.liveBitrateCap, let megabits = selection(cap.megabits) else {
            return
        }
        if cap.carrier == .local { options.videoBitRateMbps = megabits } else { onQualityChosen?(megabits) }
        Task { [weak self] in
            let applied = await stream.setLiveBitrateCap(megabits, for: cap.carrier)
            guard let self, streamSession === stream else { return }
            if !applied, liveBitrateCap?.carrier != cap.carrier || liveBitrateCap?.megabits == megabits {
                showControlFeedback(L10n.render("적용됐는지 확인하지 못했어요"))
            } else {
                publishMirrorUI()
            }
        }
    }
    private var qualityPublication: Task<Void, Never>?
    private var qualityPublishedAt: ContinuousClock.Instant?
    @Published private(set) var decoderSelection: MirrorDecoderSelection?
    @Published private(set) var streamFailure: GoogleScreenFailureReason?
    private var engineUIReady = false
    private var phoneWakes = 0
    private var lastUIPayload: MirrorUIPayload?
    private var lastUIHandle: ExternalProcessHandle?
    private var lastHeldUIPayload: MirrorUIPayload?
    private var lastHeldUIHandle: ExternalProcessHandle?
    private var presentationCache = MirrorPresentationCache()

    var startupTitle: String {
        MirrorWindowTitle.make(name: deviceNameProvider?(), model: readyDevice?.model, covering: false)
    }

    private var canControlPhone: Bool { streamSession?.viewOnlyProjection != true && !options.viewOnlyProjection }

    private var uiPayload: MirrorUIPayload {
        let waiting: Bool
        if case .awaitingFrame = state { waiting = !frameAdmission.hasPresentedFrame } else { waiting = false }
        var payload = presentationCache.resolve(
            MirrorPresentationInput(
                name: deviceNameProvider?(), model: readyDevice?.model,
                presentation: developerADBWaiting
                    ? .connecting : .resolve(state: state, recovering: recoveryAttention.recovering),
                covering: protection.phase == .protected,
                canCover: protection.hasOwners && protection.phase != .restoring
                    && (protection.phase != .preparing || protection.openingFailure != nil),
                canUndo: protection.canUndoWakeRelease,
                detail: developerADBWaiting
                    ? L10n.render("무선 디버깅 연결 대기") : (screenRecoveryWaitingLabel ?? protection.explanation),
                waitForFrame: waiting,
                status: .current(
                    freshFrame: !wakeOnNextStart, streamFailure: streamFailure, protection: protection,
                    internetScreen: gatewayTarget?.internet == true, transportWarning: transportWarning,
                    screenOff: screenOffRequest)))
        payload.drawerFit = drawer.fit
        payload.controls = controlsProvider?() ?? MirrorControlsPresentation()
        payload.link = linkProvider?()
        payload.wakes = phoneWakes
        payload.trackpadSensitivity = options.trackpadSensitivity
        payload.wheelSensitivity = options.scrollSensitivity
        payload.canControl = canControlPhone
        if !payload.canControl {
            payload.controls.commands = payload.controls.commands.mapValues { _ in "unsupported" }
        }
        let viewOnly = payload.canControl ? nil : L10n.render("폰에서 허용한 화면, 보기 전용, 원격 조작 없음")
        let notices = [controlFeedback, viewOnly].compactMap { $0 }
        if !notices.isEmpty { payload.notice = notices.joined(separator: "\n") }
        payload.receivedFPSFromHost = streamSession != nil
        payload.receivedFPS = streamSession?.quality?.receivedFPS
        payload.receivedFPSObservedAt = streamSession?.quality?.receivedFPSObservedAt
        payload.quality = liveBitrateCap.map { MirrorQualityMenu.live($0, quality: streamSession?.quality) }
        return payload
    }
    var ownsLiveGatewayResource: Bool {
        guard let handle, launcher.isRunning(handle) else { return false }
        return streamSession?.ownsLiveGatewayResource == true
    }
    var ownsLiveScreenResource: Bool {
        guard let handle, launcher.isRunning(handle) else { return false }
        return directADBSerial != nil || streamSession?.ownsLiveGatewayResource == true
    }
    func refreshPresentation() { publishMirrorUI() }
    private func publishMirrorUI() {
        let payload = uiPayload
        if let heldHandle, heldHandle != handle, launcher.isRunning(heldHandle) {
            var heldPayload = payload
            heldPayload.holdLastFrame = true
            sendMirrorUI(heldPayload, to: heldHandle)
        }
        if let handle { sendMirrorUI(payload, to: handle) }
        let presentation: MirrorPresentationState =
            developerADBWaiting ? .connecting : .resolve(state: state, recovering: recoveryAttention.recovering)
        if startupWindow.state != presentation { startupWindow.state = presentation }
    }
    private func sendMirrorUI(_ payload: MirrorUIPayload, to handle: ExternalProcessHandle) {
        if handle == heldHandle {
            if handle != lastHeldUIHandle || payload != lastHeldUIPayload {
                lastHeldUIHandle = handle
                lastHeldUIPayload = payload
                launcher.sendMirrorUIState(payload, to: handle)
            }
            return
        }
        if handle != lastUIHandle || payload != lastUIPayload {
            lastUIHandle = handle
            lastUIPayload = payload
            launcher.sendMirrorUIState(payload, to: handle)
        }
    }
    private func receiveUI(_ event: MirrorUIEvent, request: UUID, owner: UUID? = nil) {
        if case .screenshotSaved(let saved) = event, request != requestID || owner != generation {
            if saved {
                activity.note(L10n.render("스크린샷을 Mac에 저장했어요"))
            } else {
                activity.report(CocoaError(.fileWriteUnknown), message: L10n.render("스크린샷을 저장하지 못했어요"))
            }
            return
        }
        guard request == requestID else { return }
        let owner = owner ?? generation
        if owner != generation {
            let forwardsToCurrent: Bool
            switch event {
            case .action(.wake), .action(.retry), .action(.cover), .action(.coverUndo), .link:
                forwardsToCurrent = true
            default: forwardsToCurrent = false
            }
            if forwardsToCurrent {
                guard owner == heldOwner, let heldHandle, launcher.isRunning(heldHandle) else { return }
                receiveUI(event, request: request, owner: generation)
                return
            }
            guard drawer.isOwned(by: owner) else { return }
            switch event {
            case .frame(let frame): drawer.follow(frame, owner: owner)
            case .action(.drawer): onDrawerRequested?()
            case .action(.hidden): drawer.hide()
            case .action(.shown): drawer.restore()
            case .action(.raised): drawer.raise()
            case .action(.cover), .action(.coverUndo), .action(.retry):
                receiveUI(event, request: request, owner: generation)
            default: break
            }
            return
        }
        switch event {
        case .sensitivity(let sensitivity):
            guard sensitivity.isValid else { return }
            onSensitivityChanged?(sensitivity)
        case .frame(let frame): drawer.follow(frame, owner: owner)
        case .toolbarLayout(let layout): onToolbarLayoutChanged?(layout)
        case .command(.screenWake): receiveUI(.action(.wake), request: request, owner: owner)
        case .command(let command): if canControlPhone { onCommandRequested?(command) }
        case .link(let action): onLinkAction?(action)
        case .quality(let megabits): chooseQuality { _ in megabits }
        case .qualityStep(let step): chooseQuality(step.next)
        case .screenshotSaved: break
        case .fileDrop(let url):
            guard case .running = state, canControlPhone,
                let device = recoveryIntent.deviceID, device == connection.currentMainDeviceID
            else { return }
            onFileDropped?(url, device)
        case .action(let action):
            switch action {
            case .ready:
                guard !engineUIReady else { return }
                engineUIReady = true
                startupWindow.hide()
                reconcileFirstFrame()
                publishMirrorUI()
            case .cover:
                guard canControlPhone else { return }
                if protection.phase == .preparing, protection.openingFailure != nil {
                    protection.retry()
                    return
                }
                guard protection.phase != .preparing && protection.phase != .restoring else { return }
                if protection.phase == .protected {
                    protection.releaseForLocalUse()
                } else if protection.hasOwners {
                    protection.requestForSession()
                }
            case .coverUndo: if canControlPhone { protection.undoWakeRelease() }
            case .wake:
                Task { [weak self] in
                    guard let self, request == requestID, canControlPhone else { return }
                    if let onWakeRequested { await onWakeRequested() } else { await wake() }
                }
            case .retry:
                if canRetryCapture, handle != nil {
                    retryCapture()
                } else {
                    resetPreparationAttempts()
                    onExplicitPreparationRetry?()
                    suspendForRecovery(preservingProtection: protection.beginHandoff())
                    onRecoveryRequested?()
                }
            case .drawer: onDrawerRequested?()
            case .recovering: transportTerminated()
            case .frameReady:
                if frameEvidenceTicket == nil { frameAdmission.hasPresentedFrame = true }
                reconcileFirstFrame()
            case .screenOff: if canControlPhone { confirmScreenOff() }
            case .hidden: drawer.hide()
            case .shown: drawer.restore()
            case .raised: drawer.raise()
            case .lit:
                darkness = .lit
                reportDarkness(repeating: true)
            case .darkened:
                darkness = .partly
                reportDarkness(repeating: true)
            case .blacked:
                darkness = .wholly
                reportDarkness(repeating: true)
            }
        }
    }
    private func beginRecoveryPresentation() {
        if recoveryAttention.begin() { NSApp?.requestUserAttention(.informationalRequest) }
        if let handle, launcher.isRunning(handle) {
            var payload = uiPayload
            payload.holdLastFrame = true
            sendMirrorUI(payload, to: handle)
        } else if heldHandle.map({ launcher.isRunning($0) }) != true, wantsScreen {
            startupWindow.state = .reconnecting
            startupWindow.show(title: startupTitle, activate: false)
        }
    }
    @Published private(set) var recoveryIntent = ScreenRecoveryIntent()
    var wantsScreen: Bool { recoveryIntent.isRequested }
    private(set) var requestID = UUID() {
        didSet {
            controlFeedbackTask?.cancel()
            controlFeedbackTask = nil
            controlFeedback = nil
        }
    }
    var onScreenClosed: (() -> Void)?
    var onScreenReady: (() -> Void)?
    var onRestorationIntentChanged: (() -> Void)?
    var phoneIsScreenOff: Bool {
        if case .screenOff = state { return true }
        return streamSession?.captureState == .screenOff
    }
    private var screenRecoveryWaitingLabel: String? { nil }
    func carrierChanged() { streamSession?.requestCarrierKeyframe() }
    private(set) var closeReason: MirrorCloseReason = .user
    var onRecoveryRequested: (() -> Void)?
    var onExplicitPreparationRetry: (() -> Void)?
    private var preparationRecovery = ScreenStreamRecovery()
    private var preparationRetry: Task<Void, Never>?
    private var preparationIsPermanent = false
    private var preparationTornDown = false
    var preparationClock: () -> TimeInterval = { [start = ContinuousClock.now] in start.duration(to: .now) / .seconds(1)
    }
    var preparationSleep: @MainActor (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }
    private var wakeOnNextStart = true

    func resetPreparationAttempts() {
        preparationRetry?.cancel()
        preparationRetry = nil
        preparationRecovery.reset()
        preparationFailure = nil
        preparationIsPermanent = false
        gatewayFailure = nil
    }
    var canAutomaticallyPrepare: Bool {
        !preparationIsPermanent && !preparationRecovery.exhausted
            && (preparationFailure == nil
                || preparationFailure?.offersConnectionRepair == true || preparationFailure == .notConnected)
    }
    var canRetryTornDownPreparation: Bool {
        wantsScreen && state == .problem(processID: 0) && preparationTornDown
            && canAutomaticallyPrepare && commandFailure == nil
            && handle == nil && streamSession == nil
    }
    var blocksAutomaticPreparation: Bool { state.isActive && !canRetryTornDownPreparation }
    func refreshTransientPreparationAttempts() {
        guard !preparationIsPermanent,
            preparationFailure == nil || preparationFailure?.offersConnectionRepair == true
                || preparationFailure == .notConnected
        else { return }
        resetPreparationAttempts()
    }

    func prepareConnectionRepair() {
        guard wantsScreen else { return }
        resetPreparationAttempts()
        commandRecoveryTask?.cancel()
        commandRecoveryTask = nil
        commandFailure = nil
        commandRecovery = nil
        streamFailure = nil
        suspendForRecovery(preservingProtection: protection.beginHandoff())
    }
    func requestOpen(deviceID: String, restoring: Bool = false) {
        resetPreparationAttempts()
        requestID = UUID()
        streamFailure = nil
        preparationFailure = nil
        commandFailure = nil
        commandRecovery = nil
        commandRecoveryTask?.cancel()
        commandRecoveryTask = nil
        recoveryAttention.finish()
        engineUIReady = false
        wakeOnNextStart = !restoring
        if !options.viewOnlyProjection {
            protection.prepareForOpening(respectingPreference: true)
            options.turnDeviceScreenOff = protection.enabled
        }
        recoveryIntent.request(deviceID: deviceID)
        onRestorationIntentChanged?()
        startupWindow.state = .connecting
        startupWindow.show(title: startupTitle, activate: !restoring)
    }
    func presentWindow() {
        if let handle {
            launcher.activate(handle)
        } else if let heldHandle {
            launcher.activate(heldHandle)
        } else if wantsScreen {
            startupWindow.show(title: startupTitle, activate: true)
        }
    }
    func resumeIfRequested(deviceID: String) async {
        if developerADBModeEnabled && developerADBTarget == nil { return }
        guard canAutomaticallyPrepare, preparationRecovery.delay(now: preparationClock()) == 0 else { return }
        guard recoveryIntent.canResume(deviceID: deviceID, connected: true, permitted: true) else { return }
        await start()
    }
    func prepareForRecovery(deviceID: String, prepare: () async throws -> Void) async throws {
        guard canAutomaticallyPrepare, preparationRecovery.delay(now: preparationClock()) == 0 else {
            throw ScreenStreamWaiting()
        }
        let request = requestID
        let token = generation
        do {
            try await prepare()
            try Task.checkCancellation()
            guard request == requestID, token == generation,
                recoveryIntent.canResume(deviceID: deviceID, connected: true, permitted: true)
            else {
                throw CancellationError()
            }
        } catch {
            if request == requestID, token == generation, !Task.isCancelled,
                !(error is CancellationError), !(error is ScreenStreamWaiting)
            {
                failPreparation(error)
            }
            throw error
        }
    }

    private func setPreparationFailure(_ error: Error) {
        preparationFailure = .classify(error)
        gatewayFailure = error as? GatewayError
        let failure = ConnectionFailure.classify(error)
        preparationIsPermanent = failure.isPermanent || failure == .permission || failure == .replay
    }
    private func failPreparation(_ error: Error) {
        setPreparationFailure(error)
        engineUIReady = false
        stop(preservingIntent: true)
        if let heldHandle {
            launcher.terminate(heldHandle)
            self.heldHandle = nil
            heldOwner = nil
        }
        preparationTornDown = true
        state = .problem(processID: 0)
        startupWindow.state = .stalled
        startupWindow.show(title: startupTitle, activate: false)
        preparationRecovery.failed(now: preparationClock())
        schedulePreparationRetry()
    }
    private func schedulePreparationRetry() {
        guard !Task.isCancelled, wantsScreen, canAutomaticallyPrepare else { return }
        let request = requestID
        let token = generation
        let device = connection.currentMainDeviceID
        let delay = preparationRecovery.delay(now: preparationClock())
        let sleep = preparationSleep
        preparationRetry?.cancel()
        preparationRetry = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard let self, !Task.isCancelled, requestID == request, generation == token,
                connection.currentMainDeviceID == device, wantsScreen,
                canAutomaticallyPrepare
            else { return }
            preparationRetry = nil
            onRecoveryRequested?()
        }
    }

    func suspendForRecovery(preservingProtection: Bool = false, reason: GoogleScreenFailureReason? = nil) {
        if !canAutomaticallyPrepare, preparationFailure != nil { return }
        if let reason = reason ?? streamSession?.failureReason { streamFailure = reason }
        if wantsScreen { beginRecoveryPresentation() }
        stop(preservingIntent: true, preservingProtection: preservingProtection)
    }

    func suspendRelayForRecovery(deviceID: String?) {
        guard let deviceID, connection.currentMainDeviceID == deviceID,
            recoveryIntent.canResume(deviceID: deviceID, connected: true, permitted: true),
            gatewayTarget?.deviceID == deviceID
                || (gatewayTarget == nil && relayOptions?.serial != nil
                    && relayOptions?.serial == connection.selectedDevice?.serial)
        else { return }
        suspendForRecovery(preservingProtection: protection.beginHandoff())
    }

    private let connection: any MirrorConnectionProviding
    private let activity: ActivityCenter
    private let runner: any CommandRunning
    private let launcher: any MirrorEngineLaunching
    private var handle: ExternalProcessHandle?
    private var keyboardLanguageOwner: (handle: UUID, deviceID: String, developer: Bool)?
    private var recordedUnlockOwner: (handle: UUID, deviceID: String, serial: String, foreignServer: Bool)?
    private var generation = UUID()
    private var firstFrameTimeout: Task<Void, Never>?
    private var firstFrameBudget: MirrorFirstFrameBudget?
    @Published private(set) var visibleVideoActivity: NSObjectProtocol?
    private var directVideoPaused = false
    private var videoIsPaused: Bool { streamSession?.videoIsPaused ?? directVideoPaused }
    private let firstFrameSleep: @Sendable (TimeInterval) async throws -> Void
    private var frameAdmission = MirrorFrameAdmission()
    private var frameEvidenceTicket: UUID?
    var prepareRelayStream: ((String) async throws -> (ScreenStreamSession, ScreenStreamSession.Launch)?)?
    var prepareAdditionalStream: ((ScrcpyOptions) async throws -> (ScreenStreamSession, ScreenStreamSession.Launch))?
    var gatewayUtility: ((GatewayUtility, String) async throws -> GatewayUtilityResult)?
    var phoneInteractive: (() -> Bool?)?
    static func phoneAwake(displayAwake: Bool?, interactive: Bool?) -> Bool? { displayAwake ?? interactive }
    private var gatewayTarget: (deviceID: String, model: String?, internet: Bool)?
    var preparedGatewayDeviceID: String? { gatewayTarget?.deviceID }
    func waitForDeveloperADB() {
        developerADBModeEnabled = true
        developerADBTarget = nil
        developerADBWaiting = true
        clearGatewayTarget()
        startupWindow.state = .connecting
        publishMirrorUI()
    }
    func useDeveloperADBTarget(_ target: DeveloperADBScreenTarget) {
        developerADBModeEnabled = true
        developerADBTarget = target
        developerADBWaiting = false
        clearGatewayTarget()
    }
    func clearDeveloperADBTarget() {
        developerADBModeEnabled = false
        developerADBTarget = nil
        developerADBWaiting = false
    }
    func useGatewayTarget(deviceID: String, model: String?, options: ScrcpyOptions, internet: Bool = true) {
        gatewayTarget = (deviceID, model, internet)
        useRelayOptions(gatewayOptions(options, internet: internet), serial: "gateway:" + deviceID)
    }
    func gatewayOptions(_ internetProfile: ScrcpyOptions, internet: Bool = true) -> ScrcpyOptions {
        var profile = internetProfile
        profile.gatewayLocalBitRateMbps = options.videoBitRateMbps
        profile.viewOnlyProjection = options.viewOnlyProjection
        guard !internet else { return profile }
        profile.maxSize = options.maxSize
        profile.maxFPS = options.maxFPS
        profile.videoCodec = options.videoCodec
        return profile
    }
    private enum LaunchedQuality { case local, internet, gateway(internet: Bool) }
    private var launchedQuality = LaunchedQuality.local
    var openedWithInternetQuality: Bool {
        switch launchedQuality {
        case .local: return false
        case .internet: return true
        case .gateway(let internet): return internet
        }
    }
    func savedQualityForOpenScreen(internet profile: ScrcpyOptions) -> ScrcpyOptions {
        switch launchedQuality {
        case .local: return options
        case .internet: return profile
        case .gateway(let internet):
            var saved = gatewayOptions(profile, internet: internet)
            if streamQuality?.liveBitrateCap?.carrier == .local {
                saved.videoBitRateMbps = min(20, options.videoBitRateMbps)
            }
            return saved
        }
    }
    func clearGatewayTarget() {
        if let target = gatewayTarget { clearRelayOptions(serial: "gateway:" + target.deviceID) }
        gatewayTarget = nil
    }
    private var streamSession: ScreenStreamSession?
    private var inputRelease: Task<Void, Never>?
    private func retireStream() {
        guard let streamSession else { return }
        streamSession.stop()
        self.streamSession = nil
        guard let release = streamSession.inputRelease else { return }
        inputRelease = release
        Task {
            await release.value
            if inputRelease == release { inputRelease = nil }
        }
    }
    func finishInputRelease() async { await inputRelease?.value }
    func closeHeldInput() -> Task<Void, Never>? {
        if streamSession?.holdsInput == true { stop() }
        return inputRelease
    }
    private(set) var directADBSerial: String?
    @Published private(set) var activeRoute: MirrorActiveRoute?
    private var relayOptions: (serial: String, value: ScrcpyOptions)?

    func useRelayOptions(_ value: ScrcpyOptions, serial: String) {
        relayOptions = (serial, value)
    }

    func clearRelayOptions(serial: String) {
        if relayOptions?.serial == serial { relayOptions = nil }
    }

    init(
        connection: any MirrorConnectionProviding,
        activity: ActivityCenter,
        runner: any CommandRunning = LiveCommandRunner(),
        launcher: any MirrorEngineLaunching = ExternalLauncher(),
        startupWindow: any MirrorStartupPresenting = MirrorStartupWindow(),
        drawer: MirrorDrawerController = MirrorDrawerController(),
        protection: ScreenProtectionController = ScreenProtectionController(),
        defaults: UserDefaults = .standard,
        preparationDiagnostics: ProductDiagnostics = .shared,
        readDisplayState: @escaping (URL, String) async throws -> MirrorDisplayState? = MirrorScreenPower.read,
        firstFrameSleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.connection = connection
        self.preparationDiagnostics = preparationDiagnostics
        self.firstFrameSleep = firstFrameSleep
        self.activity = activity
        self.runner = runner
        self.launcher = launcher
        self.startupWindow = startupWindow
        self.drawer = drawer
        self.protection = protection
        qualityPreferences = MirrorQualityPreferences(defaults: defaults)
        self.readDisplayState = readDisplayState
        let initialGuardPreference = protection.enabled
        options = qualityPreferences.load()
        if let launcher = launcher as? ExternalLauncher {
            launcher.onRecordedUnlock = { [weak self] handle, packet in
                self?.onRecordedUnlockReceipt?(handle.id, packet)
            }
            launcher.onDecoderSelection = { [weak self] owned, selection in
                guard let self, handle == owned else { return }
                decoderSelection = selection
            }
            launcher.onCommandFailure = { [weak self] owned, reason in
                self?.rendererCommandFailed(owned, reason: reason)
            }
        }
        self.options.turnDeviceScreenOff = initialGuardPreference
        protection.setSessionPermitted(!options.viewOnlyProjection)
        startupWindow.action = { [weak self] action in
            guard let self else { return }
            receiveUI(.action(action), request: requestID)
        }
        startupWindow.onClose = { [weak self] in self?.stop() }
        drawer.onFitChanged = { [weak self] in self?.publishMirrorUI() }
        protection.uiPublication.changes.sink { [weak self] _ in
            Task { @MainActor in self?.publishMirrorUI() }
        }.store(in: &protectionChanges)
        DistributedNotificationCenter.default().publisher(for: AppLanguagePreference.changedNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.publishMirrorUI() }
            }.store(in: &protectionChanges)
    }

    func toggle() async {
        if state.isActive {
            stop()
        } else {
            resetPreparationAttempts()
            onExplicitPreparationRetry?()
            await start()
        }
    }

    @discardableResult func wake() async -> PhoneWakeOutcome? {
        guard let device = readyDevice else {
            activity.reportPhoneWake(.failed(.notConnected))
            return .failed(.notConnected)
        }
        var result: PhoneWakeOutcome?
        let released = protection.releaseForWake()
        let request = requestID
        await activity.perform(L10n.render("폰 화면을 켜는 중")) {
            do {
                await self.protection.waitForReleasePowerBeforeWake()
                guard !Task.isCancelled, request == self.requestID, self.readyDevice?.serial == device.serial else {
                    return
                }
                let outcome: PhoneWakeOutcome
                if self.streamSession?.isGateway == true || self.gatewayTarget != nil {
                    guard let utility = self.gatewayUtility else { throw GatewayError.closed }
                    let accepted = try await utility(.wake, device.serial)
                    guard accepted.requested else { throw GatewayError.closed }
                    let observed = try? await utility(.displayState, device.serial)
                    outcome = observed?.state == .on ? .confirmed : .requested
                } else {
                    guard let adbURL = self.connection.tool(.adb).executableURL else {
                        throw MirroringError.deviceUnavailable
                    }
                    _ = try await self.client(adbURL).wakeAndPresentKeyguard(serial: device.serial)
                    let observed = try? await self.readDisplayState(adbURL, device.serial)
                    outcome = observed == .on ? .confirmed : .requested
                }
                guard request == self.requestID, self.readyDevice?.serial == device.serial else { return }
                self.phoneDidWake()
                self.protection.offerWakeUndo(release: released, outcome: outcome)
                self.activity.reportPhoneWake(outcome)
                result = outcome
            } catch {
                guard request == self.requestID else { return }
                let outcome = PhoneWakeOutcome.failed(.classify(error))
                self.activity.reportPhoneWake(outcome)
                result = outcome
            }
        }
        return result
    }

    func wakeForApplication(_ wake: () async throws -> PhoneWakeOutcome) async throws {
        guard case .screenOff = state else { return }
        let token = generation
        let result: Result<PhoneWakeOutcome, Error>
        do { result = .success(try await wake()) } catch { result = .failure(error) }
        guard !Task.isCancelled, generation == token, case .screenOff = state else { return }
        if case .failed = try result.get() { throw MirroringError.deviceUnavailable }
        phoneDidWake()
    }

    func phoneDidWake() {
        screenOffConfirmation?.cancel()
        screenOffRequest = .idle
        guard let current = handle else { return }
        phoneWakes += 1
        if state.keepsFrameOnWake(internet: openedWithInternetQuality, capture: streamSession?.captureState) {
            publishMirrorUI()
            return
        }
        frameAdmission.hasPresentedFrame = false
        state = .awaitingFrame(processID: current.processID)
        awaitFreshRendererFrame(current)
        streamSession?.phoneWakeRequested()
        do { try launcher.refreshCapture(current) } catch {
            rendererCommandFailed(current, reason: (error as? MirrorCommandFailure) ?? .writeFailed)
        }
        armFirstFrameTimeout(token: generation, current: current)
    }

    var canRotate: Bool {
        guard case .running = state, let handle, readyDevice != nil else { return false }
        return launcher.isRunning(handle)
    }

    func rotate() {
        guard canRotate, let handle else { return }
        do {
            try launcher.rotateDevice(handle)
            activity.update(L10n.render("폰 화면 회전을 요청했어요"))
        } catch {
            if let reason = error as? MirrorCommandFailure { rendererCommandFailed(handle, reason: reason) }
            activity.report(error)
        }
    }

    var protectionSettingsTarget: (adbURL: URL, serial: String)? {
        guard let device = readyDevice?.local,
            let url = developerADBTarget?.adbURL ?? connection.tool(.adb).executableURL
        else { return nil }
        return (url, device.serial)
    }

    func openProtectionSettings() async {
        guard let target = protectionSettingsTarget else {
            activity.report(MirroringError.deviceUnavailable)
            return
        }
        do {
            let result = try await runner.run(
                executableURL: target.adbURL,
                arguments: [
                    "-s", target.serial, "shell", "am", "start", "-n",
                    RelayIdentity.current.companionComponent("guard.GuardSettingsActivity"),
                ])
            guard result.exitCode == 0 else { throw ScreenGuardError.unavailable }
            presentWindow()
        } catch { activity.report(error) }
    }

    func stop(
        preservingIntent: Bool = false, preservingProtection: Bool = false,
        reason: MirrorCloseReason = .user
    ) {
        preparationRetry?.cancel()
        preparationRetry = nil
        preparationTornDown = false
        qualityPublication?.cancel()
        qualityPublication = nil
        screenOffConfirmation?.cancel()
        screenOffConfirmation = nil
        screenOffRequest = .idle
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        if preservingIntent && wantsScreen { beginRecoveryPresentation() }
        if !preservingIntent {
            developerADBTarget = nil
            developerADBWaiting = false
            streamFailure = nil
            preparationFailure = nil
            preparationIsPermanent = false
            commandRecoveryTask?.cancel()
            commandRecoveryTask = nil
            commandRecovery = nil
            commandFailure = nil
            recoveryAttention.finish()
            startupWindow.hide()
            drawer.close()
            if let heldHandle {
                launcher.terminate(heldHandle)
                self.heldHandle = nil
                heldOwner = nil
            }
        }
        let retiringFrameWasPresented = frameAdmission.hasPresentedFrame
        frameAdmission.hasPresentedFrame = false
        if !preservingIntent {
            frameEvidenceTicket = nil
            closeReason = reason
            if reason == .deviceChanged, activity.phoneWakeOutcome != nil { activity.acknowledgeError() }
            requestID = UUID()
            recoveryIntent.cancel()
            if reason != .applicationQuit { onRestorationIntentChanged?() }
            onScreenClosed?()
        }
        let retiringOwner = generation
        generation = UUID()
        directADBSerial = nil
        activeRoute = nil
        retireStream()
        guard let current = handle else {
            state = .idle
            if !preservingIntent { protection.cancelUnownedHandoff(reason: reason) }
            return
        }
        protection.detach(
            owner: current.id, preservingForHandoff: preservingProtection,
            reason: preservingIntent ? .recovery : reason)
        handle = nil
        state = .idle
        if preservingIntent && wantsScreen && (retiringFrameWasPresented || heldHandle == nil)
            && launcher.isRunning(current)
        {
            if let heldHandle { launcher.terminate(heldHandle) }
            heldHandle = current
            heldOwner = retiringOwner
        } else {
            launcher.terminate(current)
        }
        if !preservingIntent { activity.update(L10n.render("폰 화면을 닫았어요")) }
    }

    private func observedDisplayState(_ serial: String) async -> MirrorDisplayState? {
        if streamSession?.isGateway == true {
            let result = try? await gatewayUtility?(.displayState, serial)
            return result?.state.flatMap { MirrorDisplayState(rawValue: $0.rawValue) }
        }
        guard let adbURL = connection.tool(.adb).executableURL else { return nil }
        return try? await readDisplayState(adbURL, serial)
    }

    private func reconcileScreenOffRecheck() {
        let resume = screenOffRecheckPaused
        screenOffRecheckPaused = videoIsPaused && phoneIsScreenOff
        guard !screenOffRecheckPaused, case .screenOff(let processID) = state, let current = handle,
            current.processID == processID,
            let device = readyDevice
        else {
            screenOffRecheck?.cancel()
            screenOffRecheck = nil
            return
        }
        guard screenOffRecheck == nil else { return }
        let request = requestID
        let first = screenOffRecheckInterval * (1 << min(screenOffResumes, 4))
        let longest = max(first, screenOffRecheckInterval * 4)
        screenOffRecheck = Task { [weak self] in
            var interval = resume ? .zero : first
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                interval = interval == .zero ? first : min(interval * 2, longest)
                guard let self, request == requestID, handle == current, case .screenOff = state else { return }
                let sleepRequest = screenOffRequest.requestID
                let observed = await observedDisplayState(device.serial)
                guard !Task.isCancelled, request == requestID, handle == current, case .screenOff = state else {
                    return
                }
                if observed?.asleep == true, let sleepRequest, sleepRequest == screenOffRequest.requestID {
                    let confirmed = screenOffRequest.confirmingDisplayOff()
                    if confirmed != screenOffRequest {
                        screenOffConfirmation?.cancel()
                        screenOffConfirmation = nil
                        screenOffRequest = confirmed
                        protection.releaseForScreenOff()
                    }
                }
                guard MirrorScreenOffRecheck.resumes(observed) else { continue }
                screenOffRecheck = nil
                screenOffResumes += 1
                activity.update(L10n.render("화면 연결을 다시 확인하고 있어요."))
                phoneDidWake()
                return
            }
        }
    }

    private func confirmScreenOff() {
        screenOffConfirmation?.cancel()
        let id = UUID()
        let request = requestID
        screenOffRequest = .requested(id)
        guard let current = handle, let device = readyDevice else {
            screenOffRequest = .failed(id, .unavailable)
            return
        }
        screenOffConfirmation = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<12 {
                let observed = await observedDisplayState(device.serial)
                guard !Task.isCancelled, requestID == request, handle == current,
                    screenOffRequest == .requested(id), readyDevice?.serial == device.serial
                else { return }
                if observed?.asleep == true {
                    screenOffRequest = .confirmed(id)
                    protection.releaseForScreenOff()
                    state = .screenOff(processID: current.processID)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            screenOffRequest = .failed(id, .unconfirmed)
        }
    }

    func windowClosed(request: UUID) {
        guard request == requestID else { return }
        stop()
        Task { await ProductDiagnostics.shared.record("screen.userClosed") }
    }

    private func start() async {
        guard !blocksAutomaticPreparation else { return }
        preparationRetry?.cancel()
        preparationRetry = nil
        preparationTornDown = false
        commandFailure = nil
        commandRecovery = nil
        preparationFailure = nil
        preparationIsPermanent = false
        commandRecoveryTask?.cancel()
        commandRecoveryTask = nil
        qualityPublication?.cancel()
        qualityPublication = nil
        qualityPublishedAt = nil
        decoderSelection = nil
        streamQuality = nil
        guard let device = readyDevice else {
            preparationDiagnostics.recordScreenPreparationFailure(MirroringError.deviceUnavailable, stage: .target)
            failPreparation(MirroringError.deviceUnavailable)
            activity.report(MirroringError.deviceUnavailable)
            return
        }
        guard let scrcpyURL = connection.tool(.scrcpy).executableURL else {
            preparationDiagnostics.recordScreenPreparationFailure(MirroringError.scrcpyUnavailable, stage: .tool)
            failPreparation(MirroringError.scrcpyUnavailable)
            activity.report(MirroringError.scrcpyUnavailable)
            return
        }
        let token = UUID()
        generation = token
        state = .preparing
        gatewayFailure = nil
        directVideoPaused = false
        let request = requestID
        var preparationStage: ScreenPreparationDiagnosticStage = .stream
        activity.update(L10n.render("폰 화면을 여는 중"))
        do {
            let standalone = developerADBTarget
            let unlockDeviceID =
                !developerADBModeEnabled
                    && (gatewayTarget == nil || gatewayTarget?.deviceID == connection.currentMainDeviceID)
                ? connection.currentMainDeviceID : nil
            if options.viewOnlyProjection, standalone != nil { throw V2Error.capabilityRequired }
            if let standalone, standalone.verifiedAt.duration(to: .now) > .seconds(5) {
                throw DeveloperADBScreenWaiting()
            }
            let stream = standalone == nil ? try await prepareRelayStream?(device.serial) : nil
            guard token == generation, readyDevice?.serial == device.serial, !Task.isCancelled else {
                stream?.0.stop()
                if token == generation { state = .idle }
                return
            }
            if options.viewOnlyProjection, stream?.0.viewOnlyProjection != true {
                stream?.0.stop()
                throw V2Error.capabilityRequired
            }
            streamSession = stream?.0
            frameAdmission = MirrorFrameAdmission(
                admitted: streamSession?.allowsFirstFrame ?? true,
                epoch: streamSession?.captureEpoch ?? 0)
            frameEvidenceTicket = nil
            streamSession?.onCaptureStateChange = { [weak self] change in
                guard let self, generation == token else { return }
                if change == .visibility {
                    guard let streamSession, !streamSession.videoIsPaused, !streamSession.allowsFirstFrame,
                        let current = handle, !phoneIsScreenOff
                    else { return reconcileFirstFrameDeadline() }
                    frameAdmission = MirrorFrameAdmission(admitted: false, epoch: streamSession.captureEpoch)
                    awaitFreshRendererFrame(current, resuming: true)
                }
                reconcileFirstFrame()
            }
            streamSession?.onQualityChange = { [weak self] in
                guard let self, generation == token else { return }
                publishStreamQuality()
            }
            publishStreamQuality()
            if standalone == nil, ScreenStreamRecovery.requiresStream(serial: device.serial),
                !connection.isLocalBridge(device.serial), stream == nil
            {
                throw ScreenStreamWaiting()
            }
            preparationStage = .options
            var launchOptions = try await resolvedOptions(for: device)
            if stream?.1.gatewayProfile != nil, wakeOnNextStart, stream?.0.viewOnlyProjection != true {
                preparationStage = .wake
                try await stream?.0.wakeGatewayDisplay()
            }
            if stream?.1.usesPredecodedVideo == true { launchOptions.audioEnabled = false }
            try Task.checkCancellation()
            guard token == generation, readyDevice?.serial == device.serial else { throw CancellationError() }
            engineUIReady = false
            darkness = .lit
            preparationStage = .rendererLaunch
            let current = try await launcher.launchScrcpy(
                executableURL: scrcpyURL, serial: device.serial,
                options: launchOptions.safePhysicalScreen, stream: stream?.1, wakeDevice: wakeOnNextStart,
                mirrorUI: uiPayload, presentOnStart: !recoveryAttention.recovering,
                onUIEvent: { [weak self] event in
                    self?.receiveUI(event, request: request, owner: token)
                },
                onWindowClosed: { [weak self] in self?.windowClosed(request: request) },
                onFirstFrame: { [weak self] in
                    guard let self, token == generation else { return }
                    frameAdmission.hasPresentedFrame = true
                    reconcileFirstFrame()
                }
            ) { [weak self] status in
                self?.didTerminate(status: status, token: token)
            }
            guard token == generation, readyDevice?.serial == device.serial, !Task.isCancelled else {
                launcher.terminate(current)
                throw CancellationError()
            }
            handle = current
            if stream == nil, let visibility = launcher as? any MirrorVideoVisibilityLaunching {
                visibility.observeVideoVisibility(current) { [weak self] paused in
                    guard let self, generation == token, handle == current else { return }
                    directVideoPaused = paused
                    reconcileFirstFrameDeadline()
                }
            }
            launchedOptions = launchOptions.safePhysicalScreen
            launchedQuality =
                stream?.0.isGateway == true
                ? .gateway(internet: gatewayTarget?.internet ?? true)
                : standalone == nil && relayOptions?.serial == device.serial ? .internet : .local
            launchedKeyboardMode = launchOptions.keyboardMode
            if let launcher = launcher as? ExternalLauncher {
                try launcher.setKeyboardLanguageSync(options.keyboardLanguageSync, to: current)
            }
            keyboardLanguageOwner = (standalone?.deviceID ?? unlockDeviceID).flatMap { id in
                id == connection.currentMainDeviceID ? (current.id, id, standalone != nil) : nil
            }
            recordedUnlockOwner = unlockDeviceID.flatMap { id in
                id == connection.currentMainDeviceID
                    ? (current.id, id, device.serial, ADBServerStartupGate.usesForeignServer) : nil
            }
            directADBSerial = stream == nil ? device.serial : nil
            activeRoute = MirrorActiveRoute(launch: stream?.1)
            launchedTransportWarning =
                stream?.0.isGateway == true || standalone != nil
                ? nil
                : .forDevice(
                    device.local,
                    appOwnedLANBridge: connection.isLocalBridge(device.serial),
                    verifiedTLSRoute: connection.isVerifiedTLSRoute(device.serial))
            preparationStage = .rendererReadiness
            guard launcher.isRunning(current) else { throw MirroringError.mirrorTerminated }
            state = .awaitingFrame(processID: current.processID)
            armFirstFrameTimeout(token: token, current: current)
            reconcileFirstFrame()
            var protectionAttached = false
            if streamSession?.viewOnlyProjection != true, device.local == nil, let streamSession,
                let gateway = streamSession.guardConnection
            {
                let activityDeviceID = connection.currentMainDeviceID
                protection.attach(
                    owner: current.id, gateway: gateway, serial: device.serial, processID: current.processID,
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
                        Self.phoneAwake(
                            displayAwake: streamSession?.displayAwake, interactive: self?.phoneInteractive?())
                    },
                    phoneActivity: { [weak self] in
                        guard let self, token == generation, handle == current,
                            activityDeviceID != nil, connection.currentMainDeviceID == activityDeviceID,
                            let utility = gatewayUtility
                        else { return nil }
                        let report = try? await utility(.phoneActivity, device.serial)
                        guard token == generation, handle == current,
                            connection.currentMainDeviceID == activityDeviceID
                        else { return nil }
                        return report?.phoneActivity.flatMap(ScreenGuardActivity.parse)
                    },
                    deviceID: connection.currentMainDeviceID,
                    ready: { [weak self] in self?.state == .running(processID: current.processID) },
                    refreshCapture: { [launcher] in try launcher.refreshCapture(current) },
                    verification: launcher.guardVerification(current)
                ) { [weak self] in
                    guard let self else { return false }
                    return launcher.isRunning(current) && handle == current
                }
                protectionAttached = true
            }
            if let standalone {
                guard developerADBTarget == standalone, generation == token, handle == current,
                    launcher.isRunning(current)
                else { throw CancellationError() }
                protection.attach(
                    owner: current.id, adbURL: standalone.adbURL, serial: standalone.device.serial,
                    processID: current.processID,
                    deviceID: standalone.deviceID,
                    ready: { [weak self] in self?.state == .running(processID: current.processID) },
                    refreshCapture: { [launcher] in try launcher.refreshCapture(current) },
                    verification: launcher.guardVerification(current)
                ) { [weak self] in
                    guard let self else { return false }
                    return developerADBTarget == standalone && launcher.isRunning(current) && handle == current
                }
                protectionAttached = true
            } else if streamSession?.viewOnlyProjection != true, device.local != nil {
                let route = await connection.protectionSnapshot(fallbackSerial: device.serial)
                guard token == generation, readyDevice?.serial == device.serial, handle == current,
                    !Task.isCancelled
                else { throw CancellationError() }
                guard launcher.isRunning(current) else { throw MirroringError.mirrorTerminated }
                if let route {
                    protection.attach(
                        owner: current.id, adbURL: route.executableURL, serial: route.device.serial,
                        processID: current.processID,
                        deviceID: connection.currentMainDeviceID,
                        ready: { [weak self] in self?.state == .running(processID: current.processID) },
                        refreshCapture: { [weak self, launcher] in
                            try launcher.refreshCapture(current)
                            self?.streamSession?.refreshCapture()
                        }, verification: launcher.guardVerification(current)
                    ) { [weak self] in
                        guard let self else { return false }
                        return launcher.isRunning(current) && handle == current
                    }
                    protectionAttached = true
                }
            }
            if !protectionAttached {
                preparationDiagnostics.recordRing(
                    streamSession?.viewOnlyProjection == true
                        ? .guardAttachViewOnly : .guardAttachUnavailable, .mac)
            }
            if state == .awaitingFrame(processID: current.processID) {
                activity.update(L10n.render("첫 영상 프레임을 기다리는 중"))
            }
        } catch {
            guard token == generation else { return }
            let waiting =
                Task.isCancelled || error is CancellationError
                || error is ScreenStreamWaiting || error is DeveloperADBScreenWaiting
            if !waiting {
                preparationDiagnostics.recordScreenPreparationFailure(error, stage: preparationStage)
            }
            gatewayFailure = waiting ? nil : error as? GatewayError
            if !waiting {
                setPreparationFailure(error)
            }
            generation = UUID()
            firstFrameTimeout?.cancel()
            firstFrameTimeout = nil
            if let current = handle {
                protection.detach(owner: current.id, failed: true)
                launcher.terminate(current)
            }
            handle = nil
            directADBSerial = nil
            activeRoute = nil
            retireStream()
            streamQuality = nil
            let retryWaiting = error is DeveloperADBScreenWaiting && !Task.isCancelled
            if !waiting || retryWaiting { preparationRecovery.failed(now: preparationClock()) }
            state = waiting ? .idle : .problem(processID: 0)
            if !waiting {
                engineUIReady = false
                if !canAutomaticallyPrepare, let heldHandle {
                    launcher.terminate(heldHandle)
                    self.heldHandle = nil
                    heldOwner = nil
                }
                if heldHandle == nil {
                    startupWindow.state = .stalled
                    startupWindow.show(title: startupTitle, activate: false)
                }
            }
            preparationTornDown = !waiting || retryWaiting
            if !waiting { activity.report(error) }
            if !waiting || retryWaiting { schedulePreparationRetry() }
        }
    }

    private func reconcileFirstFrame() {
        publishStreamQuality()
        if let reason = streamSession?.failureReason { streamFailure = reason }
        defer {
            reconcileFirstFrameDeadline()
            publishMirrorUI()
        }
        guard let current = handle, launcher.isRunning(current) else { return }
        let admitted = streamSession?.allowsFirstFrame ?? true
        let epoch = streamSession?.captureEpoch ?? 0
        switch frameAdmission.observe(admitted: admitted, epoch: epoch) {
        case .unchanged: break
        case .invalidated: frameEvidenceTicket = UUID()
        case .awaitPresentedFrame:
            awaitFreshRendererFrame(current)
        }
        if streamSession?.captureState == .screenOff {
            state = .screenOff(processID: current.processID)
            return
        }
        if streamSession?.captureState == .stalled {
            state = .problem(processID: current.processID)
            return
        }
        guard frameAdmission.hasPresentedFrame, streamSession?.allowsFirstFrame != false else {
            if state != .awaitingFrame(processID: current.processID) {
                state = .awaitingFrame(processID: current.processID)
                armFirstFrameTimeout(token: generation, current: current)
            }
            return
        }
        guard state != .running(processID: current.processID) else { return }
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        recoveryAttention.finish()
        screenOffResumes = 0
        streamFailure = nil
        preparationFailure = nil
        preparationRecovery.ready(now: preparationClock())
        state = .running(processID: current.processID)
        startupWindow.hide()
        if let heldHandle {
            launcher.terminate(heldHandle)
            self.heldHandle = nil
            heldOwner = nil
        }
        wakeOnNextStart = false
        activity.update(L10n.render("폰 영상이 연결됐어요"))
        onScreenReady?()
        Task { await ProductDiagnostics.shared.record("screen.firstFrame") }
    }

    private func publishStreamQuality() {
        guard qualityPublication == nil, let stream = streamSession, stream.quality != streamQuality else { return }
        let now = ContinuousClock.now
        if let last = qualityPublishedAt, now < last + .seconds(1) {
            let token = generation
            qualityPublication = Task { [weak self, weak stream] in
                do { try await Task.sleep(until: last + .seconds(1), clock: .continuous) } catch { return }
                guard let self, let stream, generation == token, streamSession === stream else { return }
                qualityPublication = nil
                publishStreamQuality()
            }
        } else {
            if MirrorQualityPresentation.rows(quality: stream.quality, decoder: decoderSelection)
                != MirrorQualityPresentation.rows(quality: streamQuality, decoder: decoderSelection)
                || stream.quality?.liveBitrateCap != streamQuality?.liveBitrateCap
            {
                streamQuality = stream.quality
            }
            qualityPublishedAt = now
            publishMirrorUI()
        }
    }

    private func armFirstFrameTimeout(token: UUID, current: ExternalProcessHandle) {
        guard token == generation, handle == current else { return }
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        firstFrameBudget = MirrorFirstFrameBudget()
        reconcileFirstFrameDeadline()
    }

    private func reconcileFirstFrameDeadline() {
        reconcileScreenOffRecheck()
        if case .running = state, !videoIsPaused {
            if visibleVideoActivity == nil {
                visibleVideoActivity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Doppel visible phone screen")
            }
        } else if let activity = visibleVideoActivity {
            ProcessInfo.processInfo.endActivity(activity)
            visibleVideoActivity = nil
        }
        guard firstFrameBudget != nil else { return }
        if videoIsPaused {
            firstFrameBudget?.pause(at: ProcessInfo.processInfo.systemUptime)
            firstFrameTimeout?.cancel()
            firstFrameTimeout = nil
            return
        }
        if case .screenOff = state {
            firstFrameBudget?.pause(at: ProcessInfo.processInfo.systemUptime)
            firstFrameTimeout?.cancel()
            firstFrameTimeout = nil
            return
        }
        guard case .awaitingFrame = state, let current = handle else {
            firstFrameTimeout?.cancel()
            firstFrameTimeout = nil
            firstFrameBudget = nil
            return
        }
        guard firstFrameTimeout == nil,
            let localRemaining = firstFrameBudget?.resume(at: ProcessInfo.processInfo.systemUptime)
        else { return }
        let remaining = localRemaining
        let token = generation
        let sleep = firstFrameSleep
        firstFrameTimeout = Task { @MainActor [weak self] in
            do { try await sleep(remaining) } catch { return }
            guard let self, !Task.isCancelled, generation == token, handle == current,
                !videoIsPaused,
                state == .awaitingFrame(processID: current.processID)
            else { return }
            state = .problem(processID: current.processID)
            activity.report(MirroringError.firstFrameTimeout)
        }
    }

    var canRetryCapture: Bool { if case .problem = state { true } else { false } }
    func retryCapture() {
        guard canRetryCapture, let current = handle else { return }
        frameAdmission.hasPresentedFrame = false
        state = .awaitingFrame(processID: current.processID)
        awaitFreshRendererFrame(current)
        if streamSession?.reportsRealFrames == true { streamSession?.retryCapture() }
        do { try launcher.refreshCapture(current) } catch {
            rendererCommandFailed(current, reason: (error as? MirrorCommandFailure) ?? .writeFailed)
        }
        armFirstFrameTimeout(token: generation, current: current)
    }

    private func awaitFreshRendererFrame(_ current: ExternalProcessHandle, resuming: Bool = false) {
        let ticket = UUID()
        let streamGeneration = generation
        frameEvidenceTicket = ticket
        guard let evidence = launcher as? any MirrorFrameEvidenceLaunching else {
            rendererCommandFailed(current, reason: .writeFailed)
            return
        }
        do {
            try evidence.awaitPresentedFrame(current) { [weak self, weak stream = streamSession] in
                guard let self, generation == streamGeneration, handle == current,
                    streamSession === stream,
                    frameEvidenceTicket == ticket,
                    resuming || streamSession?.allowsFirstFrame != false, !phoneIsScreenOff
                else { return }
                frameEvidenceTicket = nil
                frameAdmission.hasPresentedFrame = true
                if helperFrameVerification?.request == requestID, helperFrameVerification?.owner == current.id {
                    helperFrameVerification?.admitted = true
                }
                reconcileFirstFrame()
            }
        } catch { rendererCommandFailed(current, reason: (error as? MirrorCommandFailure) ?? .writeFailed) }
    }

    func rendererCommandFailed(_ owned: ExternalProcessHandle, reason: MirrorCommandFailure) {
        guard handle == owned || heldHandle == owned else { return }
        if heldHandle == owned {
            heldRendererEnded()
            closeAfterCommandFailure(owned, reason: reason)
            return
        }
        guard launcher.isRunning(owned) else {
            transportTerminated()
            return
        }
        commandFailure = reason
        directADBSerial = nil
        activeRoute = nil
        generation = UUID()
        handle = nil
        engineUIReady = false
        frameAdmission.hasPresentedFrame = false
        frameEvidenceTicket = nil
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        screenOffConfirmation?.cancel()
        if case .requested(let id) = screenOffRequest { screenOffRequest = .failed(id, .commandWrite) }
        retireStream()
        qualityPublication?.cancel()
        qualityPublication = nil
        streamQuality = nil
        decoderSelection = nil
        protection.detach(owner: owned.id, failed: true, preservingForHandoff: wantsScreen, reason: .transportFailure)
        closeAfterCommandFailure(owned, reason: reason)
        if let heldHandle {
            self.heldHandle = nil
            heldOwner = nil
            launcher.terminate(heldHandle)
        }
        state = .problem(processID: 0)
        startupWindow.state = .stalled
        startupWindow.show(title: startupTitle, activate: false)
    }

    private func closeAfterCommandFailure(_ owned: ExternalProcessHandle, reason: MirrorCommandFailure) {
        commandRecoveryTask?.cancel()
        let closing = MirrorCommandRecovery.closing(processID: owned.processID, reason: reason)
        commandRecovery = closing
        launcher.terminate(owned)
        guard launcher.isRunning(owned) else {
            commandRecovery = .closed(processID: owned.processID, reason: reason)
            return
        }
        commandRecoveryTask = Task { @MainActor [weak self, launcher] in
            let deadline = ContinuousClock.now + .seconds(2)
            while launcher.isRunning(owned), ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            guard let self, commandRecovery == closing, !Task.isCancelled else { return }
            commandRecovery =
                launcher.isRunning(owned)
                ? .closeUnconfirmed(processID: owned.processID, reason: reason)
                : .closed(processID: owned.processID, reason: reason)
            commandRecoveryTask = nil
        }
    }

    func presentApplication(
        packageName: String, deviceID: String, activate: Bool,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async throws {
        guard AndroidPackageName.isValid(packageName) else { throw ProductError.invalidFile }
        guard case .running = state else {
            await ProductDiagnostics.shared.record("screen.appWaitFirstFrame")
            throw ScreenStreamWaiting()
        }
        guard recoveryIntent.canResume(deviceID: deviceID, connected: true, permitted: true) else {
            throw ProductError.changedDevice
        }
        guard let device = readyDevice, let handle, launcher.isRunning(handle) else {
            await ProductDiagnostics.shared.record("screen.appWaitOwnedRoute")
            throw ScreenStreamWaiting()
        }
        let token = generation
        if let streamSession, streamSession.isGateway {
            if activate {
                try await streamSession.startGatewayApplication(packageName)
            } else {
                try await streamSession.wakeGatewayDisplay()
            }
        } else {
            guard let adbURL = connection.tool(.adb).executableURL else { throw MirroringError.deviceUnavailable }
            if activate {
                try await client(adbURL).activateApplication(
                    serial: device.serial, packageName: packageName,
                    isCurrent: { [weak self] in
                        await MainActor.run {
                            guard let self else { return false }
                            return isCurrent() && token == self.generation && self.readyDevice?.serial == device.serial
                                && self.launcher.isRunning(handle)
                        }
                    })
            } else {
                try await client(adbURL).wakeDisplay(serial: device.serial)
            }
        }
        guard token == generation, readyDevice?.serial == device.serial, launcher.isRunning(handle) else {
            throw CancellationError()
        }
        launcher.activate(handle)
    }

    func resolvedOptions(for device: AndroidDevice) async throws -> ScrcpyOptions {
        var resolved =
            developerADBTarget == nil && relayOptions?.serial == device.serial ? relayOptions!.value : options
        resolved.audioEnabled = false
        resolved.viewOnlyProjection = options.viewOnlyProjection
        resolved.windowDeviceName = deviceNameProvider?()
        resolved.windowModel = device.model
        resolved.windowCovered = protection.phase == .protected
        guard !resolved.viewOnlyProjection, resolved.keyboardMode == .uhid || resolved.mouseMode == .uhid,
            let adbURL = connection.tool(.adb).executableURL
        else { return resolved }
        if try await client(adbURL).supportsUHIDKeyboard(serial: device.serial) == false {
            if resolved.keyboardMode == .uhid { resolved.keyboardMode = .sdk }
            if resolved.mouseMode == .uhid { resolved.mouseMode = .sdk }
            activity.update(L10n.render("UHID를 지원하지 않아 호환 키보드 입력으로 바꿨어요"))
        }
        return resolved
    }
    private struct Target {
        let serial: String
        let model: String?
        let local: AndroidDevice?
    }
    private func resolvedOptions(for target: Target) async throws -> ScrcpyOptions {
        if let local = target.local {
            if streamSession?.isGateway != true { return try await resolvedOptions(for: local) }
        }
        var value = relayOptions?.serial == target.serial ? relayOptions!.value : options
        value.audioEnabled = false
        value.viewOnlyProjection = options.viewOnlyProjection
        value.windowDeviceName = deviceNameProvider?()
        value.windowModel = target.model
        return value
    }

    private func didTerminate(status: Int32, token: UUID) {
        drawer.engineTerminated(owner: token)
        if heldOwner == token { heldRendererEnded() }
        guard token == generation else { return }
        transportTerminated()
    }

    private func heldRendererEnded() {
        heldHandle = nil
        heldOwner = nil
        guard wantsScreen, handle == nil else { return }
        beginRecoveryPresentation()
        if case .problem = state { startupWindow.state = .stalled }
    }

    func transportTerminated() {
        let preserve = protection.beginHandoff()
        stop(preservingIntent: true, preservingProtection: preserve)
        guard wantsScreen else { return }
        activity.update(L10n.render("화면 연결이 끊겨 다시 연결하는 중이에요"))
        onRecoveryRequested?()
        Task { await ProductDiagnostics.shared.record("screen.transportEnded") }
    }

    private var readyDevice: Target? {
        if developerADBModeEnabled {
            return developerADBTarget.map { Target(serial: $0.device.serial, model: $0.device.model, local: $0.device) }
        }
        if let target = gatewayTarget {
            return Target(serial: "gateway:" + target.deviceID, model: target.model, local: nil)
        }
        return connection.selectedDevice.flatMap {
            $0.isReady ? Target(serial: $0.serial, model: $0.model, local: $0) : nil
        }
    }

    private func client(_ adbURL: URL) -> ADBClient {
        ADBClient(executableURL: adbURL, runner: runner)
    }

}

private enum MirroringError: LocalizedError {
    case deviceUnavailable
    case scrcpyUnavailable
    case mirrorTerminated
    case firstFrameTimeout

    var errorDescription: String? {
        switch self {
        case .deviceUnavailable: L10n.render("사용 가능한 Android 장치를 선택하세요.")
        case .scrcpyUnavailable: L10n.render("scrcpy를 찾지 못했어요.")
        case .mirrorTerminated: L10n.render("화면 프로세스가 준비 중에 종료됐어요.")
        case .firstFrameTimeout: L10n.render("첫 화면을 받지 못했어요. 폰 화면을 켜고 다시 시도하세요.")
        }
    }
}
