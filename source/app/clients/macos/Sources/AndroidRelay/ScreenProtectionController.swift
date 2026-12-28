import AndroidRelayCore
import AppKit
import Combine
import Foundation
@preconcurrency import ScreenCaptureKit

@MainActor final class ScreenProtectionController: ProductObservable {
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    let uiPublication = ProductUIPublication()
    enum Phase { case visible, preparing, protected, restoring, unavailable }
    @ProductPublished private(set) var phase: Phase = .visible { didSet { releaseChanged() } }
    @ProductPublished private(set) var explanation = ""
    var failureCode: String? { verificationFailure }
    var openedPhoneAccessibility: Bool {
        accessibilityPageGeneration == generation && Self.phonePageReasons.contains(verificationFailure ?? "")
    }
    nonisolated static let accessibilityReturnReplies = 60
    nonisolated static let phonePageReasons: Set<String> = ["accessibility_required", "guard_disabled"]
    nonisolated static var guardPageOpenedLine: String {
        L10n.render("폰에서 화면 보호 설정을 열었어요. ‘미러링 중 화면 보호’를 켠 뒤 다시 가려 주세요.")
    }
    nonisolated static func phonePageOpenedLine(_ reason: String?) -> String {
        reason == "guard_disabled" ? guardPageOpenedLine : accessibilityOpenedLine
    }
    nonisolated static var accessibilityOpenedLine: String {
        L10n.render(
            "폰에서 설정 화면을 열었어요. 접근성에서 ‘\(ProductName.app) 화면 보호’를 켠 뒤 다시 가려 주세요. 갤럭시에서는 ‘설치된 앱’ 안에 있어요. ‘제한된 설정’ 창이 뜨면 폰 앱 정보의 ⋮ 메뉴에서 ‘제한된 설정 허용’을 먼저 눌러 주세요."
        )
    }
    static let openAccessibilityExtra = "local.androidrelay.companion.guard.extra.OPEN_ACCESSIBILITY"
    enum OpeningFailure: Equatable { case released(String), start(ScreenOperationFailure) }
    @ProductPublished private(set) var openingFailure: OpeningFailure?
    @ProductPublished private(set) var canUndoWakeRelease = false
    @ProductPublished private(set) var releaseAction: ScreenGuardReleaseActionState = .none {
        didSet { releaseChanged() }
    }
    @ProductPublished private(set) var releaseDeviceID: String?
    private var guardDeviceID: String?
    private var wakeUndoTask: Task<Void, Never>?
    struct WakeRelease: Equatable { fileprivate let generation: UUID }
    private var wakeRelease: WakeRelease?
    private(set) var confirmedWakeRelease: WakeRelease?
    private var pendingWakeUndo: WakeRelease?

    func releaseForWake() -> WakeRelease? {
        let hadCover = phase == .protected && (session != nil || remoteGuard?.resourceID != nil)
        releaseForUse(.show)
        guard hadCover else { return nil }
        let release = WakeRelease(generation: generation)
        wakeRelease = release
        return release
    }
    func waitForReleasePowerBeforeWake() async {
        if releaseAction != .none { await releasePowerTask?.value }
    }
    func offerWakeUndo(release: WakeRelease?, outcome: PhoneWakeOutcome) {
        guard outcome == .confirmed, let release, release == wakeRelease,
            release.generation == generation
        else { return }
        pendingWakeUndo = release
        publishWakeUndoIfConfirmed()
    }
    private func confirmWakeRelease(_ token: UUID) {
        guard let release = wakeRelease, release.generation == token, generation == token else { return }
        confirmedWakeRelease = release
        publishWakeUndoIfConfirmed()
    }
    private func publishWakeUndoIfConfirmed() {
        guard let release = pendingWakeUndo, release == confirmedWakeRelease,
            generation == release.generation, phase == .visible, shouldProtect, hasOwners,
            suppressed, !restartAfterRestore, !canUndoWakeRelease
        else { return }
        pendingWakeUndo = nil
        canUndoWakeRelease = true
        wakeUndoTask?.cancel()
        wakeUndoTask = Task { [weak self] in
            do { try await Task.sleep(for: MirrorTiming.wakeUndo) } catch { return }
            guard self?.generation == release.generation else { return }
            self?.canUndoWakeRelease = false
        }
    }
    private func invalidateWakeUndo() {
        canUndoWakeRelease = false
        wakeUndoTask?.cancel()
        wakeUndoTask = nil
        wakeRelease = nil
        confirmedWakeRelease = nil
        pendingWakeUndo = nil
    }
    func releaseForScreenOff() { releaseForUse(.show) }
    func releaseForLocalUse() { releaseForUse(nil) }
    private func releaseForUse(_ action: ScreenGuardReleaseBehavior?) {
        let released = phase == .protected || suppression == .untilIdle
        invalidateWakeUndo()
        automaticRearmPending = false
        retryAfterScreenWake = false
        retryRemoteGuard = false
        stop(userInitiated: true, releaseOverride: action)
        suppression = released ? .untilIdle : .untilRetry
    }
    func undoWakeRelease() {
        guard canUndoWakeRelease else { return }
        canUndoWakeRelease = false
        wakeUndoTask?.cancel()
        wakeUndoTask = nil
        retry()
    }

    private static let preferenceKey = "androidRelay.screenProtection.enabled"
    private static let idlePreferenceKey = "androidRelay.screenProtection.idleMinutes"
    private static let releasePreferenceKey = "androidRelay.screenProtection.releaseBehavior"
    static let idleMinuteChoices = [0, 1, 3, 5, 10]
    private let defaults: UserDefaults
    private let sleepPhone: @MainActor (URL, String) async throws -> Void
    private let wakePhone: @MainActor (URL, String) async throws -> Void
    private var macAway = MacAwayGuardPolicy()
    @ProductPublished private(set) var pausedForMacAway = false
    private let macNotifications = MacAwayNotificationObservers()
    private var wakeAfterMacAway = false
    private var macReturnTask: Task<Void, Never>?
    private let capturePermitted: @MainActor () -> Bool
    private let preparePhone: @MainActor (ScreenGuardClient) async throws -> ScreenGuardReply
    var restoreHelper: (@MainActor (String) async throws -> Bool)?
    var requestUserADBEnable: (@MainActor (String) async throws -> Void)?
    @ProductPublished private(set) var userADBEnableFailure: String?
    var userADBEnableFailureReason: PhoneADBUserEnable.Reason? {
        userADBEnableFailure.flatMap(PhoneADBUserEnable.Reason.init(rawValue:))
    }
    private var userADBEnableTask: Task<Void, Never>?
    typealias VerifyFrame =
        @MainActor (Int32, Bool, UInt32?, SCWindow?, (@MainActor () throws -> Void)?) async throws -> UInt32?
    private let waitForWindows: @MainActor ([Int32]) async throws -> [SCWindow]
    private let verifyFrame: VerifyFrame
    private let windowSetupTimeout: Duration
    private let recordDiagnostic: @Sendable (String) async -> Void
    private let recordRing: @MainActor (ProductDiagnostics.RingEvent, DiagnosticRingInitiator) -> Void
    private let recordGuardRelease: @MainActor (String?, Bool, DiagnosticRingInitiator) -> Void
    private let readActivity: @MainActor (URL, String) async -> ScreenGuardActivity?
    @ProductPublished var releaseBehavior: ScreenGuardReleaseBehavior {
        didSet { defaults.set(releaseBehavior.rawValue, forKey: Self.releasePreferenceKey) }
    }
    @ProductPublished var idleMinutes: Int {
        didSet {
            if !Self.idleMinuteChoices.contains(idleMinutes) { idleMinutes = 0 }
            defaults.set(idleMinutes, forKey: Self.idlePreferenceKey)
            idlePolicy.reset()
        }
    }
    @ProductPublished var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.preferenceKey)
            if !enabled {
                sessionRequested = false
                retryRemoteGuard = false
                stop(userInitiated: true)
            } else if !oldValue {
                suppression = .none
                ensureStarted()
            }
        }
    }
    private var sessionRequested = false
    private var sessionPermitted = true
    var shouldProtect: Bool { sessionPermitted && (enabled || sessionRequested) }
    func setSessionPermitted(_ permitted: Bool) {
        guard sessionPermitted != permitted else { return }
        sessionPermitted = permitted
        if permitted { ensureStarted() } else { stop() }
    }
    func requestForSession() {
        sessionRequested = true
        retry()
    }
    init(
        defaults: UserDefaults = .standard,
        capturePermitted: @escaping @MainActor () -> Bool = { MirrorFrameProbe.permitted },
        preparePhone: @escaping @MainActor (ScreenGuardClient) async throws -> ScreenGuardReply = {
            try await $0.request("prepare")
        },
        waitForWindows: @escaping @MainActor ([Int32]) async throws -> [SCWindow] = {
            try await MirrorWindowDiscovery.waitForWindows(processIDs: $0)
        },
        verifyFrame: @escaping VerifyFrame = {
            try await MirrorFrameProbe.verify(
                processID: $0, blackoutVisible: $1, windowID: $2,
                initialWindow: $3, refreshIfNeeded: $4)
        },
        windowSetupTimeout: Duration = MirrorTiming.protectionWindowSetup,
        recordDiagnostic: @escaping @Sendable (String) async -> Void = { ProductDiagnostics.shared.record($0) },
        readActivity: @escaping @MainActor (URL, String) async -> ScreenGuardActivity? = { adbURL, serial in
            let result = try? await LiveCommandRunner(
                timeout: MirrorTiming.phoneCommandSeconds, outputLimit: 256 * 1_024
            )
            .run(
                executableURL: adbURL,
                arguments: [
                    "-s", serial, "shell",
                    "dumpsys power | grep -E '^[[:space:]]*(mWakefulness=|displayGroupId=|groupId:|lastUserActivityTime(NoChangeLights)?=)'",
                ])
            return result.flatMap { $0.exitCode == 0 ? ScreenGuardActivity.parse($0.standardOutput) : nil }
        },
        observeMacNotifications: Bool = true,
        sleepPhone: @escaping @MainActor (URL, String) async throws -> Void = { url, serial in
            let result = try await LiveCommandRunner(timeout: MirrorTiming.phoneCommandSeconds).run(
                executableURL: url,
                arguments: ["-s", serial, "shell", "input", "keyevent", "223"])
            guard result.exitCode == 0 else { throw ScreenGuardError.unavailable }
        },
        wakePhone: @escaping @MainActor (URL, String) async throws -> Void = { url, serial in
            try await ADBClient(
                executableURL: url, runner: LiveCommandRunner(timeout: MirrorTiming.phoneCommandSeconds)
            ).wakeDisplay(serial: serial)
        },
        recordRing: @escaping @MainActor (ProductDiagnostics.RingEvent, DiagnosticRingInitiator) -> Void = {
            ProductDiagnostics.shared.recordRing($0, $1)
        },
        recordGuardRelease: @escaping @MainActor (String?, Bool, DiagnosticRingInitiator) -> Void = {
            ProductDiagnostics.shared.recordGuardRelease(reason: $0, wasProtected: $1, initiator: $2)
        },
        openPhoneAccessibility: @escaping @MainActor (URL, String) async throws -> Void = { url, serial in
            let result = try await LiveCommandRunner(timeout: MirrorTiming.phoneCommandSeconds).run(
                executableURL: url,
                arguments: [
                    "-s", serial, "shell", "am", "start", "--activity-clear-top", "--activity-single-top", "-n",
                    RelayIdentity.current.companionComponent("guard.GuardSettingsActivity"),
                    "--ez", ScreenProtectionController.openAccessibilityExtra, "true",
                ])
            guard result.exitCode == 0 else { throw ScreenGuardError.unavailable }
        }
    ) {
        self.defaults = defaults
        self.openPhoneAccessibilityPage = openPhoneAccessibility
        self.sleepPhone = sleepPhone
        self.wakePhone = wakePhone
        self.capturePermitted = capturePermitted
        self.preparePhone = preparePhone
        self.waitForWindows = waitForWindows
        self.verifyFrame = verifyFrame
        self.windowSetupTimeout = windowSetupTimeout
        self.recordDiagnostic = recordDiagnostic
        self.recordRing = recordRing
        self.recordGuardRelease = recordGuardRelease
        self.readActivity = readActivity
        enabled = defaults.object(forKey: Self.preferenceKey) as? Bool ?? true
        let savedIdle = defaults.integer(forKey: Self.idlePreferenceKey)
        idleMinutes = Self.idleMinuteChoices.contains(savedIdle) ? savedIdle : 0
        releaseBehavior =
            defaults.string(forKey: Self.releasePreferenceKey).flatMap(ScreenGuardReleaseBehavior.init(rawValue:))
            ?? .show
        if observeMacNotifications { observeMacPresence() }
    }

    private func observeMacPresence() {
        macNotifications.observe { [weak self] in self?.macPresenceChanged($0) }
    }

    func macPresenceChanged(_ event: MacAwayGuardPolicy.Event) {
        let protecting =
            macReturnTask != nil || phase == .protected || phase == .preparing || (phase == .restoring && !suppressed)
        let action = macAway.receive(
            event, protecting: protecting,
            enabled: shouldProtect, suppressed: suppressed, hasOwner: owners.values.contains { $0.alive() })
        if action == .release, phase == .preparing, setupRetryTask != nil { suppression = .none }
        pausedForMacAway = macAway.pausedForMacAway
        if macAway.isAway {
            idleTask?.cancel()
            idleTask = nil
            setupRetryTask?.cancel()
            setupRetryTask = nil
            automaticRearmPending = false
        } else if hasOwners {
            startIdleMonitor()
        }
        switch action {
        case .release:
            if macReturnTask == nil || !wakeAfterMacAway { stop(releaseOverride: .sleep) }
        case .rearm:
            if phase == .restoring, !remoteReleaseInFlight { pendingLocalRelease = .show }
            sleepAfterRestore = false
            wakeAfterMacAway = true
            startIdleMonitor()
            ensureStarted()
        case .none: break
        }
    }
    private struct Owner {
        let adbURL: URL?
        var gateway: GatewayConnection?
        let serial: String
        let processID: Int32
        let deviceID: String
        let wakeRemote: (@MainActor () async throws -> Void)?
        let sleepRemote: (@MainActor () async throws -> Void)?
        let phoneAwake: (@MainActor () -> Bool?)?
        let phoneActivity: (@MainActor () async -> ScreenGuardActivity?)?
        let ready: @MainActor () -> Bool
        let refreshCapture: @MainActor () throws -> Void
        let verification: MirrorRendererVerification?
        let alive: @MainActor () -> Bool
    }
    private var owners: [UUID: Owner] = [:]
    private var ownerOrder: [UUID] = []
    private var primaryOwner: Owner? { ownerOrder.compactMap { owners[$0] }.first }
    private var primaryOwnerID: UUID? { ownerOrder.first(where: { owners[$0] != nil }) }
    private struct RearmApproval {
        let ownerID: UUID
        let serial: String
        let deviceID: String
        let adbURL: URL?
        let route: String?
        let router: ObjectIdentifier?
    }
    private var rearmApproval: RearmApproval?
    private var pendingApproval: RearmApproval?
    private struct ConnectionWait {
        var approval: RearmApproval
        let releaseLease: GatewayGuardLease?
        let localRelease: (client: ScreenGuardClient, session: String)?
        var accessibilityOffReplies = 0
        var prepareFailures = 0
    }
    private var connectionWait: ConnectionWait? {
        didSet {
            if connectionWait == nil, explanation == ScreenGuardError.message("connection_wait") { explanation = "" }
        }
    }
    var gatewayConnection: (@MainActor (String) async throws -> GatewayConnection)?
    private func matchesRequestedOwner(_ approval: RearmApproval) -> Bool {
        primaryOwnerID == approval.ownerID && primaryOwner?.deviceID == approval.deviceID
    }
    private var rendererWaitApproval: RearmApproval?
    private var screenWakeApproval: RearmApproval?
    private var hasRearmApproval: Bool {
        rearmApproval.map(matchesCurrentOwner) ?? false
    }
    private var hasScreenWakeApproval: Bool {
        hasRearmApproval || (screenWakeApproval.map(matchesCurrentOwner) ?? false)
    }
    private func matchesCurrentOwner(_ approval: RearmApproval) -> Bool {
        guard let owner = primaryOwner else { return false }
        return primaryOwnerID == approval.ownerID && owner.serial == approval.serial
            && owner.deviceID == approval.deviceID && owner.adbURL == approval.adbURL
            && owner.gateway?.route == approval.route
            && owner.gateway.map { ObjectIdentifier($0.router) } == approval.router
    }
    private func currentOwnerApproval() -> RearmApproval? {
        guard let ownerID = primaryOwnerID, let owner = primaryOwner else { return nil }
        return RearmApproval(
            ownerID: ownerID, serial: owner.serial, deviceID: owner.deviceID,
            adbURL: owner.adbURL, route: owner.gateway?.route,
            router: owner.gateway.map { ObjectIdentifier($0.router) })
    }
    private func revokeRearmApproval() {
        unlockWaitDeviceID = nil
        sleepAfterRestore = false
        if case .gateway(let cause) = remoteStartFailure, remoteFailure == cause { remoteFailure = nil }
        remoteStartFailure = nil
        connectionWait = nil
        rearmApproval = nil
        screenWakeApproval = nil
        retryAfterScreenWake = false
        retryRemoteGuard = false
        automaticRearmPending = false
    }
    @ProductPublished private(set) var hasOwners = false
    var remoteGuardAvailable: Bool { primaryOwner?.gateway?.capabilities.contains("remoteGuardV1") == true }
    var canReadPhoneActivity: Bool { primaryOwner?.adbURL != nil || primaryOwner?.phoneActivity != nil }
    var canOpenPhoneSettings: Bool { primaryOwner?.adbURL != nil }
    var coversOnUnlock: Bool { unlockWaitDeviceID != nil && phoneLocked?() != nil }
    var canCancelProtection: Bool {
        phase == .preparing || phase == .protected || awaitsRearm
    }
    private var generation = UUID() { didSet { releaseChanged() } }
    private enum Suppression { case none, untilIdle, untilRetry }
    private var suppression = Suppression.none
    private var suppressed: Bool { suppression != .none }
    private func waitsForIdleAfterCall(_ reason: String?) -> Bool {
        reason == "call" && idleMinutes > 0
            && ((terminalPreviousPhase ?? phase) == .protected || connectionWait?.releaseLease != nil
                || connectionWait?.localRelease != nil)
    }
    private func finishRevokedRelease(_ reason: String?) {
        let idleAfterCall = waitsForIdleAfterCall(reason)
        revokeRearmApproval()
        suppression = idleAfterCall ? .untilIdle : .untilRetry
        if idleAfterCall { verificationFailure = nil }
        restartAfterRestore = false
        setupRetryTask?.cancel()
        setupRetryTask = nil
    }
    private var preparing: Task<Void, Never>?
    private var pulseTask: Task<Void, Never>?
    private var setupTouchRetries = 0
    private var protectedAt = ProcessInfo.processInfo.systemUptime
    private var automaticRearmPending = false {
        didSet { if !automaticRearmPending { rearmFailureStamped = false } }
    }
    private var rearmFailureStamped = false
    private let probes = ScreenGuardProbeTasks()
    private var rendererVerification: MirrorRendererVerification?
    private var verifiedWindowID: UInt32?
    private var probeWindow: SCWindow?
    private var discoveryTask: Task<[SCWindow], Error>?
    @ProductPublished private(set) var needsMacPermission = false
    private var setupTimeout: Task<Void, Never>?
    private var setupDeadline: ContinuousClock.Instant?
    private var terminalPending = false
    private var terminalPreviousPhase: Phase?
    private var terminalFailureReason: String?
    private var noticedRelease: (session: String, reason: String)?
    private var releaseDiagnosticPending = false
    private var terminalTimeout: Task<Void, Never>?
    private var localProcess: LocalGuardProcessSession?
    private var client: ScreenGuardClient?
    private var remoteGuard: GatewayGuardLease?
    private var remoteReleaseInFlight = false
    @ProductPublished private(set) var remoteFailure: GatewayError?
    @ProductPublished private(set) var remoteStartFailure: ScreenOperationFailure?
    private var session: String?
    private var apkPath: String?
    private var releasePowerTask: Task<Void, Never>?
    private var idlePolicy = ScreenGuardIdlePolicy()
    private var idleTask: Task<Void, Never>?
    private var restartAfterRestore = false
    private var sleepAfterRestore = false
    private var pendingLocalRelease: ScreenGuardReleaseBehavior?
    private var lastReleaseReceipt: ScreenGuardReply?
    private enum OpeningRelease { case none, awaitingReceipt, confirmed }
    private var openingRelease = OpeningRelease.none
    private var verificationFailure: String?
    private var pressedGeneration: UUID?
    @ProductPublished private var accessibilityPageGeneration: UUID?
    private let openPhoneAccessibilityPage: @MainActor (URL, String) async throws -> Void
    private var setupRetryTask: Task<Void, Never>?
    private var setupRetries = 0
    private var retryAfterScreenWake = false
    private var unlockWaitDeviceID: String?
    private var unlockRechecked = false
    var phoneLocked: (@MainActor () -> Bool?)?
    var phoneCallActive: (@MainActor () -> Bool)?
    private var retryRemoteGuard = false
    private var dismissedStartFailure: ScreenOperationFailure?
    private var handoff: ScreenGuardHandoff?
    private var handoffTimeout: Task<Void, Never>?

    func prepareForOpening(respectingPreference: Bool = false) {
        invalidateWakeUndo()
        openingRelease =
            lastReleaseReceipt?.phase == "released" ? .confirmed : (releasePending ? .awaitingReceipt : .none)
        if !remoteReleaseInFlight {
            releasePowerTask?.cancel()
            releasePowerTask = nil
            if case .requested(let action) = releaseAction { releaseAction = .unconfirmed(action) }
            if lastReleaseReceipt?.phase == "released", phase == .restoring {
                phase = verificationFailure == nil ? .visible : .unavailable
            }
        }
        setupRetries = 0
        setupTouchRetries = 0
        retryAfterScreenWake = false
        retryRemoteGuard = false
        dismissedStartFailure = nil
        suppression = .none
        idlePolicy.reset()
        sessionRequested = !respectingPreference
    }

    func attach(
        owner: UUID, adbURL: URL? = nil, gateway: GatewayConnection? = nil, serial: String, processID: Int32,
        wakeRemote: (@MainActor () async throws -> Void)? = nil,
        sleepRemote: (@MainActor () async throws -> Void)? = nil,
        phoneAwake: (@MainActor () -> Bool?)? = nil,
        phoneActivity: (@MainActor () async -> ScreenGuardActivity?)? = nil,
        deviceID: String? = nil, ready: @escaping @MainActor () -> Bool = { true },
        refreshCapture: @escaping @MainActor () throws -> Void = { throw ScreenGuardError.unavailable },
        verification: MirrorRendererVerification? = nil,
        alive: @escaping @MainActor () -> Bool
    ) {
        defer {
            if preparing == nil, phase != .protected { recordRing(.guardAttachSkipped, .mac) }
        }
        let replacingRemote = phase == .protected && remoteGuard != nil && pulseTask == nil
        let continuing =
            (replacingRemote || handoff?.permits(serial: serial, now: ProcessInfo.processInfo.systemUptime) == true)
            && coverContinues(serial: serial, gateway: gateway)
        if handoff != nil, !continuing { retainInterruptedCover() }
        if (handoff != nil || replacingRemote) && !continuing { stop() }
        if let first = primaryOwner, first.deviceID != (deviceID ?? serial) {
            stop(userInitiated: true)
            suppression = .untilRetry
            return
        }
        if owners[owner] == nil {
            if replacingRemote { ownerOrder.insert(owner, at: 0) } else { ownerOrder.append(owner) }
        }
        owners[owner] = Owner(
            adbURL: adbURL, gateway: gateway, serial: serial, processID: processID, deviceID: deviceID ?? serial,
            wakeRemote: wakeRemote, sleepRemote: sleepRemote, phoneAwake: phoneAwake, phoneActivity: phoneActivity,
            ready: ready,
            refreshCapture: refreshCapture, verification: verification, alive: alive)
        hasOwners = true
        moveConnectionWait()
        if unlockWaitDeviceID == primaryOwner?.deviceID, phoneLocked?() == false {
            unlockWaitDeviceID = nil
            suppression = .none
        }
        startIdleMonitor()
        if continuing {
            verifyHandoff(generation)
            return
        }
        ensureStarted()
    }
    private func coverContinues(serial: String, gateway: GatewayConnection?) -> Bool {
        phase == .protected
            && ((localProcess?.isRunning == true && client?.serial == serial)
                || (remoteGuard?.remaining ?? .zero) > .zero && remoteGuard?.sessionIsOpen == true
                    && gateway?.route == remoteGuard?.connection.route
                    && gateway?.router === remoteGuard?.connection.router)
    }
    private func moveConnectionWait() {
        guard var wait = connectionWait, !matchesCurrentOwner(wait.approval) else { return }
        guard let next = currentOwnerApproval(), next.deviceID == wait.approval.deviceID else {
            connectionWait = nil
            return
        }
        wait.approval = next
        connectionWait = wait
    }
    private func retainInterruptedCover() {
        guard terminalPending, terminalPreviousPhase == .protected,
            hasRearmApproval || handoff != nil, let session
        else { return }
        if let reason = noticed(session) {
            finishRevokedRelease(reason)
        } else if let reason = terminalFailureReason,
            reason == "system_interruption" || reason == "verification_unavailable"
        {
            failed(generation, reason: reason, connectionFailure: true)
        }
    }
    func detach(
        owner: UUID, failed: Bool = false, preservingForHandoff: Bool = false,
        reason: MirrorCloseReason = .transportFailure
    ) {
        let wasPrimary = primaryOwnerID == owner
        if wasPrimary, !reason.appliesSelectedProtectionAction { retainInterruptedCover() }
        let waits = [\ScreenProtectionController.rearmApproval, \.screenWakeApproval, \.rendererWaitApproval]
            .filter { wasPrimary && self[keyPath: $0].map(matchesCurrentOwner) == true }
        if preservingForHandoff, wasPrimary { _ = beginHandoff(allowSameEndpoint: true) }
        ownerOrder.removeAll { $0 == owner }
        owners.removeValue(forKey: owner)
        hasOwners = !owners.isEmpty
        if (handoff == nil || !preservingForHandoff) && owners.isEmpty {
            let request =
                reason.appliesSelectedProtectionAction
                ? nil
                : connectionWait
                    ?? (retryAfterScreenWake ? screenWakeApproval ?? rearmApproval : nil)
                    .map { ConnectionWait(approval: $0, releaseLease: nil, localRelease: nil) }
            if request == nil, phase != .restoring, session == nil, remoteGuard?.resourceID == nil,
                let verificationFailure,
                explanation == ScreenGuardError.message(verificationFailure)
                    || explanation == ScreenGuardError.message("connection_wait")
                    || explanation == Self.phonePageOpenedLine(verificationFailure)
            {
                self.verificationFailure = nil
                explanation = ""
                remoteStartFailure = nil
                remoteFailure = nil
            }
            stop(userInitiated: reason.appliesSelectedProtectionAction)
            connectionWait = request
            if request != nil, phase != .restoring {
                phase = .unavailable
                if explanation.isEmpty { explanation = ScreenGuardError.message("connection_wait") }
            }
            if reason.appliesSelectedProtectionAction { suppression = .untilRetry }
        }
        if owners.isEmpty {
            idleTask?.cancel()
            idleTask = nil
            retryRemoteGuard = false
            dismissedStartFailure = nil
            userADBEnableFailure = nil
        } else if let next = primaryOwner, next.alive() {
            if wasPrimary {
                if coverContinues(serial: next.serial, gateway: next.gateway) {
                    verifyHandoff(generation)
                } else if phase == .preparing, userADBEnableTask == nil {
                    stop()
                    suppression = .none
                }
                moveConnectionWait()
                waits.forEach { self[keyPath: $0] = currentOwnerApproval() }
            }
            if phase != .protected { ensureStarted() }
        }
    }
    func cancelUnownedHandoff(reason: MirrorCloseReason = .transportFailure) {
        if owners.isEmpty, handoff != nil || reason.appliesSelectedProtectionAction {
            stop(userInitiated: reason.appliesSelectedProtectionAction)
            if reason.appliesSelectedProtectionAction { suppression = .untilRetry }
        }
    }

    @discardableResult func beginHandoff(allowSameEndpoint: Bool = false) -> Bool {
        guard shouldProtect, !suppressed, phase == .protected else { return false }
        let serial: String
        if localProcess?.isRunning == true, let client {
            serial = client.serial
        } else if let remoteGuard, remoteGuard.resourceID != nil, remoteGuard.remaining > .zero,
            remoteGuard.sessionIsOpen,
            let owner = primaryOwner, owner.gateway?.route == remoteGuard.connection.route,
            owner.gateway?.router === remoteGuard.connection.router
        {
            serial = owner.serial
        } else {
            return false
        }
        if let handoff { return handoff.permits(serial: serial, now: ProcessInfo.processInfo.systemUptime) }
        guard !owners.isEmpty else { return false }
        handoff = ScreenGuardHandoff(
            serial: serial, now: ProcessInfo.processInfo.systemUptime,
            sessionOwned: remoteGuard != nil)
        if remoteGuard != nil { return true }
        let token = generation
        handoffTimeout = Task { [weak self] in
            do { try await Task.sleep(for: MirrorTiming.guardLease) } catch { return }
            guard let self, generation == token, handoff != nil else { return }
            stop(userInitiated: false)
            suppression = .none
            explanation = L10n.render("화면 연결을 다시 확인하고 있어요.")
            ensureStarted()
        }
        return true
    }
    private var rearmWhenPhoneShares = false
    func phoneSharingChanged(held: Bool) {
        if held {
            rearmWhenPhoneShares = true
            return
        }
        guard rearmWhenPhoneShares else { return }
        rearmWhenPhoneShares = false
        prepareForOpening(respectingPreference: true)
        ensureStarted()
    }
    func phoneLockObserved(_ locked: Bool?) {
        if locked == true { unlockRechecked = false }
        guard locked == false, let device = unlockWaitDeviceID, shouldProtect,
            phase == .unavailable || phase == .visible,
            let owner = primaryOwner, owner.deviceID == device, owner.alive()
        else { return }
        unlockWaitDeviceID = nil
        setupRetries = 0
        suppression = .none
        stampRearmAttempt()
        ensureStarted()
    }
    private func prepareRetry() {
        unlockRechecked = false
        automaticRearmPending = false
        retryAfterScreenWake = false
        retryRemoteGuard = false
        dismissedStartFailure = nil
        userADBEnableFailure = nil
        stop()
        setupRetries = 0
        suppression = .none
    }
    func retry() {
        prepareRetry()
        pressedGeneration = generation
        ensureStarted()
    }
    func requestADBEnable() {
        prepareRetry()
        guard let requestUserADBEnable, let owner = primaryOwner else {
            ensureStarted()
            return
        }
        let token = generation
        let ownerID = primaryOwnerID
        if phase != .restoring { phase = .preparing }
        userADBEnableTask = Task { [weak self] in
            do {
                try await requestUserADBEnable(owner.deviceID)
                guard let self, generation == token, !Task.isCancelled else { return }
                userADBEnableTask = nil
                ensureStarted()
            } catch {
                guard let self, generation == token, !Task.isCancelled else { return }
                userADBEnableTask = nil
                guard primaryOwnerID == ownerID else {
                    ensureStarted()
                    return
                }
                if case PhoneADBUserEnable.Failure.blocked(let reason) = error {
                    userADBEnableFailure = reason
                } else {
                    userADBEnableFailure = "unavailable"
                }
                phase = .unavailable
            }
        }
    }
    func allowMirrorVerification() {
        needsMacPermission = !MirrorFrameProbe.requestPermission()
        if !needsMacPermission { retry() }
    }
    private func openPhoneAccessibility() {
        guard let owner = primaryOwner, let adbURL = owner.adbURL else { return }
        let current = generation
        let open = openPhoneAccessibilityPage
        Task { [weak self] in
            do { try await open(adbURL, owner.serial) } catch { return }
            guard let self, generation == current, let reason = verificationFailure,
                Self.phonePageReasons.contains(reason)
            else { return }
            accessibilityPageGeneration = current
            explanation = Self.phonePageOpenedLine(reason)
        }
    }
    func dismissRemoteStartFailure() {
        if case .gateway(let cause) = remoteStartFailure, remoteFailure == cause { remoteFailure = nil }
        if let remoteStartFailure { dismissedStartFailure = remoteStartFailure }
        let previousPhase = phase
        stop(userInitiated: true)
        suppression = .untilRetry
        if previousPhase == .unavailable { phase = .unavailable }
        remoteStartFailure = nil
    }
    func stop(
        userInitiated: Bool = false, releaseOverride: ScreenGuardReleaseBehavior? = nil,
        releaseReason: String? = nil, releaseInitiator: DiagnosticRingInitiator = .mac
    ) {
        connectionWait = nil
        userADBEnableTask?.cancel()
        userADBEnableTask = nil
        if userInitiated {
            revokeRearmApproval()
            wakeAfterMacAway = false
            restartAfterRestore = false
            rendererWaitApproval = nil
            setupRetryTask?.cancel()
            setupRetryTask = nil
        }
        if remoteReleaseInFlight || (phase == .restoring && !terminalPending) {
            if releaseOverride == .sleep { sleepAfterRestore = true }
            if !remoteReleaseInFlight, releaseOverride != nil || userInitiated {
                pendingLocalRelease = releaseOverride ?? releaseBehavior
            }
            return
        }
        let releasedPhase = terminalPreviousPhase ?? phase
        let recordsRelease = releaseDiagnosticPending
        releaseDiagnosticPending = false
        let recordGuardRelease = recordGuardRelease
        let recordRelease: @MainActor (String?) -> Void = { reason in
            guard recordsRelease else { return }
            let reason =
                ["desktop_stop", "restored"].contains(reason ?? "") ? releaseReason ?? reason : reason ?? releaseReason
            recordGuardRelease(reason, releasedPhase == .protected, userInitiated ? .user : releaseInitiator)
        }
        sleepAfterRestore = false
        openingRelease = .none
        terminalPending = false
        terminalPreviousPhase = nil
        terminalFailureReason = nil
        terminalTimeout?.cancel()
        terminalTimeout = nil
        rendererWaitApproval = nil
        screenWakeApproval = nil
        invalidateWakeUndo()
        let returning = macReturnTask
        macReturnTask?.cancel()
        macReturnTask = nil
        restartAfterRestore = false
        releasePowerTask?.cancel()
        releasePowerTask = nil
        let hasLease = session != nil || remoteGuard?.resourceID != nil || handoff != nil
        let chosenRelease = releaseOverride ?? (userInitiated && hasLease ? releaseBehavior : .show)
        pendingLocalRelease = chosenRelease
        lastReleaseReceipt = nil
        releaseDeviceID = guardDeviceID
        releaseAction = chosenRelease == .show ? .none : .awaitingRelease(chosenRelease)
        handoffTimeout?.cancel()
        handoffTimeout = nil
        handoff = nil
        setupRetryTask?.cancel()
        setupRetryTask = nil
        idlePolicy.reset()
        generation = UUID()
        preparing?.cancel()
        preparing = nil
        openingFailure = nil
        pendingApproval = nil
        probes.cancel()
        verifiedWindowID = nil
        probeWindow = nil
        endRendererVerification()
        discoveryTask?.cancel()
        discoveryTask = nil
        pulseTask?.cancel()
        pulseTask = nil
        cancelSetupTimeout()
        let oldLocal = localProcess
        let oldClient = client
        let oldSession = session
        let oldPath = apkPath
        let oldRemote = remoteGuard
        remoteGuard = nil
        let releaseOwner = primaryOwner
        let needsReceipt = oldSession != nil || oldRemote?.resourceID != nil
        let restoreToken = generation
        localProcess = nil
        if oldClient == nil || oldSession == nil { oldLocal?.retire() }
        client = nil
        session = nil
        apkPath = nil
        phase = needsReceipt ? .restoring : (remoteStartFailure == nil ? .visible : .unavailable)
        if let oldRemote, oldRemote.resourceID != nil {
            remoteReleaseInFlight = true
            releasePowerTask = Task { [weak self] in
                do {
                    let response = try await oldRemote.release(chosenRelease)
                    recordRelease(response.guardReason)
                    guard let self, generation == restoreToken else { return }
                    lastReleaseReceipt = ScreenGuardReply.fromGateway(response)
                    if openingRelease == .awaitingReceipt { openingRelease = .confirmed }
                    if Self.revokesRearmApproval(response.guardReason) {
                        finishRevokedRelease(response.guardReason)
                    }
                    if chosenRelease != .show {
                        releaseAction =
                            response.guardPowerOutcome == .unavailable
                            ? .unconfirmed(chosenRelease) : .acknowledged(chosenRelease)
                    }
                    if sleepAfterRestore {
                        sleepAfterRestore = false
                        releaseAction = .requested(.sleep)
                        do {
                            guard let sleepRemote = releaseOwner?.sleepRemote else { throw GatewayError.closed }
                            try await sleepRemote()
                            guard generation == restoreToken else { return }
                            releaseAction = .none
                        } catch {
                            guard generation == restoreToken else { return }
                            releaseAction = .failed(.sleep)
                        }
                        guard generation == restoreToken else { return }
                    }
                    remoteReleaseInFlight = false
                    if phase == .restoring { phase = verificationFailure == nil ? .visible : .unavailable }
                    confirmWakeRelease(restoreToken)
                    if restartAfterRestore {
                        restartAfterRestore = false
                        ensureStarted()
                    }
                } catch {
                    recordRelease(releaseReason ?? "unavailable")
                    guard let self, generation == restoreToken else { return }
                    remoteReleaseInFlight = false
                    if remoteStartFailure == nil { remoteFailure = error as? GatewayError ?? .closed }
                    pendingWakeUndo = nil
                    phase = .unavailable
                    if sleepAfterRestore {
                        releaseAction = .unconfirmed(.sleep)
                    } else if chosenRelease != .show {
                        releaseAction = .unconfirmed(chosenRelease)
                    }
                    sleepAfterRestore = false
                    if restartAfterRestore {
                        restartAfterRestore = false
                        ensureStarted()
                    }
                }
            }
        }
        if let oldClient, let oldSession {
            Task { [weak self] in
                let response: ScreenGuardReply?
                if let receipt = await oldLocal?.stopAndWaitForRelease() {
                    response = receipt
                } else {
                    let stopped = try? await oldClient.request("stop", session: oldSession)
                    response =
                        oldLocal == nil
                            || [
                                "provider_context_unavailable", "provider_acquire_unavailable",
                                "double_tap_unavailable",
                            ].contains(releaseReason ?? "") ? stopped : nil
                }
                recordRelease(response?.phase == "released" ? response?.reason : releaseReason ?? "unavailable")
                guard let self, generation == restoreToken, phase == .restoring else { return }
                if response?.phase == "released",
                    response?.session == oldSession || (oldLocal != nil && response?.session == nil)
                {
                    lastReleaseReceipt = response
                    if openingRelease == .awaitingReceipt { openingRelease = .confirmed }
                    if Self.revokesRearmApproval(response?.reason) {
                        finishRevokedRelease(response?.reason)
                        verificationFailure = nil
                    }
                    let confirmedAction = pendingLocalRelease ?? chosenRelease
                    pendingLocalRelease = nil
                    sleepAfterRestore = false
                    if confirmedAction == .show {
                        releaseAction = .none
                        phase = verificationFailure == nil ? .visible : .unavailable
                    }
                    confirmWakeRelease(restoreToken)
                    if connectionWait == nil {
                        explanation = verificationFailure.map(ScreenGuardError.message) ?? L10n.render("가리기가 해제되었어요.")
                    }
                    if let oldPath, verificationFailure == nil {
                        applyReleasePower(
                            confirmedAction, client: oldClient, session: oldSession, apkPath: oldPath,
                            token: restoreToken)
                    } else if confirmedAction != .show {
                        releaseAction = .unconfirmed(confirmedAction)
                        phase = .unavailable
                        if restartAfterRestore {
                            restartAfterRestore = false
                            ensureStarted()
                        }
                    }
                    if confirmedAction == .show, restartAfterRestore {
                        restartAfterRestore = false
                        ensureStarted()
                    }
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: MirrorTiming.releaseReceipt)
                guard let self, generation == restoreToken, phase == .restoring, lastReleaseReceipt == nil else {
                    return
                }
                phase = .unavailable
                pendingWakeUndo = nil
                if sleepAfterRestore {
                    releaseAction = .unconfirmed(.sleep)
                } else if let action = pendingLocalRelease, action != .show {
                    releaseAction = .unconfirmed(action)
                }
                pendingLocalRelease = nil
                sleepAfterRestore = false
                explanation = L10n.render("자동 해제 시간이 지났어요. 연결이 끊겨 해제 확인은 받지 못했으니 폰 화면을 확인해 주세요.")
                if restartAfterRestore {
                    restartAfterRestore = false
                    ensureStarted()
                }
            }
        }
        if !needsReceipt { recordRelease(releaseReason ?? "desktop_stop") }
        if oldSession == nil, oldRemote?.resourceID == nil, chosenRelease == .sleep {
            guard let owner = primaryOwner else {
                releaseAction = .failed(.sleep)
                return
            }
            releaseAction = .requested(.sleep)
            releasePowerTask = Task { [weak self] in
                await returning?.value
                guard let self, generation == restoreToken, !Task.isCancelled else { return }
                do {
                    if let adbURL = owner.adbURL {
                        try await sleepPhone(adbURL, owner.serial)
                    } else if let sleepRemote = owner.sleepRemote {
                        try await sleepRemote()
                    } else {
                        throw ScreenGuardError.unavailable
                    }
                    guard generation == restoreToken, !Task.isCancelled else { return }
                    releaseAction = .none
                } catch {
                    guard generation == restoreToken, !Task.isCancelled else { return }
                    releaseAction = .failed(.sleep)
                }
            }
        }
    }
    private func applyReleasePower(
        _ behavior: ScreenGuardReleaseBehavior, client: ScreenGuardClient,
        session: String, apkPath: String, token: UUID
    ) {
        guard behavior != .show, generation == token else { return }
        releaseAction = .requested(behavior)
        releasePowerTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await client.applyReleaseBehavior(behavior, apkPath: apkPath, session: session)
                guard let self, generation == token, !Task.isCancelled else { return }
                releaseAction = .acknowledged(behavior)
                phase = verificationFailure == nil ? .visible : .unavailable
                if restartAfterRestore {
                    restartAfterRestore = false
                    ensureStarted()
                }
            } catch {
                guard let self, generation == token, !Task.isCancelled else { return }
                releaseAction = .failed(behavior)
                phase = .unavailable
                explanation = L10n.render("가리기는 해제했지만 선택한 화면 동작이 적용됐는지 확인하지 못했어요.")
                if restartAfterRestore {
                    restartAfterRestore = false
                    ensureStarted()
                }
            }
        }
    }
    private var releaseWaiters: [UUID: (UUID, CheckedContinuation<Void, Error>)] = [:]
    private var releasePending: Bool {
        if phase == .restoring { return true }
        switch releaseAction {
        case .awaitingRelease, .requested: return true
        default: return false
        }
    }
    private func releaseChanged() {
        for (id, waiter) in releaseWaiters where waiter.0 != generation || !releasePending {
            releaseWaiters.removeValue(forKey: id)?.1.resume()
        }
    }
    private func waitForReleaseChange() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard releasePending else { return }
            try await withCheckedThrowingContinuation { continuation in
                releaseWaiters[id] = (generation, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.releaseWaiters.removeValue(forKey: id)?.1.resume(throwing: CancellationError())
            }
        }
    }
    func finishPendingRelease() async -> ScreenGuardReleaseActionState {
        _ = try? await withOperationDeadline(timeout: .seconds(8)) { try await self.waitForReleaseChange() }
        return releaseAction
    }
    func finishPendingReleaseForOpening() async -> ScreenGuardReleaseActionState {
        let result = await finishPendingRelease()
        guard openingRelease == .confirmed else { return result }
        switch result {
        case .none, .acknowledged, .failed, .unconfirmed: return .none
        case .awaitingRelease, .requested: return result
        }
    }
    private var awaitsRearm: Bool {
        retryRemoteGuard || retryAfterScreenWake || rendererWaitApproval != nil || connectionWait != nil
    }
    private func wakeIdleMonitor() {
        guard idleTask != nil, awaitsRearm else { return }
        idleTask?.cancel()
        idleTask = nil
        startIdleMonitor(after: .seconds(1))
    }
    private func startIdleMonitor(after delay: Duration = .zero) {
        guard !macAway.isAway, idleTask == nil else { return }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            while !Task.isCancelled {
                guard let self else { return }
                await checkIdleProtection()
                let interval = awaitsRearm ? Duration.seconds(1) : MirrorTiming.protectionIdle
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }
    private func reportedRelease(_ approval: RearmApproval, owner: Owner) async -> ScreenGuardReleaseReason? {
        let gateway: GatewayConnection?
        if let gatewayConnection {
            gateway = try? await gatewayConnection(approval.deviceID)
        } else {
            gateway = owner.gateway
        }
        guard let router = gateway?.router, !router.isClosed, let reason = router.guardReleaseReason,
            reason != .unknown,
            reason.permitsRestoration || router.guardReleaseReasonAt >= protectedAt
        else { return nil }
        return reason
    }
    func checkIdleProtection(now: TimeInterval = ProcessInfo.processInfo.systemUptime) async {
        guard !macAway.isAway, !pausedForMacAway else { return }
        if wakeAfterMacAway, hasRearmApproval, shouldProtect, !suppressed {
            ensureStarted()
            return
        }
        if let recovery = connectionWait {
            let approval = recovery.approval
            guard matchesRequestedOwner(approval), shouldProtect, phase == .unavailable,
                let owner = primaryOwner, owner.alive(),
                gatewayConnection != nil || owner.gateway?.router.isClosed != true
            else { return }
            let token = generation
            var releaseReason: String?
            if let lease = recovery.releaseLease {
                if lease.sessionIsOpen, lease.resourceID != nil { _ = try? await lease.release(.show) }
                if let reason = lease.releaseReason {
                    releaseReason = reason
                } else {
                    guard !lease.sessionIsOpen, let reason = await reportedRelease(approval, owner: owner) else {
                        return
                    }
                    if !reason.permitsRestoration { releaseReason = reason.rawValue }
                }
            } else if let local = recovery.localRelease {
                let saved = lastReleaseReceipt.flatMap { $0.session == local.session ? $0 : nil }
                if saved == nil, owner.adbURL == nil {
                    guard let reason = await reportedRelease(approval, owner: owner) else { return }
                    if !reason.permitsRestoration { releaseReason = reason.rawValue }
                } else {
                    let client =
                        owner.adbURL.map { ScreenGuardClient(executableURL: $0, serial: owner.serial) } ?? local.client
                    let receipt: ScreenGuardReply?
                    if let saved {
                        receipt = saved
                    } else {
                        receipt = try? await client.request("status", session: local.session)
                    }
                    guard let reason = receipt?.release(of: local.session, noticed: noticed(local.session))?.reason
                    else {
                        guard token == generation, connectionWait != nil, receipt?.phase == "idle",
                            receipt?.accessibilityReady == false
                        else { return }
                        connectionWait?.accessibilityOffReplies += 1
                        if connectionWait?.accessibilityOffReplies == Self.accessibilityReturnReplies {
                            failed(token, reason: "accessibility_required")
                        }
                        return
                    }
                    releaseReason = reason
                }
            }
            guard token == generation, connectionWait != nil,
                matchesRequestedOwner(approval)
            else { return }
            if recovery.localRelease != nil, releaseReason == ScreenGuardReleaseReason.serviceReconnected.rawValue {
                guard !Task.isCancelled, matchesCurrentOwner(approval), rearmApproval?.deviceID == approval.deviceID,
                    shouldProtect, phase == .unavailable, owner.alive()
                else { return }
                suppression = .none
                stampRearmAttempt()
                ensureStarted(afterReplacement: recovery)
                return
            }
            if recovery.localRelease != nil, hasRearmApproval, let reason = releaseReason {
                if reason == "screen_off" { revokeRearmApproval() }
                verificationFailure = nil
                handleRelease(
                    reason: ["desktop_stop", "restored", "display_changed"].contains(reason) ? "heartbeat_lost" : reason
                )
                return
            }
            if let reason = releaseReason,
                !ScreenGuardRecoveryPolicy.automaticallyRearms(reason),
                !["desktop_stop", "restored", "display_changed"].contains(reason)
            {
                if reason == "screen_off" { revokeRearmApproval() }
                handleRelease(reason: reason)
                return
            }
            let activity = await readOwnerActivity(owner)
            guard !Task.isCancelled, token == generation, connectionWait != nil,
                matchesRequestedOwner(approval), shouldProtect, phase == .unavailable,
                owner.alive(), (activity?.awake ?? owner.phoneAwake?()) == true
            else { return }
            connectionWait = nil
            suppression = .none
            stampRearmAttempt()
            ensureStarted()
            return
        }
        if let approval = rendererWaitApproval {
            guard matchesCurrentOwner(approval), shouldProtect, phase == .unavailable,
                let owner = primaryOwner, owner.alive(), owner.ready()
            else { return }
            rendererWaitApproval = nil
            suppression = .none
            ensureStarted()
            return
        }
        if retryRemoteGuard, let owner = primaryOwner, owner.adbURL == nil {
            let awake = owner.phoneAwake?()
            guard hasRearmApproval, shouldProtect, phase == .unavailable, owner.alive(), awake == true else { return }
            suppression = .none
            stampRearmAttempt()
            ensureStarted()
            return
        }
        if retryAfterScreenWake, hasScreenWakeApproval, shouldProtect, phase == .unavailable,
            let owner = primaryOwner, owner.alive()
        {
            let token = generation
            let activity = await readOwnerActivity(owner)
            guard !Task.isCancelled, generation == token, retryAfterScreenWake, hasScreenWakeApproval,
                shouldProtect, phase == .unavailable, owner.alive()
            else { return }
            guard (activity?.awake ?? owner.phoneAwake?()) == true else { return }
            retryAfterScreenWake = false
            setupRetries = 0
            suppression = .none
            stampRearmAttempt()
            ensureStarted()
            return
        }
        guard canMeasureIdle, let owner = primaryOwner, owner.alive() else {
            idlePolicy.reset()
            return
        }
        let token = generation
        let activity = await readOwnerActivity(owner)
        guard !Task.isCancelled, generation == token, owner.alive() else { return }
        guard canMeasureIdle else {
            idlePolicy.reset()
            return
        }
        if idlePolicy.shouldProtect(
            activity: activity, now: now,
            timeout: TimeInterval(idleMinutes * 60))
        {
            suppression = .none
            ensureStarted()
        }
    }
    private var canMeasureIdle: Bool {
        shouldProtect && suppression != .untilRetry && idleMinutes > 0 && phase == .visible
            && phoneCallActive?() != true
    }
    private func readOwnerActivity(_ owner: Owner) async -> ScreenGuardActivity? {
        if let adbURL = owner.adbURL { return await readActivity(adbURL, owner.serial) }
        return await owner.phoneActivity?()
    }
    private func ensureStarted(afterReplacement recovery: ConnectionWait? = nil) {
        guard userADBEnableTask == nil else { return }
        if macAway.isAway {
            if shouldProtect, !suppressed, owners.values.contains(where: { $0.alive() }) {
                macAway.deferProtection()
                pausedForMacAway = macAway.pausedForMacAway
            }
            return
        }
        guard macReturnTask == nil else { return }
        if phase == .restoring || remoteReleaseInFlight, shouldProtect, !suppressed {
            restartAfterRestore = true
            return
        }
        guard shouldProtect, !suppressed, phase != .restoring, preparing == nil, localProcess == nil,
            remoteGuard == nil, var owner = primaryOwner, owner.alive()
        else { return }
        if wakeAfterMacAway {
            let token = generation
            let power = releasePowerTask
            macReturnTask = Task { [weak self] in
                await power?.value
                guard let self, !Task.isCancelled, generation == token else { return }
                guard !macAway.isAway, owner.alive() else {
                    macReturnTask = nil
                    ensureStarted()
                    return
                }
                wakeAfterMacAway = false
                if let adbURL = owner.adbURL {
                    try? await wakePhone(adbURL, owner.serial)
                } else if let wakeRemote = owner.wakeRemote {
                    do { try await wakeRemote() } catch {
                        guard generation == token, !Task.isCancelled else { return }
                        remoteFailure = error as? GatewayError ?? .closed
                        macReturnTask = nil
                        phase = .unavailable
                        if hasRearmApproval, Self.remoteStartRetries(error) {
                            wakeAfterMacAway = true
                            retryRemoteGuard = true
                        } else {
                            suppression = .untilRetry
                        }
                        return
                    }
                }
                guard !Task.isCancelled, generation == token, !macAway.isAway else { return }
                macReturnTask = nil
                ensureStarted()
            }
            return
        }
        invalidateWakeUndo()
        connectionWait = nil
        unlockWaitDeviceID = nil
        rendererWaitApproval = nil
        screenWakeApproval = nil
        remoteStartFailure = nil
        remoteFailure = nil
        openingFailure = nil
        userADBEnableFailure = nil
        lastReleaseReceipt = nil
        needsMacPermission = false
        guardDeviceID = owner.deviceID
        pendingApproval = currentOwnerApproval()
        releaseDiagnosticPending = true
        phase = .preparing
        explanation = ""
        verificationFailure = nil
        let token = generation
        preparing = Task { [weak self] in
            guard let self, token == generation, !Task.isCancelled, owner.alive() else { return }
            var retryDelay = 0.5
            while token == generation, shouldProtect, owner.alive(), !Task.isCancelled {
                recordRing(.guardAttempt, .mac)
                releaseDiagnosticPending = true
                do {
                    guard token == generation, !macAway.isAway, !Task.isCancelled else { throw CancellationError() }
                    if owner.gateway != nil, let gatewayConnection {
                        let gateway = try await gatewayConnection(owner.deviceID)
                        guard token == generation, !Task.isCancelled,
                            let approval = pendingApproval, matchesRequestedOwner(approval)
                        else { throw CancellationError() }
                        owner.gateway = gateway
                        owners[approval.ownerID]?.gateway = gateway
                        pendingApproval = currentOwnerApproval()
                    }
                    guard pendingApproval.map(matchesCurrentOwner) == true else {
                        if pendingApproval.map(matchesRequestedOwner) == true { throw GatewayError.closed }
                        throw ScreenGuardError.rejected("owner_changed")
                    }
                    if let gateway = owner.gateway {
                        guard gateway.capabilities.contains("remoteGuardV1") else {
                            throw GatewayError.unsupportedProfile
                        }
                        let remote = GatewayGuardLease(gateway)
                        remoteGuard = remote
                        remoteFailure = nil
                        let receipt = try await remote.acquire()
                        guard token == generation, shouldProtect, !Task.isCancelled else {
                            if receipt.guardPhase == .released { return }
                            let action: ScreenGuardReleaseBehavior = macAway.isAway ? .sleep : .show
                            await Task {
                                do { _ = try await remote.release(action) } catch {
                                    ProductDiagnostics.shared.recordFailure(error)
                                }
                            }.value
                            return
                        }
                        if receipt.guardPhase == .released, receipt.guardReason == "screen_off",
                            owner.phoneAwake?() == false
                        {
                            throw ScreenGuardError.rejected("screen_not_on")
                        }
                        if receipt.guardPhase == .released, !suppressed,
                            remote.sessionIsOpen, pendingApproval.map(matchesCurrentOwner) == true,
                            Self.retriesOpeningRelease(receipt.guardReason)
                        {
                            recordGuardRelease(receipt.guardReason, false, .phone)
                            releaseDiagnosticPending = false
                            remoteGuard = nil
                            if token == generation { openingFailure = .released(receipt.guardReason ?? "unavailable") }
                            try await Task.sleep(for: .seconds(retryDelay))
                            retryDelay = min(5, retryDelay * 2)
                            continue
                        }
                        if receipt.guardPhase != .released {
                            retryRemoteGuard = false
                            retryAfterScreenWake = false
                        }
                        receivedRemote(receipt, token: token)
                        if token == generation { preparing = nil }
                        return
                    }
                    guard let adbURL = owner.adbURL else { throw ScreenGuardError.unavailable }
                    let bridge = ScreenGuardClient(executableURL: adbURL, serial: owner.serial)
                    let reply = try await preparePhone(bridge)
                    guard let session = reply.session, let path = reply.apkPath else {
                        throw ScreenGuardError.invalidReply
                    }
                    guard token == generation, shouldProtect, owner.alive(), !Task.isCancelled else {
                        let released = try? await bridge.request("stop", session: session)
                        if macAway.isAway, released?.phase == "released" {
                            try? await bridge.applyReleaseBehavior(.sleep, apkPath: path, session: session)
                        }
                        return
                    }
                    retryAfterScreenWake = false
                    self.client = bridge
                    self.session = session
                    self.apkPath = path
                    try await spawn(
                        owner,
                        command: ScreenGuardClient.shellCommand(
                            apkPath: path, session: session,
                            physicalRootProbe: reply.physicalRootProbe == true), token: token)
                } catch {
                    if token == generation, owner.gateway != nil, !Task.isCancelled, !(error is CancellationError) {
                        ProductDiagnostics.shared.recordScreenPreparationFailure(error, stage: .remoteGuardStart)
                    }
                    if token == generation, !Task.isCancelled, ApprovedUSBScreenBootstrap.isRequired(error),
                        let restoreHelper
                    {
                        remoteGuard = nil
                        do {
                            if try await restoreHelper(owner.deviceID) {
                                if token == generation { openingFailure = .start(.classify(error)) }
                                try await Task.sleep(for: .seconds(retryDelay))
                                retryDelay = min(5, retryDelay * 2)
                                continue
                            }
                        } catch {
                            if ScreenOperationFailure.classify(error).offersConnectionRepair {
                                if token == generation { openingFailure = .start(.classify(error)) }
                                do { try await Task.sleep(for: .seconds(retryDelay)) } catch { break }
                                retryDelay = min(5, retryDelay * 2)
                                continue
                            }
                            if error is CancellationError { break }
                        }
                    }
                    if var wait = recovery, token == generation, !Task.isCancelled, session == nil,
                        rearmApproval?.deviceID == wait.approval.deviceID, matchesCurrentOwner(wait.approval),
                        shouldProtect, !suppressed,
                        wait.prepareFailures + 1 < Self.accessibilityReturnReplies, Self.replacementNotReady(error)
                    {
                        wait.prepareFailures += 1
                        failed(token, reason: "unavailable", connectionFailure: true)
                        connectionWait = wait
                        return
                    }
                    let retryConnection = (recovery == nil || session != nil) && Self.remoteStartRetries(error)
                    let waitingForSecurityWindow: Bool
                    if case ScreenGuardError.rejected("system_interruption") = error {
                        waitingForSecurityWindow = recovery == nil
                    } else {
                        waitingForSecurityWindow = false
                    }
                    if token == generation, !suppressed, session == nil,
                        remoteGuard?.resourceID == nil, pendingApproval.map(matchesCurrentOwner) == true,
                        waitingForSecurityWindow
                            || (owner.gateway != nil && (remoteGuard == nil || remoteGuard?.sessionIsOpen == true)
                                && retryConnection)
                    {
                        remoteGuard = nil
                        openingFailure = .start(.classify(error))
                        do { try await Task.sleep(for: .seconds(retryDelay)) } catch { break }
                        retryDelay = min(5, retryDelay * 2)
                        continue
                    }
                    if token == generation {
                        let startFailure = ScreenOperationFailure.classify(error)
                        if owner.gateway == nil || !automaticRearmPending || startFailure != dismissedStartFailure {
                            remoteFailure = error as? GatewayError
                            if owner.gateway != nil {
                                remoteStartFailure = startFailure
                                dismissedStartFailure = nil
                            }
                        }
                        if case ScreenGuardError.rejected(let reason) = error {
                            remoteFailure = nil
                            remoteStartFailure = nil
                            retryRemoteGuard = false
                            if remoteGuard?.resourceID == nil { remoteGuard = nil }
                            if Self.revokesRearmApproval(reason) || reason == "phone_permission" {
                                revokeRearmApproval()
                                if recovery != nil { pendingApproval = nil }
                            }
                            retryAfterScreenWake = reason == "screen_not_on"
                            failed(token, reason: reason)
                        } else {
                            retryAfterScreenWake = false
                            if hasRearmApproval, owner.adbURL == nil, owner.gateway != nil, retryConnection {
                                waitForRemoteScreen(Self.remoteStartInitiator(error))
                            } else {
                                retryRemoteGuard = false
                            }
                            failed(token, reason: "unavailable", connectionFailure: retryConnection)
                        }
                    }
                }
                break
            }
            if token == generation { preparing = nil }
        }
    }
    private func spawn(_ owner: Owner, command: String, token: UUID) async throws {
        guard let adbURL = owner.adbURL else { throw ScreenGuardError.unavailable }
        try await ADBServerStartupGate.prepare(executableURL: adbURL)
        guard token == generation, shouldProtect, owner.alive(), !Task.isCancelled else { throw CancellationError() }
        let lifetime = LocalGuardProcessSession(
            executableURL: adbURL,
            arguments: ["-s", owner.serial, "shell", "-T", command]
        ) { [weak self] event in
            guard let self, token == self.generation else { return }
            switch event {
            case .reply(let reply), .released(let reply): self.received(reply, token: token)
            case .failure(let failure):
                let reason: String
                switch failure {
                case .helperError: reason = "helper_error"
                case .heartbeatLost: reason = "heartbeat_lost"
                case .unavailable, .stopTimedOut: reason = "unavailable"
                }
                if let terminalFailureReason = self.terminalFailureReason {
                    self.failed(
                        token, reason: terminalFailureReason,
                        connectionFailure: self.terminalPreviousPhase == .protected
                            && !Self.revokesRearmApproval(terminalFailureReason))
                } else {
                    self.failed(
                        token, reason: reason, connectionFailure: reason == "unavailable" || reason == "heartbeat_lost")
                }
            }
        }
        localProcess = lifetime
        do { try await lifetime.start() } catch {
            lifetime.retire()
            if localProcess === lifetime { localProcess = nil }
            throw error
        }
        guard token == generation, localProcess === lifetime, shouldProtect, owner.alive(), !Task.isCancelled else {
            lifetime.retire()
            throw CancellationError()
        }
        startSetupTimeout(token: token, after: windowSetupTimeout, reason: "setup_timeout")
    }
    private func startSetupTimeout(token: UUID, after duration: Duration, reason: String) {
        cancelSetupTimeout()
        let deadline = ContinuousClock.now + duration
        setupDeadline = deadline
        setupTimeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, generation == token, phase == .preparing, setupDeadline == deadline else { return }
            failed(token, reason: reason)
        }
    }
    private func cancelSetupTimeout() {
        setupTimeout?.cancel()
        setupTimeout = nil
        setupDeadline = nil
    }
    private func receivedRemote(_ reply: V2GatewayResult, token: UUID) {
        guard let value = ScreenGuardReply.fromGateway(reply) else {
            failed(token)
            return
        }
        received(value, token: token)
    }
    private func sendProof(_ proof: LocalGuardProcessSession.Proof, token: UUID, current: @MainActor () -> Bool)
        async throws
    {
        guard current() else { throw CancellationError() }
        if let remoteGuard {
            do {
                let reply = try await remoteGuard.proof(proof.rawValue)
                guard current() else { return }
                receivedRemote(reply, token: token)
            } catch {
                guard current() else { throw CancellationError() }
                remoteFailure = error as? GatewayError
                if phase == .preparing {
                    remoteStartFailure = .classify(error)
                    failed(token, reason: "unavailable", connectionFailure: Self.remoteStartRetries(error))
                }
                throw error
            }
        } else {
            guard let localProcess else { throw ScreenGuardError.unavailable }
            try localProcess.send(proof)
        }
    }
    private func received(_ reply: ScreenGuardReply, token: UUID) {
        guard token == generation else { return }
        switch reply.phase {
        case "probe_visible": verifyMirror(token, blackoutVisible: true)
        case "probe_physical": verifyPhysicalRootMirror(token)
        case "probe_hidden": verifyMirror(token, blackoutVisible: false)
        case "active":
            guard !suppressed, phase != .restoring, phase != .unavailable else { return }
            retryAfterScreenWake = false
            retryRemoteGuard = false
            if phase != .protected {
                guard let approval = pendingApproval, matchesCurrentOwner(approval) else {
                    failed(token, reason: "owner_changed")
                    return
                }
                rearmApproval = approval
                pendingApproval = nil
                RelayRuntimeMetrics.shared.record("screen.guard.protected")
                if automaticRearmPending {
                    RelayRuntimeMetrics.shared.record("screen.guard.rearmVerified")
                    recordRing(.guardRearmProtected, .phone)
                }
                automaticRearmPending = false
                phase = .protected
                openingFailure = nil
                setupRetries = 0
                setupTouchRetries = 0
                protectedAt = ProcessInfo.processInfo.systemUptime
                endRendererVerification()
                cancelSetupTimeout()
                beginPulses(token)
            }
        case "restore_pending", "error":
            guard localProcess != nil else { return }
            if let session, let reason = reply.reason, Self.revokesRearmApproval(reason) {
                noticedRelease = (session, reason)
            }
            if terminalPending {
                if reply.phase == "restore_pending", let reason = reply.reason,
                    Self.revokesRearmApproval(reason) || ScreenGuardRecoveryPolicy.automaticallyRearms(reason)
                {
                    terminalFailureReason = reason
                }
                return
            }
            terminalPending = true
            terminalPreviousPhase = phase
            if reply.phase == "error" || (phase == .protected && reply.reason == "system_interruption") {
                terminalFailureReason = reply.reason ?? "helper_error"
            }
            phase = .restoring
            localProcess?.pausePulses()
            pulseTask?.cancel()
            pulseTask = nil
            cancelSetupTimeout()
            explanation = L10n.render("폰의 가리기 해제를 확인하고 있어요.")
            terminalTimeout = Task { [weak self] in
                do { try await Task.sleep(for: MirrorTiming.releaseReceipt) } catch { return }
                guard let self, generation == token, terminalPending else { return }
                failed(token, reason: "heartbeat_lost")
            }
        case "released":
            guard reply.session == nil || reply.session == session else {
                failed(token, reason: "unavailable")
                return
            }
            let reason =
                ["restored", "desktop_stop"].contains(reply.reason ?? "")
                ? terminalFailureReason ?? reply.reason : reply.reason
            terminalFailureReason = nil
            handleRelease(reason: reason, receipt: reply)
        default: failed(token)
        }
    }
    func handleRelease(reason: String?, receipt: ScreenGuardReply? = nil) {
        let approved = hasRearmApproval
        let retryApproval = approved ? rearmApproval : pendingApproval
        let releasedPhase = terminalPreviousPhase ?? phase
        let sameOpening = pendingApproval.map(matchesCurrentOwner) ?? false
        let setupRetry =
            releasedPhase == .preparing && sameOpening
            && Self.confirmedReleaseFailure(reason) && Self.canRetrySetup(reason ?? "")
        let idleAfterCall = waitsForIdleAfterCall(reason)
        if Self.revokesRearmApproval(reason) { revokeRearmApproval() }
        if Self.confirmedReleaseFailure(reason), !setupRetry {
            session = nil
            failed(generation, reason: reason ?? "unavailable", releaseInitiator: .phone)
            return
        }
        if idleAfterCall { verificationFailure = nil }
        let localRelease = releasedPhase == .protected && (reason == "drag" || reason == "local_release")
        let hadLease = remoteGuard != nil || (client != nil && session != nil && apkPath != nil)
        let restartForDisplay =
            reason == "display_changed" && shouldProtect && !suppressed
            && ((releasedPhase == .protected && approved) || (releasedPhase == .preparing && sameOpening))
            && owners.values.contains(where: { $0.alive() })
        session = nil
        stop(releaseReason: reason, releaseInitiator: .phone)
        if phase != .unavailable { phase = .visible }
        suppression = localRelease || idleAfterCall ? .untilIdle : .untilRetry
        explanation = reason == "setup_touch" ? L10n.render("폰을 눌러 가리기를 멈췄어요.") : L10n.render("가리기가 해제되었어요.")
        pulseTask?.cancel()
        pulseTask = nil
        cancelSetupTimeout()
        if localRelease, hadLease { lastReleaseReceipt = receipt }
        if reason == "unlock_required", releasedPhase == .preparing, sameOpening {
            waitForUnlock(retryApproval?.deviceID)
        }
        if !idleAfterCall,
            [
                "locked", "unlock_required", "call", "phone_permission_revoked", "permission_revoked",
                "accessibility_conflict", "input_incompatible", "screen_off",
            ].contains(reason ?? "")
        {
            phase = .unavailable
            retryAfterScreenWake = reason == "screen_off" && approved
            if let line = Self.releaseExplanation(reason ?? "", rearms: retryAfterScreenWake) { explanation = line }
            if coversOnUnlock { explanation = Self.unlockWaitLine }
        }
        if let owner = primaryOwner, owner.adbURL == nil, owner.gateway != nil,
            reason == "screen_off", approved
        {
            waitForRemoteScreen(.phone)
        } else {
            retryRemoteGuard = false
        }
        wakeIdleMonitor()
        let environmentRetry =
            (approved || (releasedPhase == .preparing && sameOpening && reason == "system_interruption"))
            && ScreenGuardRecoveryPolicy.automaticallyRearms(reason ?? "")
        let touchRetry = reason == "setup_touch" && setupTouchRetries < 1
        if touchRetry { setupTouchRetries += 1 }
        if restartForDisplay || environmentRetry || touchRetry || setupRetry,
            let retryApproval, matchesCurrentOwner(retryApproval)
        {
            let token = generation
            let releasedExplanation = explanation
            phase = .preparing
            if setupRetry { openingFailure = .released(reason ?? "unavailable") }
            explanation = L10n.render("가리기 상태를 다시 확인하고 있어요.")
            let delay =
                setupRetry
                ? Duration.seconds(AutomaticReadCoordinator.busyDelay(setupRetries))
                : restartForDisplay ? MirrorTiming.displayRearm : MirrorTiming.environmentRearm
            setupRetryTask = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, generation == token else { return }
                await recordDiagnostic("screen.guard.rearmAttempt")
                guard generation == token, !Task.isCancelled else { return }
                setupRetryTask = nil
                guard shouldProtect, matchesCurrentOwner(retryApproval),
                    owners.values.contains(where: { $0.alive() })
                else {
                    phase = .visible
                    explanation = releasedExplanation
                    return
                }
                setupRetries = setupRetry ? min(setupRetries + 1, 4) : 0
                suppression = .none
                stampRearmAttempt()
                ensureStarted()
            }
        }
    }
    private func probeFailed(_ error: Error, token: UUID) {
        let reason: String
        if case ScreenGuardError.rejected(let code) = error { reason = code } else { reason = "mac_capture_failed" }
        failed(token, reason: reason, connectionFailure: remoteGuard?.sessionIsOpen == false)
    }
    private func verifyPhysicalRootMirror(_ token: UUID) {
        guard let owner = primaryOwner, phase == .preparing else {
            failed(token)
            return
        }
        probes.start(
            generation: token, guardIsCurrent: { [weak self] in self?.generation == token },
            failed: { [weak self] error in self?.probeFailed(error, token: token) }
        ) { [weak self] current in
            guard let self, current(), phase == .preparing else { return }
            let refresh: @MainActor () throws -> Void = { [weak self] in
                guard let self, current(), phase == .preparing else { throw CancellationError() }
                for current in owners.values {
                    guard current.alive() else { throw ScreenGuardError.unavailable }
                    try current.refreshCapture()
                }
            }
            try refresh()
            let verified = try await verifyFrame(owner.processID, false, nil, probeWindow, refresh)
            guard current(), phase == .preparing, owner.alive() else { return }
            verifiedWindowID = verified
            try await sendProof(.physical, token: token, current: current)
        }
    }
    private func verifyMirror(_ token: UUID, blackoutVisible: Bool) {
        guard let owner = primaryOwner, phase == .preparing else {
            failed(token)
            return
        }
        probes.start(
            generation: token, guardIsCurrent: { [weak self] in self?.generation == token },
            failed: { [weak self] error in self?.probeFailed(error, token: token) }
        ) { [weak self] current in
            guard let self, current(), phase == .preparing else { return }
            let refresh: @MainActor () throws -> Void = { [weak self] in
                guard let self, current(), phase == .preparing else { throw CancellationError() }
                for current in owners.values {
                    guard current.alive() else { throw ScreenGuardError.unavailable }
                    try current.refreshCapture()
                }
            }
            if probeWindow == nil {
                let windows: [SCWindow]
                if let discoveryTask {
                    windows = try await discoveryTask.value
                } else {
                    windows = try await waitForWindows(owners.values.map(\.processID))
                }
                guard current(), phase == .preparing else { return }
                probeWindow = windows.filter { $0.owningApplication?.processID == owner.processID }
                    .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
            }
            let verified: UInt32?
            if let verification = owner.verification, blackoutVisible || rendererVerification != nil {
                if blackoutVisible {
                    endRendererVerification()
                    rendererVerification = verification
                    try await verification.begin()
                    guard current(), phase == .preparing else { return }
                    try refresh()
                    try await verification.black()
                } else {
                    guard let verification = rendererVerification else { throw ScreenGuardError.unavailable }
                    try verification.beginContent()
                    try refresh()
                    try await verification.content()
                }
                guard current(), phase == .preparing else { return }
                verified = probeWindow?.windowID
            } else {
                if !blackoutVisible {
                    try refresh()

                }
                verified = try await verifyFrame(
                    owner.processID, blackoutVisible, verifiedWindowID, probeWindow, refresh)
            }
            guard current(), phase == .preparing else { return }
            guard let verified, owner.alive() else {
                failed(token)
                return
            }
            if blackoutVisible {
                verifiedWindowID = verified
            } else if verifiedWindowID != verified {
                failed(token)
                return
            }
            if !blackoutVisible { endRendererVerification() }
            try await sendProof(blackoutVisible ? .visible : .hidden, token: token, current: current)
        }
    }

    private func endRendererVerification() {
        let verification = rendererVerification
        rendererVerification = nil
        verification?.end()
    }

    private func beginPulses(_ token: UUID) {
        pulseTask?.cancel()
        if let remoteGuard {
            pulseTask = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        try await remoteGuard.waitForRenewal()
                        guard let self, generation == token, phase == .protected else { return }
                        guard remoteGuard.sessionIsOpen else {
                            failed(token, reason: "heartbeat_lost")
                            return
                        }
                        let replacingRenderer =
                            handoff.map {
                                $0.permits(serial: $0.serial, now: ProcessInfo.processInfo.systemUptime)
                            } ?? false
                        guard owners.values.contains(where: { $0.alive() }) || replacingRenderer else {
                            pulseTask = nil
                            return
                        }
                        let reply = try await remoteGuard.renew()
                        receivedRemote(reply, token: token)
                    } catch {
                        guard let self, generation == token, !Task.isCancelled else { return }
                        if !remoteGuard.canRetryRenewal(after: error) {
                            failed(token, reason: "heartbeat_lost")
                            return
                        }
                        try? await Task.sleep(for: min(.milliseconds(500), remoteGuard.remaining))
                    }
                }
            }
            return
        }
        guard let localProcess else {
            failed(token)
            return
        }
        do {
            try localProcess.beginPulses(delayed: { [recordDiagnostic] in
                Task { await recordDiagnostic("screen.guard.pulseDelayed") }
            })
        } catch {
            failed(token, reason: "heartbeat_lost")
            return
        }
    }

    private func verifyHandoff(_ token: UUID) {
        handoffTimeout?.cancel()
        handoffTimeout = nil
        handoff = nil
        rearmApproval = currentOwnerApproval()
        protectedAt = ProcessInfo.processInfo.systemUptime
        if remoteGuard != nil, pulseTask == nil { beginPulses(token) }
    }

    private func failed(
        _ token: UUID, reason: String = "mirror_verification", connectionFailure: Bool = false,
        releaseInitiator: DiagnosticRingInitiator = .mac
    ) {
        guard token == generation else { return }
        let pressed = pressedGeneration == token
        pressedGeneration = nil
        if automaticRearmPending, !rearmFailureStamped {
            recordRing(.guardRearmFailed, .mac)
            rearmFailureStamped = true
        }
        let wasPreparing = (terminalPreviousPhase ?? phase) == .preparing
        let expiredHandoff = handoff != nil && (reason == "heartbeat_lost" || connectionFailure) ? rearmApproval : nil
        let connectingOpening =
            wasPreparing && connectionFailure && pendingApproval.map(matchesRequestedOwner) == true
            ? pendingApproval : expiredHandoff
        let retrySetup = wasPreparing && Self.canRetrySetup(reason)
        let receiptClient = client
        let receiptSession = session
        let receiptApproval = pendingApproval ?? rearmApproval
        let opening =
            reason == "renderer_wait" && session == nil && remoteGuard == nil
            ? pendingApproval : nil
        let wakingOpening =
            reason == "screen_not_on" && wasPreparing && session == nil && remoteGuard == nil
            ? pendingApproval : nil
        let unlocking = reason == "unlock_required" && wasPreparing ? pendingApproval?.deviceID : nil
        let heartbeatApproval =
            (reason == "heartbeat_lost" || connectionFailure) && hasRearmApproval
                && (phase == .protected || terminalPending) ? rearmApproval : nil
        let recoveryLease = heartbeatApproval != nil ? remoteGuard : nil
        let localRelease =
            heartbeatApproval != nil || expiredHandoff != nil
            ? receiptSession.flatMap { session in
                receiptClient.map { (client: $0, session: session) }
            } : nil
        let safeReason =
            reason.count <= 64 && reason.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "_") })
            ? reason : "mirror_verification"
        verificationFailure = safeReason
        needsMacPermission = safeReason == "mac_capture_permission"
        let recordDiagnostic = recordDiagnostic
        Task { await recordDiagnostic("screen.guard." + safeReason.replacingOccurrences(of: "_", with: ".")) }
        stop(releaseReason: safeReason, releaseInitiator: releaseInitiator)
        suppression = .untilRetry
        connectionWait = (connectingOpening ?? heartbeatApproval)
            .map { ConnectionWait(approval: $0, releaseLease: recoveryLease, localRelease: localRelease) }
        waitForUnlock(unlocking)
        let failureLine =
            unlocking != nil && coversOnUnlock
            ? Self.unlockWaitLine
            : ScreenGuardError.message(connectionWait != nil ? "connection_wait" : safeReason)
        if let opening, matchesCurrentOwner(opening) { rendererWaitApproval = opening }
        if let wakingOpening, matchesCurrentOwner(wakingOpening) { screenWakeApproval = wakingOpening }
        wakeIdleMonitor()
        if phase == .restoring {
            explanation = failureLine
        } else {
            phase = .unavailable
            explanation = failureLine
        }
        if pressed, Self.phonePageReasons.contains(safeReason), connectionWait == nil { openPhoneAccessibility() }
        if connectionWait == nil, wasPreparing, receiptClient != nil, receiptSession != nil {
            let retryToken = generation
            setupRetryTask = Task { [weak self] in
                _ = await self?.finishPendingRelease()
                let delay = AutomaticReadCoordinator.busyDelay(self?.setupRetries ?? 0)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, generation == retryToken, shouldProtect,
                    let receiptApproval, matchesCurrentOwner(receiptApproval),
                    owners.values.contains(where: { $0.alive() })
                else { return }
                var shouldRetry = false
                if let receiptClient, let receiptSession {
                    let receipt: ScreenGuardReply?
                    if let saved = lastReleaseReceipt, saved.session == receiptSession {
                        receipt = saved
                    } else {
                        receipt = try? await receiptClient.request("status", session: receiptSession)
                    }
                    guard generation == retryToken, shouldProtect, !Task.isCancelled,
                        matchesCurrentOwner(receiptApproval)
                    else { return }
                    guard let receipt = receipt?.release(of: receiptSession, noticed: noticed(receiptSession)) else {
                        setupRetryTask = nil
                        return
                    }
                    if Self.revokesRearmApproval(receipt.reason) {
                        revokeRearmApproval()
                        setupRetryTask = nil
                        phase = .visible
                        suppression = .untilRetry
                        explanation =
                            Self.releaseExplanation(receipt.reason ?? "", rearms: false)
                            ?? L10n.render("가리기가 해제되었어요.")
                        return
                    }
                    if let reason = receipt.reason {
                        shouldRetry =
                            reason == "display_changed" || Self.canRetrySetup(reason)
                            || ScreenGuardRecoveryPolicy.automaticallyRearms(reason)
                            || (reason == "desktop_stop" && retrySetup)
                        if reason == "setup_touch", setupTouchRetries < 1 {
                            setupTouchRetries += 1
                            shouldRetry = true
                        }
                    }
                }
                guard shouldRetry else {
                    setupRetryTask = nil
                    return
                }
                await recordDiagnostic("screen.guard.setupRetried")
                guard generation == retryToken, !Task.isCancelled else { return }
                guard shouldProtect, matchesCurrentOwner(receiptApproval),
                    owners.values.contains(where: { $0.alive() })
                else {
                    setupRetryTask = nil
                    return
                }
                setupRetries = min(setupRetries + 1, 4)
                setupRetryTask = nil
                suppression = .none
                stampRearmAttempt()
                ensureStarted()
            }
        }
    }
    static var unlockWaitLine: String { L10n.render("폰이 잠겨 있어요. 잠금을 풀면 저절로 가려요.") }
    private func waitForUnlock(_ deviceID: String?) {
        guard let deviceID else { return }
        unlockWaitDeviceID = deviceID
        recordRing(.guardRearmWaiting, .phone)
        guard !unlockRechecked, phoneLocked?() == false else { return }
        unlockRechecked = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.phoneLockObserved(self?.phoneLocked?())
        }
    }
    private func waitForRemoteScreen(_ initiator: DiagnosticRingInitiator) {
        if !retryRemoteGuard { recordRing(.guardRearmWaiting, initiator) }
        retryRemoteGuard = true
    }
    static func remoteStartRetries(_ error: Error) -> Bool {
        switch error {
        case GatewayError.rejected(let code): [.busy, .expired, .unavailable].contains(code)
        case GatewayError.timedOut, GatewayError.closed, GatewayError.directUnavailable, ProductError.notConnected,
            ScreenGuardError.unavailable, CommandRunnerError.timeout:
            true
        default: false
        }
    }
    private static func replacementNotReady(_ error: Error) -> Bool {
        switch error {
        case ScreenGuardError.rejected(let reason):
            [
                "unavailable", "accessibility_required", "call_state_unavailable", "overlay_unavailable",
                "ui_timeout", "busy", "system_interruption",
            ].contains(reason)
        case ScreenGuardError.unavailable, CommandRunnerError.timeout, is DecodingError: true
        default: false
        }
    }
    private static func remoteStartInitiator(_ error: Error) -> DiagnosticRingInitiator {
        switch error {
        case GatewayError.rejected: .phone
        case is GatewayError: .network
        default: .mac
        }
    }
    private func stampRearmAttempt() {
        automaticRearmPending = true
        if !rearmFailureStamped { recordRing(.guardRearmAttempt, .mac) }
    }
    static func canRetrySetup(_ reason: String) -> Bool {
        [
            "verification_unavailable", "double_tap_unavailable", "surface_call_unavailable",
            "surface_bundle_unavailable", "visible_probe_unavailable",
            "mirror_window_missing", "mirror_cover_missing", "setup_timeout", "unavailable", "mac_capture_failed",
            "mirror_content_black", "hidden_probe_unavailable", "cover_unavailable", "provider_acquire_unavailable",
            "arm_unavailable", "surface_unavailable", "call_state_unavailable", "heartbeat_lost", "ui_timeout",
        ].contains(reason)
    }
    static func retriesOpeningRelease(_ reason: String?) -> Bool {
        guard let reason else { return false }
        return ["desktop_stop", "restored", "screen_off"].contains(reason)
            || canRetrySetup(reason)
    }
    static func releaseExplanation(_ reason: String, rearms: Bool) -> String? {
        switch reason {
        case "locked", "unlock_required": L10n.render("폰이 잠겨 가리기가 풀렸어요. 잠금을 푼 뒤 다시 가려 주세요.")
        case "screen_off":
            rearms
                ? ScreenGuardError.message("screen_not_on")
                : L10n.render("폰 화면이 꺼져 가리기가 풀렸어요. 화면을 켠 뒤 다시 가려 주세요.")
        case "call", "accessibility_conflict", "input_incompatible": ScreenGuardError.message(reason)
        case "phone_permission_revoked", "permission_revoked": ScreenGuardError.message("phone_permission")
        default: nil
        }
    }
    static func confirmedReleaseFailure(_ reason: String?) -> Bool {
        guard let reason else { return false }
        return [
            "verification_unavailable", "double_tap_unavailable",
            "provider_context_unavailable", "provider_acquire_unavailable", "physical_input_unavailable",
            "surface_call_unavailable", "surface_bundle_unavailable", "surface_flags_unavailable",
            "cover_unavailable", "physical_root_unavailable", "visible_probe_unavailable", "exclude_unavailable",
            "hidden_probe_unavailable", "panel_off_unavailable", "arm_unavailable", "panel_active_unavailable",
            "panel_interrupted", "panel_power_unavailable", "helper_error",
        ].contains(reason)
    }
    private func noticed(_ lease: String) -> String? {
        noticedRelease.flatMap { $0.session == lease ? $0.reason : nil }
    }
    static func revokesRearmApproval(_ reason: String?) -> Bool {
        [
            "drag", "local_release", "disabled", "locked", "unlock_required", "call",
            "phone_permission_revoked", "permission_revoked", "accessibility_conflict",
            "input_incompatible",
        ].contains(reason ?? "")
    }
}

@MainActor final class MacAwayNotificationObservers {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var screenLocked = false
    private var sessionInactive = false
    @MainActor func lockChanged(_ locked: Bool, session: Bool) -> MacAwayGuardPolicy.Event {
        if session { sessionInactive = locked } else { screenLocked = locked }
        return screenLocked || sessionInactive ? .locked : .unlocked
    }
    @MainActor func observe(_ received: @escaping @MainActor (MacAwayGuardPolicy.Event) -> Void) {
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name, locked, session) in [
            (distributed as NotificationCenter, Notification.Name("com.apple.screenIsLocked"), true, false),
            (distributed as NotificationCenter, Notification.Name("com.apple.screenIsUnlocked"), false, false),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, true, true),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, false, true),
        ] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    received(self.lockChanged(locked, session: session))
                }
            }
            tokens.append((center, token))
        }
        for (name, event) in [
            (NSWorkspace.screensDidSleepNotification, MacAwayGuardPolicy.Event.screensSlept),
            (NSWorkspace.screensDidWakeNotification, .screensWoke),
            (NSWorkspace.willSleepNotification, .systemSlept),
            (NSWorkspace.didWakeNotification, .systemWoke),
        ] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { received(event) }
            }
            tokens.append((workspace, token))
        }
    }
    isolated deinit { for (center, token) in tokens { center.removeObserver(token) } }
}

@MainActor final class ScreenGuardProbeTasks {
    private struct Owner: Equatable {
        let generation: UUID
        let probe: UUID
    }
    private var owner: Owner?
    private var task: Task<Void, Never>?
    func cancel() {
        owner = nil
        task?.cancel()
        task = nil
    }
    func start(
        generation: UUID, guardIsCurrent: @escaping @MainActor () -> Bool,
        failed: @escaping @MainActor (Error) -> Void,
        operation: @escaping @MainActor (@escaping @MainActor () -> Bool) async throws -> Void
    ) {
        cancel()
        let ticket = Owner(generation: generation, probe: UUID())
        owner = ticket
        task = Task { [weak self] in
            let current: @MainActor () -> Bool = { [weak self] in
                self?.owner == ticket && guardIsCurrent() && !Task.isCancelled
            }
            defer {
                if self?.owner == ticket {
                    self?.owner = nil
                    self?.task = nil
                }
            }
            do { try await operation(current) } catch {
                guard current(), !(error is CancellationError) else { return }
                failed(error)
            }
        }
    }
}
