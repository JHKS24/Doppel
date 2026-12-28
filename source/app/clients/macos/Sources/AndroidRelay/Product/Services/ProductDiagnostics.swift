import AndroidRelayCore
import Foundation
import OSLog

enum DoppNoticeFailure: Int64, Error, CaseIterable {
    case reading = 9_740_001
    case spamCheck = 9_740_002
    case callQuestion = 9_740_003
    case reminderQuestion = 9_740_004
    case access = 9_740_005
    case add = 9_740_006
    case move = 9_740_007
    case complete = 9_740_008
    case remove = 9_740_009
    case save = 9_740_010
    case sync = 9_740_011
    case load = 9_740_012
    case summary = 9_740_013
    case alert = 9_740_014
    case dismiss = 9_740_015
    case calendarAccess = 9_740_016
    case calendarWrite = 9_740_017
    case dateDetector = 9_740_018
    case noPhone = 9_740_019
    case model = 9_740_020
    case missingAppKinds = 9_740_021

    func message(_ text: String) -> String { "\(text) (\(rawValue))" }

    static func reportable(_ error: Error?) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let error else { return true }
        return !(error is CancellationError) && (error as? CocoaError)?.code != .userCancelled
            && (error as? URLError)?.code != .cancelled && !DoppDeviceReader.declined(error)
    }
}

struct DoppKindCounts: Sendable {
    let apps: Int
    let received: Int
    let used: Int
    private let totals: [DoppAppKind: Int]

    init(apps: Int, parts: [String: DoppAppKind], used: Int) {
        self.apps = apps
        received = parts.count
        self.used = used
        totals = parts.values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    var line: String {
        let missing = totals[.unknown] ?? 0
        let kinds = DoppAppKind.allCases.map { "\($0.rawValue)=\(totals[$0] ?? 0)" }.joined(separator: " ")
        return
            "apps=\(apps) lookedUp=\(received - missing) notFound=\(missing) \(kinds) received=\(received) used=\(used)"
    }
}

final class ProductDiagnostics: @unchecked Sendable {
    static let shared = ProductDiagnostics(
        url: isTestExecutable(CommandLine.arguments.first ?? "")
            ? nil
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "\(RelayIdentity.current.storageName)/Diagnostics/events-v2.json"))
    enum Item: Sendable {
        case screenProgress(ScreenProgressSample), sequenceRejection(GatewaySequenceRejection, at: Int64)
        case event(V2Diagnostic, phoneRingMilliseconds: Int64?), bluetooth(V2BluetoothTransition)
        case ring(code: Int64, initiator: DiagnosticRingInitiator, milliseconds: Int64)
        case requestFailure(kind: Int64, automatic: Bool, reason: RequestFailureContext.Reason)
        case adoptCounting
    }
    private let lock = NSLock()
    private var pending: [Item] = []
    private var dropped: Int64 = 0
    private var draining = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private var episodes = DiagnosticEpisodes()
    private var admissionFailure: (reason: ScreenPreparationDiagnosticReason, at: Int64)?
    private var ringStarted = false
    private let ringClock: @Sendable () -> Int64
    private let scheduleDrain: @Sendable (@escaping @Sendable () async -> Void) -> Void
    private let flushVideoDiagnostics: @Sendable () async -> Bool
    private let storage: DiagnosticStorage
    private var flushRequestObserver: NSObjectProtocol?
    static let flushRequest = Notification.Name(RelayIdentity.current.scoped("local.androidrelay.diagnostics.flush"))
    static let flushCompleted = Notification.Name(
        RelayIdentity.current.scoped("local.androidrelay.diagnostics.flushed"))
    init(
        url: URL?, ringClock: @escaping @Sendable () -> Int64 = ProductDiagnostics.monotonicMilliseconds,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        flushVideoDiagnostics: @escaping @Sendable () async -> Bool = { await GoogleScreenDiagnostics.shared.flush() },
        scheduleDrain: @escaping @Sendable (@escaping @Sendable () async -> Void) -> Void = { work in
            Task { await work() }
        }
    ) {
        self.ringClock = ringClock
        self.scheduleDrain = scheduleDrain
        self.flushVideoDiagnostics = flushVideoDiagnostics
        storage = DiagnosticStorage(url: url, ringClock: ringClock, sleep: sleep)
    }
    deinit {
        if let flushRequestObserver { DistributedNotificationCenter.default().removeObserver(flushRequestObserver) }
    }
    static func monotonicMilliseconds() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }

    enum RingEvent: Int64 {
        case appStarted = 9_300_001, relayConnected = 9_300_002, networkChanged = 9_300_003, networkLost = 9_300_004,
            idleRelease = 9_300_005
        case socketClosed = 9_300_010, ownHelloDeadline = 9_300_011, macClosedSocket = 9_300_012
        case waitingRelaySocketOpened = 9_300_013, waitingRelayHelloStarted = 9_300_014
        case screenStartBusy = 9_300_020, screenStartUnavailable = 9_300_021, screenStartExpired = 9_300_022
        case guardRearmWaiting = 9_300_030, guardRearmAttempt = 9_300_031, guardRearmProtected = 9_300_032,
            guardRearmFailed = 9_300_033
        case guardRearmPaused = 9_300_034
        case guardAttempt = 9_732_001, guardAttachSkipped = 9_732_002,
            guardAttachViewOnly = 9_732_003, guardAttachUnavailable = 9_732_004
    }
    func startRing(_ initiator: DiagnosticRingInitiator) {
        guard
            lock.withLock({
                if ringStarted { return false }
                ringStarted = true
                return true
            })
        else { return }
        if !Self.isTestExecutable(CommandLine.arguments.first ?? "") {
            flushRequestObserver = DistributedNotificationCenter.default().addObserver(
                forName: Self.flushRequest, object: nil, queue: .main
            ) { [weak self] notification in
                guard let request = notification.object as? String else { return }
                Task { [weak self] in
                    await self?.handleFlushRequest(request) { succeeded in
                        DistributedNotificationCenter.default().postNotificationName(
                            Self.flushCompleted, object: request,
                            userInfo: ["success": succeeded], deliverImmediately: true)
                    }
                }
            }
        }
        if storage.awaitsFirstArchive { enqueue(.adoptCounting) }
        recordRing(.appStarted, initiator)
    }
    func recordRing(_ event: RingEvent, _ initiator: DiagnosticRingInitiator) {
        recordRing(code: event.rawValue, initiator)
    }
    func recordRing(code: Int64, _ initiator: DiagnosticRingInitiator) {
        let now = ringClock()
        guard lock.withLock({ ringStarted }) else { return }
        enqueue(.ring(code: code, initiator: initiator, milliseconds: now))
    }
    static func connectionRing(_ error: Error, code: Int64, cause: RelayWebSocketClient.CloseCause?)
        -> (code: Int64, initiator: DiagnosticRingInitiator)
    {
        if code == 9_100_222 {
            switch cause {
            case .proactiveHelloDeadline?: return (RingEvent.ownHelloDeadline.rawValue, .mac)
            case .localDisconnect?: return (RingEvent.macClosedSocket.rawValue, .mac)
            case nil: return (RingEvent.socketClosed.rawValue, .network)
            }
        }
        if error is RelayPeerRestartBootstrap { return (code, .phone) }
        if error as? V2Error == .handshakeTimeout { return (code, .mac) }
        return (code, .system)
    }
    @discardableResult func recordBootstrap(_ reason: RelayPeerRestartBootstrap.Reason) -> Int64 {
        let code: Int64 = 9_300_049 + reason.rawValue
        record(
            try! V2Diagnostic(
                category: .bridge, event: .counter, code: code,
                count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        return code
    }
    func recordSocketClose(_ reason: RelayWebSocketCloseReason) {
        let code: Int64 = 9_300_060 + reason.rawValue
        record(
            try! V2Diagnostic(
                category: .transport, event: .counter, code: code,
                count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        recordRing(code: code, reason == .localClose ? .mac : .network)
    }
    func ringSnapshot() async -> DiagnosticRing {
        await waitForDrain()
        return await storage.ringSnapshot()
    }
    var ringStorageFailed: Bool {
        get async {
            await waitForDrain()
            return await storage.ringFailed
        }
    }

    static func isTestExecutable(_ path: String) -> Bool {
        path.contains(".xctest/") || path.hasSuffix(".xctest")
            || ["swiftpm-testing-helper", "xctest"].contains(URL(fileURLWithPath: path).lastPathComponent)
    }
    func recordAutoDismiss(code: Int64, count: Int64 = 1) {
        guard (9_300_040...9_300_043).contains(code) else { return }
        record(
            try! V2Diagnostic(
                category: .bridge, event: .counter, code: code,
                count: max(0, min(100, count)), lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        recordRing(code: code, .mac)
    }
    @discardableResult func recordDopp(_ failure: DoppNoticeFailure, error: Error? = nil) -> DoppNoticeFailure? {
        guard DoppNoticeFailure.reportable(error) else { return nil }
        record(
            try! V2Diagnostic(
                category: .bridge, event: .failure, code: failure.rawValue,
                count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        recordRing(code: failure.rawValue, .mac)
        return failure
    }
    func recordDoppKinds(_ counts: DoppKindCounts) {
        Logger(subsystem: "local.androidrelay", category: "dopp-kinds").notice("\(counts.line, privacy: .public)")
        for (code, count) in [(9_740_101, counts.received), (9_740_102, counts.used)] {
            record(
                try! V2Diagnostic(
                    category: .bridge, event: .counter, code: Int64(code),
                    count: Int64(count), lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        }
        if counts.apps > 0 && counts.received == 0 { recordDopp(.missingAppKinds) }
    }
    func record(_ value: V2Diagnostic) {
        let phoneFailure =
            value.category == .bridge && value.event == .failure && (950_000_000...950_000_099).contains(value.code)
            && (1...4).contains((value.code - 950_000_000) % 10)
        let phoneBroker =
            value.category == .bridge && value.event == .counter && (952_000_001...952_000_003).contains(value.code)
        let phoneNativeLAN =
            value.category == .bridge && (value.event == .failure || value.event == .retry)
            && (953_000_001...953_000_014).contains(value.code)
        let phoneCapture =
            value.category == .bridge
            && ((value.event == .failure && (954_000_001...954_000_013).contains(value.code))
                || (value.event == .counter && (954_000_014...954_000_021).contains(value.code)))
        let phoneDopp =
            value.category == .bridge && value.event == .failure
            && ((961_000_001...961_000_006).contains(value.code) || (962_000_001...962_000_007).contains(value.code))
        let timestamp =
            (phoneFailure || phoneBroker || phoneNativeLAN || phoneCapture || phoneDopp)
                && lock.withLock({ ringStarted }) ? ringClock() : nil
        enqueue(.event(DiagnosticCounting.counted(value), phoneRingMilliseconds: timestamp))
    }
    func record(_ value: V2BluetoothTransition) { enqueue(.bluetooth(value)) }
    enum CompanionUpdateDecision: Int64, CaseIterable {
        case pushed = 9_300_080, skippedNotConnected, skippedPendingInstall, skippedBundleUnavailable,
            skippedVersionUnknown, skippedCurrent, skippedPhonePolicy, skippedMetered, skippedPreviousAttempt,
            startedADB, startedGateway, waitingPhoneConsent, waitingInstallPermission
    }
    func recordCompanionUpdate(_ decision: CompanionUpdateDecision) {
        record(
            try! V2Diagnostic(
                category: .bridge, event: .counter, code: decision.rawValue,
                count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        recordRing(code: decision.rawValue, .mac)
    }
    enum ConnectionStage: Int64 {
        case opening = 1, receiving = 2, applying = 3, initialStatus = 4, usbRecovery = 5, request = 6,
            companionUpdate = 7, companionTransfer = 8, gatewayControl = 10
    }
    enum BulkReceiptRejection: Int64 { case kind = 1, binding, offset, window, metadata }
    func recordBulkReceiptRejection(_ reason: BulkReceiptRejection) {
        record(
            try! V2Diagnostic(
                category: .transport, event: .failure, code: 9_100_900 + reason.rawValue,
                count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
    }
    @discardableResult func recordFailure(_ error: Error, connectionStage: ConnectionStage? = nil) -> Int64 {
        let category: V2DiagnosticCategory
        var code: Int64 = 0
        if let value = error as? V2Error {
            switch value {
            case .authentication, .downgradeRefused: category = .authentication
            case .replay: category = .replay
            case .invalid, .size: category = .format
            case .handshakeTimeout, .expired: category = .timeout
            case .unsupportedVersion, .capabilityRequired, .updatePhone:
                category = .bridge
                code = -1
            default: category = .transport
            }
        } else if error is CancellationError {
            category = .bridge
            code = -2
        } else if case CompanionUpdateBlocker.phoneHeld = error {
            category = .bridge
        } else if case CompanionUpdateBlocker.updateReceptionDisabled = error {
            category = .permission
        } else if case ADBServerStartupGate.Failure.verificationTimeout = error {
            category = .timeout
        } else if case CommandRunnerError.timeout = error {
            category = .timeout
        } else if case MobileDataError.timeout = error {
            category = .timeout
        } else if error is DecodingError {
            category = .format
        } else if case ProductError.remote(let reason) = error {
            switch reason {
            case "permission", "permissionDenied", "disabled": category = .permission
            case "unsupported":
                category = .bridge
                code = -1
            case "timeout": category = .timeout
            default:
                category = .bridge
                code = -3
            }
        } else {
            switch ConnectionFailure.classify(error) {
            case .authentication: category = .authentication
            case .replay: category = .replay
            case .format: category = .format
            case .clock: category = .clock
            case .unsupported:
                category = .bridge
                code = -1
            case .cancellation:
                category = .bridge
                code = -2
            case .transport: category = .transport
            case .permission: category = .permission
            }
        }
        if let connectionStage {
            let detail: Int64
            switch error {
            case V2Error.invalid: detail = 1
            case V2Error.size: detail = 2
            case V2Error.handshakeRequired: detail = 3
            case V2Error.closed: detail = 4
            case V2Error.rekeyRequired: detail = 5
            case V2Error.authentication: detail = 6
            case V2Error.replay: detail = 7
            case V2Error.expired: detail = 8
            case V2Error.busy: detail = 9
            case ProductError.remote("stale_action"): detail = 10
            case DecodingError.keyNotFound: detail = 11
            case DecodingError.typeMismatch: detail = 12
            case DecodingError.valueNotFound: detail = 13
            case DecodingError.dataCorrupted: detail = 14
            case RelayWebSocketError.invalidEnvelope: detail = 21
            case RelayWebSocketError.notConnected: detail = 22
            case CommandRunnerError.commandFailed: detail = 23
            case CommandRunnerError.launchFailed: detail = 24
            case CommandRunnerError.oversizedOutput: detail = 25
            case ProductError.changedDevice: detail = 26
            case ConnectionEngineError.pairingMissing: detail = 27
            case is URLError, is POSIXError: detail = 28
            case ConnectionEngineError.waiting: detail = 31
            case ConnectionEngineError.authentication: detail = 32
            case ConnectionEngineError.phoneUpdateRequired: detail = 33
            case ConnectionEngineError.staleObservation: detail = 34
            case ProductError.notConnected: detail = 35
            case ADBServerStartupGate.Failure.verificationTimeout, CommandRunnerError.timeout: detail = 36
            case MobileDataError.timeout: detail = 37
            case MobileDataError.notConnected: detail = 38
            case ProductError.remote("clipboard_write_unverified"): detail = 39
            case CompanionUpdateBlocker.phoneHeld: detail = 98
            case CompanionUpdateBlocker.updateReceptionDisabled: detail = 99
            case ProductError.remote(let reason):
                detail =
                    [
                        "permission": 41, "permissionDenied": 41, "disabled": 42,
                        "busy": 43, "expired": 44, "not_found": 45, "unavailable": 46,
                        "timeout": 47, "invalid": 48, "authentication": 49, "unsupported": 50,
                    ][reason] ?? 40
            case BulkTransferError.invalidAcknowledgement: detail = 51
            case BulkTransferError.sourceChanged: detail = 52
            case BulkTransferError.timedOut: detail = 53
            case BulkTransferError.paused: detail = 54
            case BulkTransferError.checking: detail = 55
            case BulkTransferError.cancellationPending: detail = 56
            case BulkTransferError.cancelled: detail = 57
            case GatewayError.timedOut: detail = 58
            case GatewayError.closed: detail = 59
            case GatewayError.directUnavailable: detail = 60
            case GatewayError.wrongRoute: detail = 61
            case GatewayError.sequence: detail = 62
            case GatewayError.unsupportedProfile: detail = 63
            case GatewayError.rejected(let reason):
                detail =
                    [
                        "busy": 84, "expired": 80, "not_found": 87,
                        "permission": 89, "unavailable": 93, "invalid": 70,
                    ][reason.rawValue] ?? 64
            case BulkTransferError.remote(let reason):
                detail =
                    [
                        "invalid": 70, "unsupported_version": 71, "capability_required": 72,
                        "update_phone": 73, "downgrade_refused": 74, "authentication": 75, "replay": 76,
                        "handshake_required": 77, "handshake_timeout": 78, "rekey_required": 79,
                        "expired": 80, "size": 81, "cursor_expired": 82, "source_changed": 83,
                        "busy": 84, "space": 85, "corrupt": 86, "not_found": 87, "cancelled": 88,
                        "permission": 89, "stale_call": 90, "group_reply_unsupported": 91,
                        "unsupported_operation": 92, "unavailable": 93, "folder_permission_lost": 94,
                        "folder_missing": 95, "folder_provider_error": 96, "shell_bootstrap_required": 97,
                    ][reason.rawValue] ?? 69
            default: detail = 0
            }
            code = 9_100_000 + connectionStage.rawValue * 100 + detail
        }
        let now = Double(ringClock()) / 1_000
        let event = connectionStage == nil ? .failure : lock.withLock { episodes.event(code, at: now) }
        record(
            try! V2Diagnostic(
                category: category, event: event, code: code, count: 1,
                lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        return code
    }
    func recordNativeLANFailure(_ failure: LocalBridgeFailure) {
        recordRing(code: failure.code, .mac)
    }

    func recordScreenGatewayFailure(_ error: Error, stage: ScreenGatewayDiagnosticStage) {
        let reason = ScreenPreparationDiagnosticReason.classify(error)
        let code = 9_710_000 + stage.rawValue * 100 + reason.rawValue
        record(
            try! V2Diagnostic(
                category: .bridge, event: .failure, code: code, count: 1,
                lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        recordRing(code: code, .mac)
    }

    func recordGuardRelease(reason: String?, wasProtected: Bool, initiator: DiagnosticRingInitiator) {
        let reasons = [
            "drag", "local_release", "desktop_stop", "disabled", "locked", "call", "restored",
            "call_state_unavailable", "display_changed", "unlock_required", "phone_permission_revoked",
            "permission_revoked", "accessibility_conflict", "input_incompatible", "screen_off",
            "system_interruption", "heartbeat_lost", "session_limit", "ui_timeout", "service_reconnected",
            "setup_touch",
            "double_tap_unavailable", "provider_context_unavailable", "provider_acquire_unavailable",
            "physical_input_unavailable", "panel_power_unavailable", "surface_call_unavailable",
            "surface_bundle_unavailable", "surface_flags_unavailable", "verification_unavailable",
            "setup_timeout", "unavailable", "helper_error", "mac_capture_failed", "mirror_cover_missing",
            "mirror_content_black", "panel_interrupted", "cover_unavailable", "physical_root_unavailable",
            "visible_probe_unavailable", "exclude_unavailable", "hidden_probe_unavailable", "panel_off_unavailable",
            "arm_unavailable", "panel_active_unavailable", "surface_unavailable", "setup_failed", "service_lost",
            "service_destroyed", "provider_shutdown", "mirror_verification", "owner_changed", "renderer_wait",
            "screen_not_on", "mirror_window_missing", "guard_disabled", "accessibility_required", "phone_permission",
            "unsupported_android", "stale_session", "already_active", "expired", "replayed_pulse", "permission",
            "busy", "invalid", "replay", "size", "unsupported_operation", "overlay_unavailable",
            "mac_capture_permission",
            "mirror_marker_missing", "mirror_marker_present",
        ]
        let detail = reasons.firstIndex(of: reason ?? "").map { Int64($0 + 1) } ?? 0
        let code = 9_730_000 + (wasProtected ? 1_000 : 0) + detail
        record(
            try! V2Diagnostic(
                category: .bridge, event: .closed, code: code, count: 1,
                lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        recordRing(code: code, initiator)
    }

    @discardableResult func recordScreenPreparationFailure(_ error: Error, stage: ScreenPreparationDiagnosticStage)
        -> Int64
    {
        let reason = ScreenPreparationDiagnosticReason.classify(error)
        let code = 9_600_000 + stage.rawValue * 100 + reason.rawValue
        let now = ringClock()
        let repeated = lock.withLock {
            defer { if stage == .gatewayAdmission { admissionFailure = (reason, now) } }
            return stage == .stream && admissionFailure.map { $0.reason == reason && now - $0.at < 5_000 } == true
        }
        record(
            try! V2Diagnostic(
                category: .bridge, event: repeated ? .counter : .failure, code: code, count: 1,
                lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        recordRing(code: code, .mac)
        return code
    }

    func recordRequestFailure(_ error: Error, action: String, automatic: Bool, context: RequestFailureContext) {
        let kind: Int64 =
            [
                "status": 1, "watch": 1, "relaySync": 2, "relayPing": 2, "clipboardGet": 3,
                "clipboardOffer": 3, "clipboardSet": 3, "clipboardAck": 3, "clipboardImageGet": 3,
                "clipboardImageRead": 3,
                "clipboardImageAck": 3, "clipboardImageBegin": 3, "clipboardImagePut": 3, "clipboardImageFinish": 3,
                "clipboardImageCancel": 3, "threads": 4, "messages": 5, "search": 5, "notifications": 6,
                "notificationDetail": 6, "calls": 7, "callState": 7, "contacts": 8, "messageContacts": 8,
                "subscriptions": 8, "messageSubscriptions": 8, "mmsLimits": 8, "apps": 9, "icons": 10,
                "recent": 11, "photos": 11, "files": 11, "folderAccess": 11, "createFolder": 11,
                "recentThumbnails": 12, "media": 13, "mediaArtwork": 13,
                "smsReceipt": 14, "mmsReceipt": 14, "relayActionReceipt": 14,
                "mmsAttachmentPrepare": 15, "mmsAttachmentRead": 15, "mmsAttachmentDiscard": 15,
                "sendSMS": 16, "sendMMS": 16, "callDial": 17, "callAnswer": 17, "callReject": 17, "callEnd": 17,
            ][action] ?? 0
        var reason = context.reason
        if !context.hasAttribution {
            switch error {
            case ProductError.remote("busy"), V2Error.busy: reason = .unknownBusy
            case ProductError.remote("expired"), V2Error.expired: reason = .expired
            case ConnectionEngineError.waiting: reason = .alreadyWaiting
            default: break
            }
        }
        enqueue(.requestFailure(kind: kind, automatic: automatic, reason: reason))
        recordRing(code: 9_400_000 + kind * 1_000 + (automatic ? 100 : 0) + reason.rawValue, .mac)
    }
    func recordConnectionPhase(_ phase: ConnectionPhase) {
        let event: V2DiagnosticEvent =
            phase == .connected
            ? .recovered
            : phase == .disconnected
                ? .closed
                : phase == .reconnecting ? .retry : .counter
        record(
            try! V2Diagnostic(
                category: .transport, event: event, code: 0, count: 1,
                lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
    }
    func record(_ value: RelayTransportFailureDiagnostic) {
        record(
            try! V2Diagnostic(
                category: .transport, event: .failure,
                code: Int64(Int32(exactly: value.code) ?? 0), count: 1,
                lane: (-1...3).contains(value.lane) ? Int64(value.lane) : -1,
                byteCount: (0...16_777_216).contains(value.bufferedBytes) ? Int64(value.bufferedBytes) : 0,
                lastFailureAgeSeconds: 0))
    }
    func record(_ legacy: String) {
        let guardStages = [
            "double.tap.unavailable", "provider.context.unavailable",
            "provider.acquire.unavailable", "physical.input.unavailable", "panel.power.unavailable",
            "surface.call.unavailable", "surface.bundle.unavailable", "surface.flags.unavailable",
            "verification.unavailable", "setup.timeout", "unavailable", "helper.error",
            "mac.capture.failed", "mirror.cover.missing", "mirror.content.black",
            "panel.interrupted", "system.interruption", "heartbeat.lost",
        ]
        if let index = guardStages.firstIndex(where: { legacy == "screen.guard." + $0 }) {
            let code = 9_720_001 + Int64(index)
            record(
                try! V2Diagnostic(
                    category: .bridge, event: .failure, code: code, count: 1,
                    lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
            recordRing(code: code, .mac)
            return
        }
        if let index = ["notification.delivery.failed", "temporary.cleanupFailed", "screen.googleDisconnectedTimeout"]
            .firstIndex(of: legacy)
        {
            record(
                try! V2Diagnostic(
                    category: .bridge, event: .failure, code: 9_750_001 + Int64(index), count: 1,
                    lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
            return
        }
        let event: V2DiagnosticEvent
        let category: V2DiagnosticCategory
        switch legacy {
        case "screen.restoreRequested", "screen.bootstrapRequested", "direct.reconnecting":
            event = .retry
            category = .transport
        case "screen.googleRetry", "screen.googleSetupRetry", "screen.rawStreamRetry",
            "screen.refreshHintFailed.keptMedia":
            event = .retry
            category = .transport
        case "screen.appOpenReady", "screen.bootstrapReady", "screen.googleReady", "screen.rawStreamReady":
            event = .recovered
            category = .transport
        case "screen.appOpenCommandFailed", "connection.degraded", "screen.recoveryWaiting":
            event = .failure
            category = .transport
        case "direct.peerTimeout":
            event = .failure
            category = .timeout
        case "direct.idleResourcesReleased", "screen.tunnelClosed":
            event = .closed
            category = .lifecycle
        case "screen.path.directStream", "screen.path.wssRelay", "direct.networkChanged", "direct.peerSessionChanged":
            event = .counter
            category = .transport
        default:
            event = .counter
            category = .lifecycle
        }
        record(
            try! V2Diagnostic(
                category: category, event: event, code: 0, count: 1,
                lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
    }
    private func enqueue(_ item: Item) {
        let start = lock.withLock {
            if pending.count < 256 { pending.append(item) } else { dropped = min(2_147_483_647, dropped + 1) }
            if draining { return false }
            draining = true
            return true
        }
        if start { scheduleDrain { [self] in await drain() } }
    }
    private func drain() async {
        while true {
            let batch = lock.withLock { () -> ([Item], Int64, [CheckedContinuation<Void, Never>]) in
                let batch = (pending, dropped)
                pending = []
                dropped = 0
                if batch.0.isEmpty && batch.1 == 0 {
                    draining = false
                    let waiters = drainWaiters
                    drainWaiters = []
                    return (batch.0, batch.1, waiters)
                }
                return (batch.0, batch.1, [])
            }
            batch.2.forEach { $0.resume() }
            guard !batch.0.isEmpty || batch.1 > 0 else { return }
            await storage.consume(batch.0, dropped: batch.1)
        }
    }
    private func waitForDrain() async {
        await withCheckedContinuation { continuation in
            let waiting = lock.withLock {
                guard draining else { return false }
                drainWaiters.append(continuation)
                return true
            }
            if !waiting { continuation.resume() }
        }
    }
    func helperSnapshot() async throws -> HelperJSON {
        await waitForDrain()
        return try await storage.helperSnapshot()
    }
    func exportBluetoothDiagnostics() async throws -> Data {
        await flush()
        return try await storage.export()
    }
    func recordedSince() async -> Date {
        await waitForDrain()
        return await storage.recordedSince()
    }
    func setAside() async -> Bool {
        await waitForDrain()
        guard await storage.setAside() else { return false }
        lock.withLock { episodes = DiagnosticEpisodes() }
        return true
    }
    func archive() async -> DiagnosticArchive? {
        await waitForDrain()
        return await storage.archive()
    }
    func clearArchive() async -> Bool { await storage.clearArchive() }
    func exportRequestFailureDiagnostics() async throws -> Data {
        await flush()
        return try await storage.exportRequestFailures()
    }
    func writeExport(to url: URL) async throws {
        guard await flushFiles() else { throw CocoaError(.fileWriteUnknown) }
        let data = try await storage.export()
        try await Task.detached {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }.value
    }
    func recordScreenProgress(_ sample: ScreenProgressSample) { enqueue(.screenProgress(sample)) }
    func recordGatewaySequenceRejection(_ rejection: GatewaySequenceRejection) {
        enqueue(.sequenceRejection(rejection, at: Int64(ProcessInfo.processInfo.systemUptime * 1000)))
    }
    func exportScreenProgress() async throws -> Data {
        await flush()
        return try await storage.exportScreenProgress()
    }
    func flush() async { _ = await flushFiles() }
    private func flushFiles() async -> Bool {
        await waitForDrain()
        let productSaved = await storage.flush()
        let videoSaved = await flushVideoDiagnostics()
        return productSaved && videoSaved
    }
    func handleFlushRequest(_ request: String, reply: @Sendable (Bool) -> Void) async {
        guard UUID(uuidString: request) != nil else { return }
        reply(await flushFiles())
    }
    var storageFailed: Bool { get async { await storage.failed } }
}

private actor DiagnosticStorage {
    private let url: URL?
    private let ringURL: URL?
    private let ringClock: @Sendable () -> Int64
    private let sleep: @Sendable (Duration) async throws -> Void
    private var screenProgress = ScreenProgressState()
    private var screenDirty = false
    private var screenTimer: Task<Void, Never>?
    private var buffer = TypedDiagnosticBuffer()
    private var ring = DiagnosticRing()
    private var requestFailures = TypedDiagnosticBuffer()
    private var requestFailuresLoaded = false
    private var requestFailuresDirty = false
    private var requestFailuresStarted = Date()
    private var requestFailuresUnreadable: Error?
    private var requestFailuresURL: URL? { url?.deletingLastPathComponent().appending(path: "requests-v1.json") }
    private var loaded = false
    private var ringLoaded = false
    private var dirty = 0
    private var ringDirty = false
    private var retentionStarted = Date()
    private var timer: Task<Void, Never>?
    private var eventsFailed = false, requestsFailed = false, screenFailed = false
    var failed: Bool { eventsFailed || requestsFailed || screenFailed }
    private(set) var ringFailed = false
    init(
        url: URL?, ringClock: @escaping @Sendable () -> Int64,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.url = url
        self.ringClock = ringClock
        self.sleep = sleep
        ringURL = url?.deletingLastPathComponent().appending(path: "events-ring.json")
    }
    private static func age(_ date: Date?) -> Double { max(0, Date().timeIntervalSince(date ?? .distantPast)) }
    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let meta = try url.resourceValues(forKeys: [
                .fileSizeKey, .creationDateKey, .contentModificationDateKey, .isSymbolicLinkKey, .isRegularFileKey,
            ])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 65_536 else {
                throw V2Error.invalid
            }
            let age = Self.age(meta.contentModificationDate)
            let started = meta.creationDate ?? meta.contentModificationDate ?? .distantPast
            guard age < 604800, Self.age(started) < 604800 else {
                _ = keep(url, joining: false)
                return
            }
            retentionStarted = started
            try buffer.restore(Data(contentsOf: url), at: ProcessInfo.processInfo.systemUptime - age)
        } catch {
            eventsFailed = true
            buffer.record(
                try! V2Diagnostic(
                    category: .format, event: .failure, code: 0, count: 1,
                    lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        }
    }
    func consume(_ items: [ProductDiagnostics.Item], dropped: Int64) {
        load()
        if Self.age(retentionStarted) >= 604800 { _ = setAside(joining: false) }
        var events = 0
        var terminalScreenUpdate = false
        for item in items {
            switch item {
            case .screenProgress(let sample):
                screenProgress.record(sample)
                screenDirty = true
                terminalScreenUpdate = terminalScreenUpdate || sample.closed
            case .sequenceRejection(let rejection, let at):
                screenProgress.reject(rejection, at: at)
                screenDirty = true
                terminalScreenUpdate = true
            case .event(let value, let milliseconds):
                buffer.record(value)
                events += 1
                terminalScreenUpdate = terminalScreenUpdate || value.event == .failure
                if let milliseconds {
                    loadRing()
                    ring.record(code: value.code, initiator: .phone, at: milliseconds)
                    ringDirty = true
                }
            case .bluetooth(let value):
                buffer.record(value)
                events += 1
            case .adoptCounting: adoptCounting()
            case .requestFailure(let kind, let automatic, let reason):
                loadRequestFailures()
                if Self.age(requestFailuresStarted) >= 604800 {
                    requestFailures = TypedDiagnosticBuffer()
                    requestFailuresStarted = Date()
                }
                let codes: [Int64] = [
                    9_400_000, 9_401_000 + kind, 9_402_000 + (automatic ? 1 : 0), 9_403_000 + reason.rawValue,
                ]
                for code in codes {
                    requestFailures.record(
                        try! V2Diagnostic(
                            category: .bridge, event: .counter, code: code,
                            count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
                }
                requestFailuresDirty = true
            case .ring(let code, let initiator, let milliseconds):
                loadRing()
                ring.record(code: code, initiator: initiator, at: milliseconds)
                ringDirty = true
            }
        }
        if dropped > 0 {
            buffer.record(
                try! V2Diagnostic(
                    category: .lifecycle, event: .dropped, code: 0,
                    count: dropped, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0))
        }
        if terminalScreenUpdate { _ = flushScreenProgress() }
        if screenDirty, screenTimer == nil, url != nil {
            screenTimer = Task { [weak self, sleep] in
                do {
                    try await sleep(.seconds(30))
                    guard !Task.isCancelled else { return }
                    _ = await self?.flushScreenProgress()
                } catch {}
            }
        }
        dirty += events + (dropped > 0 ? 1 : 0)
        if dirty >= 64 {
            _ = flushEvents()
        } else if (dirty > 0 || ringDirty || requestFailuresDirty || dropped > 0), timer == nil, url != nil {
            timer = Task { [weak self, sleep] in
                do {
                    try await sleep(.seconds(5))
                    guard !Task.isCancelled else { return }
                    _ = await self?.flushEvents()
                } catch {}
            }
        }
    }
    private func loadRequestFailures() {
        guard !requestFailuresLoaded else { return }
        requestFailuresLoaded = true
        guard let requestFailuresURL, FileManager.default.fileExists(atPath: requestFailuresURL.path) else { return }
        do {
            let meta = try requestFailuresURL.resourceValues(forKeys: [
                .fileSizeKey, .creationDateKey, .contentModificationDateKey, .isSymbolicLinkKey, .isRegularFileKey,
            ])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 65_536 else {
                throw V2Error.invalid
            }
            let age = Self.age(meta.contentModificationDate)
            let started = meta.creationDate ?? meta.contentModificationDate ?? .distantPast
            guard age < 604800, Self.age(started) < 604800 else { return }
            requestFailuresStarted = started
            try requestFailures.restore(
                Data(contentsOf: requestFailuresURL), at: ProcessInfo.processInfo.systemUptime - age)
        } catch {
            requestsFailed = true
            requestFailuresUnreadable = error
        }
    }
    func exportRequestFailures() throws -> Data {
        loadRequestFailures()
        if let requestFailuresUnreadable { throw requestFailuresUnreadable }
        return try requestFailures.export()
    }
    private func flushRequestFailures() -> Bool {
        guard requestFailuresDirty, let requestFailuresURL else { return true }
        do {
            let data = try requestFailures.export()
            try FileManager.default.createDirectory(
                at: requestFailuresURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try data.write(to: requestFailuresURL, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600, .creationDate: requestFailuresStarted], ofItemAtPath: requestFailuresURL.path
            )
            requestFailuresDirty = false
            requestFailuresUnreadable = nil
            requestsFailed = false
            return true
        } catch {
            requestsFailed = true
            return false
        }
    }
    func export() throws -> Data {
        load()
        return try buffer.export()
    }
    nonisolated var awaitsFirstArchive: Bool {
        archiveURL.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
    private nonisolated var archiveURL: URL? {
        url?.deletingLastPathComponent().appending(path: "previous", directoryHint: .isDirectory)
    }
    func recordedSince() -> Date {
        load()
        return retentionStarted
    }
    private func adoptCounting() {
        guard let archiveURL, !FileManager.default.fileExists(atPath: archiveURL.path) else { return }
        _ = setAside()
    }
    private func keep(_ file: URL, joining: Bool) -> Bool {
        guard let archiveURL else { return false }
        let files = FileManager.default
        let target = archiveURL.appending(path: file.lastPathComponent)
        do {
            try files.createDirectory(
                at: archiveURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if joining, files.fileExists(atPath: target.path), files.fileExists(atPath: file.path) {
                var joined = TypedDiagnosticBuffer()
                try joined.restore(Data(contentsOf: target))
                try joined.restore(Data(contentsOf: file))
                let since = try target.resourceValues(forKeys: [.creationDateKey]).creationDate
                try joined.export().write(to: target, options: .atomic)
                try files.setAttributes(
                    [.posixPermissions: 0o600, .creationDate: since ?? Date()], ofItemAtPath: target.path)
                try files.removeItem(at: file)
                return true
            }
            guard files.fileExists(atPath: file.path) else { return true }
            if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
            try files.moveItem(at: file, to: target)
            return true
        } catch { return false }
    }
    func setAside(joining: Bool = true) -> Bool {
        load()
        loadRequestFailures()
        loadRing()
        guard let url, let requestFailuresURL, let ringURL else { return false }
        dirty = max(1, dirty)
        guard flushEvents() else { return false }
        let kept = [(url, joining), (requestFailuresURL, joining), (ringURL, false)].map { keep($0.0, joining: $0.1) }
            .allSatisfy { $0 }
        guard kept else { return false }
        buffer = TypedDiagnosticBuffer()
        requestFailures = TypedDiagnosticBuffer()
        ring = DiagnosticRing()
        retentionStarted = Date()
        requestFailuresStarted = Date()
        requestFailuresDirty = false
        ringDirty = false
        dirty = 0
        return true
    }
    func archive() -> DiagnosticArchive? {
        guard let archiveURL else { return nil }
        let events = archiveURL.appending(path: "events-v2.json")
        guard let data = try? Data(contentsOf: events),
            (try? V2JSON.decode(V2DiagnosticExport.self, from: data).events.isEmpty) == false,
            let meta = try? events.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        else { return nil }
        let to = meta.contentModificationDate ?? .distantPast
        return DiagnosticArchive(
            events: data, requests: try? Data(contentsOf: archiveURL.appending(path: "requests-v1.json")),
            from: meta.creationDate ?? to, to: to)
    }
    func clearArchive() -> Bool {
        guard let archiveURL else { return false }
        do {
            for file in try FileManager.default.contentsOfDirectory(at: archiveURL, includingPropertiesForKeys: nil) {
                try FileManager.default.removeItem(at: file)
            }
            return true
        } catch { return false }
    }
    func ringSnapshot() -> DiagnosticRing {
        loadRing()
        return ring
    }
    func helperSnapshot() throws -> HelperJSON {
        loadRing()
        load()
        let monotonic = ringClock()
        return .object([
            "ring": try HelperJSON.decode(ring.export(at: monotonic)),
            "aggregate": try HelperJSON.decode(buffer.export()),
            "exportUtcMs": .string(String(Int64(Date().timeIntervalSince1970 * 1000))),
            "exportMonotonicMs": .string(String(monotonic)), "unavailable": .bool(ringFailed),
        ])
    }
    private func loadRing() {
        guard !ringLoaded else { return }
        ringLoaded = true
        guard let ringURL, FileManager.default.fileExists(atPath: ringURL.path) else { return }
        do {
            let meta = try ringURL.resourceValues(forKeys: [
                .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey, .isRegularFileKey,
            ])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 65_536 else {
                throw V2Error.invalid
            }
            let age = Self.age(meta.contentModificationDate)
            guard age < 604800 else { return }
            ring = try DiagnosticRing.restore(Data(contentsOf: ringURL), now: ringClock(), age: age)
        } catch { ringFailed = true }
    }
    private func flushRing() -> Bool {
        guard ringDirty, let ringURL else { return true }
        do {
            let data = try ring.export(at: ringClock())
            try FileManager.default.createDirectory(
                at: ringURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try data.write(to: ringURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ringURL.path)
            ringDirty = false
            ringFailed = false
            return true
        } catch {
            ringFailed = true
            return false
        }
    }
    func exportScreenProgress() throws -> Data { try screenProgress.export() }
    private func flushScreenProgress() -> Bool {
        screenTimer?.cancel()
        screenTimer = nil
        guard screenDirty, let url else { return true }
        do {
            let target = url.deletingLastPathComponent().appending(path: "screen-progress.json")
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try screenProgress.export().write(to: target, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            screenDirty = false
            screenFailed = false
            return true
        } catch {
            screenFailed = true
            return false
        }
    }
    func flush() -> Bool {
        let eventsSaved = flushEvents()
        let screenSaved = flushScreenProgress()
        return eventsSaved && screenSaved
    }
    private func flushEvents() -> Bool {
        timer?.cancel()
        timer = nil
        let ringSaved = flushRing()
        let requestsSaved = flushRequestFailures()
        guard dirty > 0, let url else { return ringSaved && requestsSaved }
        do {
            let data = try buffer.export()
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600, .creationDate: retentionStarted], ofItemAtPath: url.path)
            dirty = 0
            eventsFailed = false
            return ringSaved && requestsSaved
        } catch {
            eventsFailed = true
            return false
        }
    }
}
