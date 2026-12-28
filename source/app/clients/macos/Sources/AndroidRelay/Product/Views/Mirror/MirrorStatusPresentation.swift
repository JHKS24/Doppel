import AndroidRelayCore
import Foundation

enum ScreenGatewayIssue: Equatable {
    enum Cause: Equatable {
        case timedOut, closed, directUnavailable
        case shellNotReady
        case refused
        case outOfOrder
        case other
    }
    case phoneSetup
    case unavailable(Cause)
    case busy
    case updatePhone

    static func classify(_ error: GatewayError) -> Self {
        switch error {
        case .rejected(let code): classify(code)
        case .timedOut: .unavailable(.timedOut)
        case .closed: .unavailable(.closed)
        case .directUnavailable: .unavailable(.directUnavailable)
        case .unsupportedProfile: .updatePhone
        case .wrongRoute, .sequence: .unavailable(.outOfOrder)
        }
    }

    static func classify(_ code: V2ErrorCode) -> Self {
        switch code {
        case .permission: .phoneSetup
        case .busy: .busy
        case .update_phone, .unsupported_version, .capability_required, .unsupported_operation: .updatePhone
        case .shell_bootstrap_required: .unavailable(.shellNotReady)
        case .invalid: .unavailable(.refused)
        default: .unavailable(.other)
        }
    }

    static func classify(error: (any Error)?) -> Self? {
        guard let error else { return nil }
        if let gateway = error as? GatewayError { return classify(gateway) }
        if let v2 = error as? V2Error, v2 == .capabilityRequired || v2 == .updatePhone { return .updatePhone }
        if (error as? ConnectionEngineError) == .phoneUpdateRequired { return .updatePhone }
        if case .helperOperationRequired? = error as? RelayADBTunnelError { return .updatePhone }
        return nil
    }

    var title: String {
        switch self {
        case .phoneSetup: L10n.render("폰에서 화면 연결 설정을 확인해 주세요")
        case .unavailable(.shellNotReady): L10n.render("폰 화면을 시작할 준비가 필요해요")
        case .unavailable(.refused): L10n.render("폰이 화면 시작 설정을 거절했어요")
        case .unavailable: L10n.render("지금은 폰 화면을 받을 수 없어요")
        case .busy: L10n.render("폰 화면 연결을 잠시 기다려 주세요")
        case .updatePhone: L10n.render("화면 연결을 사용하려면 폰 앱을 업데이트해 주세요")
        }
    }

    var detail: String {
        switch self {
        case .phoneSetup:
            L10n.render(
                "폰 앱에서 화면 공유가 허용돼 있는지 확인해 주세요. 화면 제어를 쓰려면 폰 앱의 ‘ADB 페어링’에서 ‘페어링 코드로 기기 페어링’을 눌러 이 Mac을 한 번 승인해 주세요.")
        case .unavailable(.timedOut): L10n.render("폰이 제때 응답하지 않았어요. 다시 시도해 주세요.")
        case .unavailable(.closed): L10n.render("화면 연결이 닫혔어요. 다시 시도해 주세요.")
        case .unavailable(.directUnavailable): L10n.render("직접 연결을 사용할 수 없어요. 다시 시도해 주세요.")
        case .unavailable(.shellNotReady):
            L10n.render("폰을 USB로 연결하거나, 폰의 Wi-Fi와 무선 디버깅을 켜면 자동으로 준비돼요. 한 번 준비되면 핫스팟에서도 화면이 열려요.")
        case .unavailable(.refused):
            L10n.render("폰 앱이 이 화면 설정을 받지 못했어요. 두 기기의 앱을 같은 버전으로 업데이트한 뒤 다시 열어 주세요.")
        case .unavailable(.outOfOrder): L10n.render("화면 연결 순서가 어긋났어요. 화면을 닫았다가 다시 열면 새로 연결해요.")
        case .unavailable(.other): L10n.render("잠시 뒤 다시 시도해 주세요.")
        case .busy: L10n.render("잠시 뒤 다시 시도해 주세요.")
        case .updatePhone: L10n.render("지금 폰 앱은 보안 화면 연결을 지원하지 않아요.")
        }
    }
}

enum ScreenPreparationIssue {
    static func title(_ failure: ScreenOperationFailure) -> String {
        switch failure {
        case .gateway(let error): ScreenGatewayIssue.classify(error).title
        case .capabilityRequired, .phoneUpdateRequired: ScreenGatewayIssue.updatePhone.title
        case .notConnected, .deviceChanged, .cancelled, .unavailable: L10n.render("화면 연결을 준비하지 못했어요")
        }
    }

    static func detail(_ failure: ScreenOperationFailure) -> String {
        switch failure {
        case .gateway(let error): ScreenGatewayIssue.classify(error).detail
        case .capabilityRequired, .phoneUpdateRequired: ScreenGatewayIssue.updatePhone.detail
        case .notConnected: L10n.render("폰 연결을 확인하고 다시 시도해 주세요.")
        case .deviceChanged: L10n.render("폰이 바뀌어 작업을 멈췄어요. 원래 폰을 선택한 뒤 다시 시도해 주세요.")
        case .cancelled, .unavailable: L10n.render("잠시 뒤 다시 시도해 주세요.")
        }
    }
}

struct ScreenPathNotice: Equatable {
    enum Route: Equatable { case direct, relay }
    let route: Route
    let attempts: Int
    let reason: MobileDataController.ScreenPathState.Failure?
    let relayAvailable: Bool
    var refusal: ScreenGatewayIssue? = nil
    var suggestion = false
    var remembersChoice = true

    @MainActor static func current(root: ProductRoot) -> Self? {
        guard root.service.activeTransport == .mobileData else { return nil }
        let mobile = root.mobileData
        guard !root.mirror.options.viewOnlyProjection || mobile.screenPathFailure?.relayCanHelp == false else {
            return nil
        }
        var notice = resolve(
            mobile.screenPathState, failure: mobile.screenPathFailure,
            directStopped: mobile.offersRelayAlternative, relayConnected: mobile.state.isConnected)
        notice?.remembersChoice = mobile.remembersScreenChoice
        return notice
    }

    @MainActor static func resolve(
        _ state: MobileDataController.ScreenPathState,
        failure: MobileDataController.ScreenPathFailure? = nil,
        directStopped: Bool, relayConnected: Bool
    ) -> Self? {
        let refusal = refusal(failure)
        switch state {
        case .directFailed(let reason, let attempts, let available):
            return Self(
                route: .direct, attempts: attempts, reason: reason, relayAvailable: available && relayConnected,
                refusal: refusal)
        case .relayFailed(let reason, let attempts):
            return Self(route: .relay, attempts: attempts, reason: reason, relayAvailable: false, refusal: refusal)
        case .idle where (failure?.attempts ?? 0) >= 3:
            guard let failure else { return nil }
            return Self(
                route: failure.relay ? .relay : .direct, attempts: failure.attempts, reason: failure.reason,
                relayAvailable: !failure.relay && refusal == nil && relayConnected && directStopped, refusal: refusal)
        case .connecting(_, let relay):
            if let failure, failure.attempts >= 3, let refusal {
                return Self(
                    route: relay ? .relay : .direct, attempts: failure.attempts, reason: failure.reason,
                    relayAvailable: false,
                    refusal: refusal, suggestion: true)
            }
            guard !relay, directStopped, relayConnected else { return nil }
            return Self(
                route: .direct, attempts: failure?.attempts ?? 3, reason: failure?.reason, relayAvailable: true,
                suggestion: true)
        case .ready:
            return nil
        default:
            return directStopped ? Self(route: .direct, attempts: 3, reason: nil, relayAvailable: relayConnected) : nil
        }
    }

    static func refusal(_ failure: MobileDataController.ScreenPathFailure?) -> ScreenGatewayIssue? {
        guard let failure, !failure.relayCanHelp, let error = failure.gatewayError else { return nil }
        return ScreenGatewayIssue.classify(error)
    }

    var offersRelay: Bool { route == .direct && relayAvailable && refusal == nil }
    var relayChoiceNote: String {
        remembersChoice
            ? L10n.render("중계 연결을 선택하면 이 네트워크에서 기억해요.")
            : L10n.render("이번 연결에서만 일반 영상을 써요.")
    }

    var title: String {
        if let refusal { return refusal.title }
        if suggestion { return L10n.render("직접 연결이 잘 되지 않아 다시 시도하는 중이에요") }
        return route == .direct
            ? L10n.render("직접 연결을 \(attempts)번 시도했지만 연결되지 않았어요")
            : L10n.render("인터넷 중계 연결을 \(attempts)번 시도했지만 연결되지 않았어요")
    }

    var reasonText: String? {
        if let refusal {
            if refusal == .unavailable(.other) { return L10n.render("폰이 화면 연결을 준비하지 못했어요. 잠시 뒤 다시 시도해 주세요.") }
            return refusal.detail
        }
        switch reason {
        case .directUnavailable?: return L10n.render("폰과 직접 연결하지 못했어요.")
        case .bootstrap?: return L10n.render("폰이 화면 연결을 준비하지 못했어요.")
        case .disconnected?: return L10n.render("연결이 중간에 끊겼어요.")
        case nil: return nil
        }
    }

    var relayNote: String? {
        guard route == .direct, refusal == nil else { return nil }
        return relayAvailable ? relayChoiceNote : L10n.render("인터넷 중계에 연결되어 있지 않아 지금은 중계를 사용할 수 없어요.")
    }

    var detail: String {
        (suggestion && refusal == nil ? [relayNote] : [reasonText, relayNote]).compactMap { $0 }.joined(separator: " ")
    }
}

struct MirrorEngineStatus: Equatable {
    var freshFrame = false
    var geometryChanged = false
    var wakeReleasesProtection = false
    var protectionNeedsUpdate = false
    var protectionProgress: ScreenProtectionProgress = .none
    var protectionOpeningFailed = false
    var unencryptedVideo = false
    var screenOff: MirrorScreenOffState = .idle

    @MainActor static func current(
        freshFrame: Bool, streamFailure: GoogleScreenFailureReason?,
        protection: ScreenProtectionController, internetScreen: Bool,
        transportWarning: MirrorTransportWarning? = nil,
        screenOff: MirrorScreenOffState = .idle
    ) -> Self {
        Self(
            freshFrame: freshFrame, geometryChanged: streamFailure == .geometryChanged,
            wakeReleasesProtection: ScreenProtectionPresentation.wakeReleasesCover(protection),
            protectionNeedsUpdate: ScreenProtectionStatusPresentation.needsPhoneUpdate(
                phase: protection.phase,
                route: .resolve(protection, internet: internetScreen), remoteFailure: protection.remoteFailure,
                remoteStartFailure: protection.remoteStartFailure),
            protectionProgress: ScreenProtectionProgress(protection.phase),
            protectionOpeningFailed: protection.phase == .preparing && protection.openingFailure != nil,
            unencryptedVideo: transportWarning == .legacyWiFiADB, screenOff: screenOff)
    }

    func liveNotice(_ state: MirrorPresentationState) -> String {
        state == .live ? MirrorScreenOffCopy.text(screenOff) ?? "" : ""
    }
}

enum MirrorStateCopy {
    static func title(_ state: MirrorPresentationState, freshFrame: Bool = false, geometryChanged: Bool = false)
        -> String
    {
        switch state {
        case .connecting: geometryChanged ? reconnecting(geometryChanged: true) : L10n.render("화면 연결을 준비하는 중이에요")
        case .awaitingFrame:
            geometryChanged
                ? reconnecting(geometryChanged: true)
                : freshFrame ? L10n.render("새 화면을 기다리는 중이에요") : L10n.render("첫 화면을 기다리는 중이에요")
        case .live: L10n.render("폰 화면 표시 중")
        case .stalled: L10n.render("폰 화면을 받지 못했어요")
        case .screenOff: L10n.render("폰 화면이 꺼져 있어요")
        case .reconnecting: reconnecting(geometryChanged: geometryChanged)
        }
    }

    static func reconnecting(geometryChanged: Bool) -> String {
        geometryChanged
            ? L10n.render("화면 크기가 바뀌어 다시 연결하는 중이에요")
            : L10n.render("화면 연결이 끊겨 다시 연결하는 중이에요")
    }

    static func frameStep(freshFrame: Bool) -> String {
        freshFrame ? L10n.render("새 화면 기다리는 중") : L10n.render("첫 화면 기다리는 중")
    }

    static func waitingDetail(unencryptedVideo: Bool) -> String {
        unencryptedVideo
            ? L10n.render("폰 화면에서 잠금을 풀어 주세요. 이 연결에서는 화면 영상이 암호화되지 않아요.")
            : L10n.render("폰 화면에서 잠금을 풀어 주세요")
    }
}

enum MirrorCommandCopy {
    static var title: String { L10n.render("화면 제어 명령을 보내지 못했어요") }
    static func recovery(_ recovery: MirrorCommandRecovery) -> String {
        switch recovery {
        case .closing: L10n.render("화면 창을 닫는 중이에요.")
        case .closed: L10n.render("제어 연결이 끊겨 화면 창을 닫았어요. 다시 연결해 주세요.")
        case .closeUnconfirmed: L10n.render("화면 창 종료를 확인하지 못했어요.")
        }
    }
    static func detail(_ failure: MirrorCommandFailure) -> String {
        switch failure {
        case .closed: L10n.render("화면 창과의 연결이 닫혔어요. 다시 연결해 주세요.")
        case .overflow: L10n.render("보낼 명령이 너무 많이 쌓였어요. 다시 연결해 주세요.")
        case .writeFailed: L10n.render("명령을 화면 창에 전달하지 못했어요. 다시 연결해 주세요.")
        case .timedOut: L10n.render("화면 창이 제때 응답하지 않았어요. 다시 연결해 주세요.")
        }
    }
}

enum MirrorScreenOffCopy {
    static func text(_ state: MirrorScreenOffState) -> String? {
        switch state {
        case .idle, .confirmed: nil
        case .requested: L10n.render("화면 끄기 확인 중")
        case .failed(_, .unconfirmed): L10n.render("화면 꺼짐을 확인하지 못했어요")
        case .failed(_, .unavailable): L10n.render("폰 연결을 확인할 수 없어 화면 꺼짐을 확인하지 못했어요")
        case .failed(_, .commandWrite): L10n.render("화면 끄기 명령을 보내지 못했어요")
        }
    }
}

extension MirroringState {
    var ownsRenderer: Bool {
        switch self {
        case .awaitingFrame(let id), .running(let id), .screenOff(let id), .problem(let id): id > 0
        case .idle, .preparing, .stopping: false
        }
    }
}

struct MirrorHostInput: Equatable {
    var state: MirrorPresentationState = .connecting
    var phoneConnected = true
    var waking = false
    var commandFailure: MirrorCommandFailure?
    var commandRecovery: MirrorCommandRecovery?
    var preparationFailure: ScreenOperationFailure?
    var gatewayIssue: ScreenGatewayIssue?
    var notReady: ScreenNotReadyReason?
    var reconnectsSoon = false
    var path: ScreenPathNotice?
    var phoneUpdateRequired = false
    var wakeReleasesProtection = false
    var unencryptedVideo = false
    var geometryChanged = false
    var wakeOutcome: PhoneWakeOutcome?

    @MainActor static func current(root: ProductRoot, state: MirrorPresentationState) -> Self {
        let mirror = root.mirror
        let mobile = root.mobileData
        let internet = root.service.activeTransport == .mobileData
        return Self(
            state: state,
            phoneConnected: root.service.allows(.screen)
                && root.service.status?.deviceID == mirror.recoveryIntent.deviceID,
            waking: root.isWakingPhone || (internet && mobile.isWakingDisplay),
            commandFailure: mirror.commandFailure, commandRecovery: mirror.commandRecovery,
            preparationFailure: mirror.preparationFailure,
            gatewayIssue: ScreenGatewayIssue.classify(error: mirror.gatewayFailure),
            notReady: .current(root: root),
            reconnectsSoon: root.service.status?.phoneAdbReady == true && mirror.canAutomaticallyPrepare
                && mirror.preparationFailure?.offersConnectionRepair == true,
            path: .current(root: root),
            phoneUpdateRequired: internet && mobile.phoneUpdateRequired,
            wakeReleasesProtection: ScreenProtectionPresentation.wakeReleasesCover(mirror.protection),
            unencryptedVideo: mirror.transportWarning == .legacyWiFiADB,
            geometryChanged: mirror.streamFailure == .geometryChanged)
    }
}

struct MirrorHostPresentation: Equatable {
    enum Retry: Equatable { case reconnectNow, reconnect, tryAgain, tryPathAgain, repairConnection }
    var title: String
    var detail: String?
    var lines: [String] = []
    var fix: PhoneControlNeed.Fix?
    var fixTitle: String?
    var showsProgress = false
    var showsSteps = false
    var showsWake = false
    var waking = false
    var wakeNote: String?
    var wakeStatus: String?
    var wakeStatusDetail: String?
    var retry: Retry = .reconnectNow
    var path: ScreenPathNotice?
    var ownsWindow = false
    var blocked = false
    var pathNote: String? {
        guard showsProgress, let path, path.suggestion else { return nil }
        return path.refusal == nil ? path.title : path.title + "\n" + path.detail
    }

    var retryTitle: String {
        switch retry {
        case .reconnectNow: L10n.render("지금 다시 연결")
        case .reconnect: L10n.render("다시 연결")
        case .tryAgain, .tryPathAgain: L10n.render("다시 시도")
        case .repairConnection: L10n.render("화면 연결 복구")
        }
    }

    static func resolve(_ input: MirrorHostInput) -> Self {
        var value = resolveState(input)
        if !input.phoneConnected {
            if value.showsSteps { value.detail = L10n.render("폰과 연결되어 있지 않아요") }
            value.showsSteps = false
            value.showsWake = false
        }
        value.waking = input.waking
        if value.showsWake, let outcome = input.wakeOutcome {
            value.wakeStatus = PhoneWakePresentation.text(outcome)
            value.wakeStatusDetail = PhoneWakePresentation.failureDetail(outcome)
        }
        return value
    }

    private static func resolveState(_ input: MirrorHostInput) -> Self {
        var value = resolveProgress(input)
        if input.state != .live, let path = input.path, path.suggestion { value.path = path }
        return value
    }

    private static func resolveProgress(_ input: MirrorHostInput) -> Self {
        let wakeNote = input.wakeReleasesProtection ? L10n.render("가리기도 풀려요") : nil
        if let failure = input.commandFailure {
            var closing = false
            if case .closing? = input.commandRecovery { closing = true }
            return Self(
                title: MirrorCommandCopy.title,
                detail: input.commandRecovery.map(MirrorCommandCopy.recovery) ?? MirrorCommandCopy.detail(failure),
                showsProgress: closing, retry: .reconnect, ownsWindow: true, blocked: true)
        }
        if input.state != .live {
            if let reason = input.notReady {
                return Self(
                    title: reason.title, detail: reason.detail, lines: reason.lines, fix: reason.fix,
                    fixTitle: reason.fixTitle,
                    retry: .repairConnection, blocked: true)
            }
            if input.reconnectsSoon {
                return Self(title: L10n.render("폰과 다시 잇는 중이에요"), showsProgress: true, retry: .repairConnection)
            }
            if let path = input.path, !path.suggestion {
                let retry: Retry =
                    input.preparationFailure?.offersConnectionRepair == true ? .repairConnection : .tryPathAgain
                return Self(title: path.title, detail: path.detail, retry: retry, path: path, blocked: true)
            }
            if let failure = input.preparationFailure, failure != .cancelled {
                return Self(
                    title: ScreenPreparationIssue.title(failure), detail: ScreenPreparationIssue.detail(failure),
                    retry: failure.offersConnectionRepair ? .repairConnection : .tryAgain, blocked: true)
            }
            if input.state == .stalled, let issue = input.gatewayIssue {
                return Self(title: issue.title, detail: issue.detail, retry: .tryAgain, blocked: true)
            }
            if input.phoneUpdateRequired {
                return Self(
                    title: ScreenGatewayIssue.updatePhone.title, detail: ScreenGatewayIssue.updatePhone.detail,
                    retry: .tryAgain, blocked: true)
            }
        }
        let waiting = MirrorStateCopy.waitingDetail(unencryptedVideo: input.unencryptedVideo)
        switch input.state {
        case .connecting:
            return Self(
                title: MirrorStateCopy.title(.connecting, geometryChanged: input.geometryChanged), detail: waiting,
                showsProgress: true, showsSteps: true, showsWake: true, wakeNote: wakeNote)
        case .awaitingFrame:
            return Self(
                title: MirrorStateCopy.title(.awaitingFrame, geometryChanged: input.geometryChanged), detail: waiting,
                showsProgress: true, showsWake: true, wakeNote: wakeNote)
        case .reconnecting:
            return Self(
                title: MirrorStateCopy.reconnecting(geometryChanged: input.geometryChanged), showsProgress: true,
                showsWake: true, wakeNote: wakeNote)
        case .stalled:
            return Self(
                title: MirrorStateCopy.title(.stalled),
                detail: L10n.render("폰 화면을 켜고 잠금을 푼 뒤 다시 연결해 주세요."),
                showsWake: true, wakeNote: wakeNote, retry: .reconnect, blocked: true)
        case .screenOff:
            return Self(
                title: MirrorStateCopy.title(.screenOff), showsWake: true, wakeNote: wakeNote, retry: .reconnect)
        case .live:
            return Self(title: MirrorStateCopy.title(.live), retry: .reconnect)
        }
    }
}

enum ScreenProtectionRoute: Equatable {
    case local
    case remote
    case remoteNeedsUpdate

    static func resolve(hasOwners: Bool, localTools: Bool, remoteGuard: Bool, internet: Bool) -> Self {
        guard hasOwners else { return internet ? .remote : .local }
        if localTools { return .local }
        return remoteGuard ? .remote : .remoteNeedsUpdate
    }

    @MainActor static func resolve(_ protection: ScreenProtectionController, internet: Bool) -> Self {
        resolve(
            hasOwners: protection.hasOwners,
            localTools: protection.canOpenPhoneSettings,
            remoteGuard: protection.remoteGuardAvailable, internet: internet)
    }

    var readsPhoneActivity: Bool { self == .local }
    var opensPhoneSettings: Bool { self == .local }
}

enum ScreenProtectionProgress: Equatable {
    case none, confirming, releasing

    init(_ phase: ScreenProtectionController.Phase) {
        switch phase {
        case .preparing: self = .confirming
        case .restoring: self = .releasing
        case .visible, .protected, .unavailable: self = .none
        }
    }

    var title: String? {
        switch self {
        case .none: nil
        case .confirming: L10n.render("가리기 확인 중")
        case .releasing: L10n.render("가리기 해제 확인 중")
        }
    }
}

struct ScreenProtectionStatusPresentation: Equatable {
    enum Tone: Equatable { case idle, progress, protected, problem }
    var title: String
    var detail: String?
    var tone: Tone
    var needsPhoneUpdate = false
    var opensPhoneSettings = false
    var settingsHint: String? {
        opensPhoneSettings || needsPhoneUpdate
            ? nil
            : L10n.render("폰 \(ProductName.app) 앱의 설정 탭 > 화면 보호에서 열어 주세요.")
    }
    var dismissesStartFailure = false

    static var updateTitle: String { L10n.render("화면 보호를 쓰려면 폰 앱을 업데이트해 주세요") }
    static var openingFailedTitle: String { L10n.render("화면을 가리지 못했어요. 폰 화면이 켜져 있을 수 있어요.") }
    static func openingFailureDetail(_ failure: ScreenProtectionController.OpeningFailure) -> String {
        let cause: String?
        switch failure {
        case .released(let reason): cause = ScreenGuardError.message(reason)
        case .start(let start): cause = startDetail(start)
        }
        return [cause, L10n.render("Mac이 계속 다시 가려 보고 있어요.")].compactMap { $0 }.joined(separator: " ")
    }

    static func resolve(
        phase: ScreenProtectionController.Phase, explanation: String, route: ScreenProtectionRoute,
        remoteFailure: GatewayError?, remoteStartFailure: ScreenOperationFailure? = nil, hasOwners: Bool,
        hasSettingsTarget: Bool = false, releaseAction: ScreenGuardReleaseActionState = .none,
        openingFailure: ScreenProtectionController.OpeningFailure? = nil
    ) -> Self {
        let issue = route == .local ? nil : remoteFailure.map(ScreenGatewayIssue.classify)
        let startFailure = route == .local ? nil : remoteStartFailure
        let opensSettings = route.opensPhoneSettings && hasSettingsTarget
        if needsPhoneUpdate(phase: phase, route: route, remoteFailure: remoteFailure, remoteStartFailure: startFailure)
        {
            return Self(
                title: updateTitle,
                detail: L10n.render("지금 폰 앱은 인터넷 연결에서 화면 보호를 확인할 수 없어요. 일반 설정의 폰 앱 업데이트에서 업데이트할 수 있어요."),
                tone: .problem, needsPhoneUpdate: true, dismissesStartFailure: startFailure != nil)
        }
        let note = explanation.isEmpty ? nil : explanation
        switch phase {
        case .visible:
            return Self(title: L10n.render("폰 화면 보기"), detail: note, tone: .idle, opensPhoneSettings: opensSettings)
        case .preparing where openingFailure != nil:
            return Self(
                title: openingFailedTitle, detail: openingFailure.map(openingFailureDetail), tone: .problem,
                opensPhoneSettings: opensSettings)
        case .preparing, .restoring:
            return Self(
                title: ScreenProtectionProgress(phase).title ?? "", detail: note, tone: .progress,
                opensPhoneSettings: opensSettings)
        case .protected:
            return Self(
                title: L10n.render("폰 화면을 가리는 중이에요"), detail: note, tone: .protected, opensPhoneSettings: opensSettings)
        case .unavailable:
            let detail: String?
            if explanation == ScreenGuardError.message("connection_wait") {
                detail = note
            } else if let startFailure {
                detail = startDetail(startFailure) ?? note
            } else if let issue {
                let releaseProblem = ScreenProtectionPresentation.release(releaseAction)?.kind == .problem
                detail = releaseProblem ? nil : remoteDetail(issue, screenClosed: !hasOwners)
            } else {
                detail = note
            }
            return Self(
                title: L10n.render("가리기 상태를 확인해야 해요"), detail: detail, tone: .problem,
                opensPhoneSettings: opensSettings,
                dismissesStartFailure: startFailure != nil)
        }
    }

    static func needsPhoneUpdate(
        phase: ScreenProtectionController.Phase, route: ScreenProtectionRoute,
        remoteFailure: GatewayError?, remoteStartFailure: ScreenOperationFailure? = nil
    ) -> Bool {
        guard route != .remoteNeedsUpdate else { return true }
        guard route != .local, phase == .unavailable else { return false }
        if remoteFailure.map(ScreenGatewayIssue.classify) == .updatePhone { return true }
        switch remoteStartFailure {
        case .capabilityRequired?, .phoneUpdateRequired?: return true
        case .gateway(let error)?: return ScreenGatewayIssue.classify(error) == .updatePhone
        default: return false
        }
    }

    @MainActor static func resolve(
        _ protection: ScreenProtectionController, internet: Bool, hasSettingsTarget: Bool = false
    ) -> Self {
        resolve(
            phase: protection.phase, explanation: protection.explanation,
            route: ScreenProtectionRoute.resolve(protection, internet: internet),
            remoteFailure: protection.remoteFailure,
            remoteStartFailure: protection.remoteStartFailure,
            hasOwners: protection.hasOwners, hasSettingsTarget: hasSettingsTarget,
            releaseAction: protection.releaseAction, openingFailure: protection.openingFailure)
    }

    static func startDetail(_ failure: ScreenOperationFailure) -> String? {
        switch failure {
        case .gateway(let error):
            switch ScreenGatewayIssue.classify(error) {
            case .busy: return L10n.render("폰이 다른 화면 요청을 처리 중이에요. 끝나면 다시 시도해요.")
            case let issue: return remoteDetail(issue, screenClosed: false)
            }
        case .notConnected: return L10n.render("폰 연결을 확인하고 다시 시도해 주세요.")
        case .deviceChanged: return L10n.render("폰이 바뀌어 작업을 멈췄어요. 원래 폰을 선택한 뒤 다시 시도해 주세요.")
        case .unavailable: return L10n.render("폰이 가렸는지 확인하지 못했어요. 폰 화면을 확인해 주세요.")
        case .capabilityRequired, .phoneUpdateRequired: return ScreenGatewayIssue.updatePhone.detail
        case .cancelled: return nil
        }
    }

    static func remoteDetail(_ issue: ScreenGatewayIssue, screenClosed: Bool) -> String {
        if screenClosed { return L10n.render("폰에서 가리기 해제 확인을 받지 못했어요. 폰 화면을 확인해 주세요.") }
        switch issue {
        case .phoneSetup: return L10n.render("폰에서 화면 공유와 화면 보호가 허용되어 있는지 확인해 주세요.")
        case .unavailable(.timedOut): return L10n.render("폰이 제때 응답하지 않아 가리기를 확인하지 못했어요. 폰 화면을 확인해 주세요.")
        case .unavailable, .busy, .updatePhone:
            return L10n.render("폰이 가렸는지 확인하지 못했어요. 폰 화면을 확인해 주세요.")
        }
    }
}

enum ScreenProtectionPresentation {
    @MainActor static func wakeReleasesCover(_ protection: ScreenProtectionController) -> Bool {
        if protection.phase == .protected { return true }
        guard protection.phase == .preparing else { return false }
        return !ScreenProtectionStatusPresentation.needsPhoneUpdate(
            phase: protection.phase,
            route: .resolve(protection, internet: false), remoteFailure: protection.remoteFailure,
            remoteStartFailure: protection.remoteStartFailure)
    }

    struct ReleaseLine: Equatable {
        enum Kind: Equatable { case pending, confirmed, problem }
        let text: String
        let kind: Kind
    }

    static func release(_ state: ScreenGuardReleaseActionState) -> ReleaseLine? {
        switch state {
        case .none: return nil
        case .awaitingRelease(let behavior), .requested(let behavior):
            switch behavior {
            case .lock: return ReleaseLine(text: L10n.render("잠금 확인 중"), kind: .pending)
            case .sleep: return ReleaseLine(text: L10n.render("화면 끄기 확인 중"), kind: .pending)
            case .show: return nil
            }
        case .acknowledged(let behavior):
            switch behavior {
            case .lock: return ReleaseLine(text: L10n.render("폰 잠금을 확인했어요"), kind: .confirmed)
            case .sleep: return ReleaseLine(text: L10n.render("폰 화면 끄기를 확인했어요"), kind: .confirmed)
            case .show: return nil
            }
        case .failed(let behavior):
            switch behavior {
            case .lock: return ReleaseLine(text: L10n.render("잠금을 적용하지 못했어요. 폰 화면을 확인해 주세요."), kind: .problem)
            case .sleep:
                return ReleaseLine(text: L10n.render("화면 끄기를 요청했지만 상태를 확인하지 못했어요. 폰 화면을 확인해 주세요."), kind: .problem)
            case .show: return nil
            }
        case .unconfirmed(let behavior):
            switch behavior {
            case .lock: return ReleaseLine(text: L10n.render("잠금을 확인하지 못했어요. 폰 화면을 확인해 주세요."), kind: .problem)
            case .sleep: return ReleaseLine(text: L10n.render("화면 꺼짐을 확인하지 못했어요. 폰 화면을 확인해 주세요."), kind: .problem)
            case .show: return nil
            }
        }
    }
}

struct MirrorQualityRow: Equatable, Identifiable {
    let title: String
    let value: String
    var id: String { title }
}

enum MirrorActiveRoute: Equatable, Sendable {
    case directADB, separateVideo, googleVideo
    init(launch: ScreenStreamSession.Launch?) {
        guard let launch else {
            self = .directADB
            return
        }
        self = launch.usesGoogleVideo ? .googleVideo : .separateVideo
    }
    var title: String {
        switch self {
        case .directADB: L10n.render("ADB 직접 영상")
        case .separateVideo: L10n.render("별도 영상")
        case .googleVideo: L10n.render("Google 영상")
        }
    }
}

enum MirrorActiveReceipt {
    static func line(route: MirrorActiveRoute?, decoder: MirrorDecoderSelection?) -> String? {
        guard let route else { return nil }
        let decoding: String
        switch decoder {
        case .videoToolbox?: decoding = L10n.render("하드웨어 디코딩")
        case .software?: decoding = L10n.render("소프트웨어 디코딩")
        case nil: decoding = L10n.render("디코딩 확인 전")
        }
        return L10n.render("현재 창: \(route.title), \(decoding)")
    }
}

enum MirrorActiveQuality {
    static func differs(saved options: ScrcpyOptions, active quality: MirrorStreamQuality?) -> Bool {
        guard let quality else { return false }
        return options.maxSize != quality.requestedSize
            || options.videoBitRateMbps != quality.requestedBitrate / 1_000_000
            || options.maxFPS != quality.requestedFPS
            || MirrorQualityPresentation.codecName(options.videoCodec)
                != MirrorQualityPresentation.codecName(quality.requestedCodec)
    }
    static func summary(_ quality: MirrorStreamQuality) -> String {
        MirrorQualityPresentation.summary(
            size: quality.requestedSize, megabits: quality.requestedBitrate / 1_000_000,
            fps: quality.requestedFPS, codec: MirrorQualityPresentation.codecName(quality.requestedCodec))
    }
}

enum MirrorScreenOffRecheck {
    static func resumes(_ observed: MirrorDisplayState?) -> Bool { observed == .on }
}

enum MirrorQualityPresentation {
    static func codecName(_ codec: MirrorStreamQuality.Codec) -> String { codec == .h264 ? "H.264" : "H.265" }
    static func codecName(_ codec: ScrcpyVideoCodec) -> String { codec == .h264 ? "H.264" : "H.265" }

    static func summary(size: Int, megabits: Int, fps: Int, codec: String) -> String {
        "\(size) px, \(megabits) Mbps, \(fps) fps, \(codec)"
    }

    static func rows(quality: MirrorStreamQuality?, decoder: MirrorDecoderSelection?) -> [MirrorQualityRow] {
        let unknown = L10n.render("수신 정보 없음")
        var rows: [MirrorQualityRow] = []
        if let quality {
            let requestedCodec = codecName(quality.requestedCodec)
            rows.append(
                .init(
                    title: L10n.render("요청 화질"),
                    value: summary(
                        size: quality.requestedSize,
                        megabits: quality.requestedBitrate / 1_000_000, fps: quality.requestedFPS, codec: requestedCodec
                    )))
            let admitted = quality.admittedBitrate / 1_000_000
            rows.append(
                .init(
                    title: L10n.render("비트레이트 상한"),
                    value: quality.bitrateLimited
                        ? L10n.render("\(admitted) Mbps, 요청보다 낮게 제한됨") : "\(admitted) Mbps"))
            rows.append(.init(title: L10n.render("수신 화질"), value: received(quality) ?? unknown))
            if let codec = quality.codec {
                rows.append(
                    .init(
                        title: L10n.render("코덱"),
                        value: quality.codecChanged
                            ? L10n.render("\(requestedCodec) 요청, \(codecName(codec)) 사용") : codecName(codec)))
            } else {
                rows.append(.init(title: L10n.render("코덱"), value: unknown))
            }
            if let target = megabits(quality.targetBitrate) {
                rows.append(.init(title: L10n.render("인코더 목표 비트레이트"), value: L10n.render("\(target) Mbps, 측정값 아님")))
            }
            if reportsAdaptation(quality) {
                let notYet = L10n.render("확인 전")
                rows.append(
                    .init(
                        title: L10n.render("영상 데이터 수신률"),
                        value: measuredMegabits(quality.receivedVideoBitsPerSecond).map { "\($0) Mbps" } ?? notYet))
                rows.append(
                    .init(
                        title: L10n.render("응답 왕복 시간"),
                        value: quality.gatewayRoundTripMilliseconds.flatMap(milliseconds) ?? notYet))
                rows.append(
                    .init(
                        title: L10n.render("폰 전송 대기"),
                        value: quality.laneBackpressureMilliseconds.flatMap { $0 >= 0 ? "\($0) ms" : nil } ?? notYet))
            }
            if let adaptation = adaptation(quality) {
                rows.append(.init(title: L10n.render("화질 자동 조절"), value: adaptation))
            }
        }
        rows.append(.init(title: L10n.render("디코더"), value: decoderTitle(decoder)))
        return rows
    }

    static func megabits(_ bitsPerSecond: Double?) -> String? {
        guard let bitsPerSecond, bitsPerSecond.isFinite, bitsPerSecond > 0 else { return nil }
        return String(format: "%.1f", bitsPerSecond / 1_000_000)
    }

    static func measuredMegabits(_ bitsPerSecond: Double?) -> String? {
        guard let bitsPerSecond, bitsPerSecond.isFinite, bitsPerSecond >= 0 else { return nil }
        return String(format: "%.1f", bitsPerSecond / 1_000_000)
    }

    static func milliseconds(_ value: Double) -> String? {
        value.isFinite && value >= 0 ? "\(Int(value.rounded())) ms" : nil
    }

    static func reportsAdaptation(_ quality: MirrorStreamQuality) -> Bool {
        quality.receivedVideoBitsPerSecond != nil || quality.gatewayRoundTripMilliseconds != nil
            || quality.laneBackpressureMilliseconds != nil || quality.adaptationFailure != nil
    }

    static func adaptation(_ quality: MirrorStreamQuality) -> String? {
        if quality.adaptationFailure != nil { return L10n.render("최근 화질 조절을 확인하지 못했어요") }
        let smaller = quality.adaptedSize.map { $0 < quality.requestedSize } ?? false
        let slower = quality.adaptedFPS.map { $0 < quality.requestedFPS } ?? false
        if smaller || slower {
            return L10n.render(
                "\(quality.adaptedSize ?? quality.requestedSize) px, \(quality.adaptedFPS ?? quality.requestedFPS) fps로 낮춤"
            )
        }
        if let target = quality.targetBitrate, target < Double(quality.admittedBitrate), let value = megabits(target) {
            return L10n.render("비트레이트 목표를 \(value) Mbps로 낮춤")
        }
        return nil
    }

    static func received(_ quality: MirrorStreamQuality) -> String? {
        let fps = quality.receivedFPS.flatMap { $0.isFinite && $0 >= 0 ? Int($0.rounded()) : nil }
        if let width = quality.width, let height = quality.height, width > 0, height > 0 {
            return fps.map { "\(width) × \(height), \($0) fps" } ?? "\(width) × \(height)"
        }
        return fps.map { "\($0) fps" }
    }

    static func decoderTitle(_ decoder: MirrorDecoderSelection?) -> String {
        switch decoder {
        case .videoToolbox?: L10n.render("하드웨어 디코더 (VideoToolbox)")
        case .software?: L10n.render("소프트웨어 디코딩")
        case nil: L10n.render("확인 전")
        }
    }
}

enum MirrorSessionSummary: Equatable {
    case preparing, waitingForScreen, stalled, screenOff

    static func resolve(state: MirroringState, wantsScreen: Bool) -> Self? {
        switch state {
        case .preparing: .preparing
        case .awaitingFrame: .waitingForScreen
        case .problem: .stalled
        case .screenOff: .screenOff
        case .idle: wantsScreen ? .preparing : nil
        case .running, .stopping: nil
        }
    }

    var text: String {
        switch self {
        case .preparing: MirrorStateCopy.title(.connecting)
        case .waitingForScreen: L10n.render("폰 화면을 기다리는 중이에요")
        case .stalled: MirrorStateCopy.title(.stalled)
        case .screenOff: MirrorStateCopy.title(.screenOff)
        }
    }

    func text(geometryChanged: Bool) -> String {
        geometryChanged && inProgress ? MirrorStateCopy.reconnecting(geometryChanged: true) : text
    }

    var inProgress: Bool { self == .preparing || self == .waitingForScreen }
}

enum AppWindowIssue {
    static func detail(_ state: AndroidAppWindowLauncher.PackageState?) -> String? {
        guard case .failed(let failure) = state else { return nil }
        switch failure {
        case .gateway(let error): return gateway(error)
        case .command: return MirrorCommandCopy.title
        case .preparation(.gateway(let error)): return gateway(error)
        case .preparation(.capabilityRequired), .preparation(.phoneUpdateRequired):
            return ScreenGatewayIssue.updatePhone.title
        case .launch(let error): return error.errorDescription
        case .firstFrameTimeout: return L10n.render("앱의 첫 화면을 받지 못했어요")
        case .terminated: return L10n.render("앱 화면 연결이 끊겼어요")
        case .preparation, .invalidPackage, .engineUnavailable: return L10n.render("앱 화면 연결을 시작하지 못했어요")
        }
    }

    private static func gateway(_ error: GatewayError) -> String {
        let issue = ScreenGatewayIssue.classify(error)
        return issue == .unavailable(.closed) ? L10n.render("앱 화면 연결이 끊겼어요") : issue.title
    }

    static func progress(_ state: AndroidAppWindowLauncher.PackageState?) -> String? {
        switch state {
        case .preparing?: L10n.render("앱 화면 연결 준비 중")
        case .waitingForFrame?: L10n.render("첫 화면 기다리는 중")
        case .live?, .failed?, nil: nil
        }
    }
}

enum PhoneWakePresentation {
    static func line(_ outcome: PhoneWakeOutcome, releasedCover: Bool) -> String {
        if releasedCover && outcome == .confirmed { return L10n.render("폰 화면을 켜고 가리기를 풀었어요") }
        let line = [text(outcome), failureDetail(outcome)].compactMap { $0 }.joined(separator: ". ")
        guard releasedCover && outcome != .requested else { return line }
        return line + (line.hasSuffix(".") ? " " : ". ") + L10n.render("가리기는 풀렸어요.")
    }

    static func text(_ outcome: PhoneWakeOutcome) -> String {
        switch outcome {
        case .requested: L10n.render("폰 화면 켜기를 요청했어요")
        case .confirmed: L10n.render("폰 화면이 켜진 것을 확인했어요")
        case .failed: L10n.render("화면 켜기를 요청하지 못했어요")
        }
    }

    static func failureDetail(_ outcome: PhoneWakeOutcome) -> String? {
        guard case .failed(let failure) = outcome else { return nil }
        switch failure {
        case .gateway(let error):
            if let issue = PhoneRequestIssue(error) { return issue.message }
            switch ScreenGatewayIssue.classify(error) {
            case .phoneSetup: return L10n.render("폰에서 화면 공유가 허용되어 있는지 확인해 주세요.")
            case .updatePhone: return L10n.render("폰 앱을 업데이트해야 이 기능을 쓸 수 있어요.")
            case .unavailable(.timedOut): return ScreenGatewayIssue.unavailable(.timedOut).detail
            case .busy: return PhoneRequestIssue.busy.message
            case .unavailable: return L10n.render("폰 연결을 확인하고 다시 시도해 주세요.")
            }
        case .capabilityRequired, .phoneUpdateRequired: return L10n.render("폰 앱을 업데이트해야 이 기능을 쓸 수 있어요.")
        case .notConnected, .unavailable: return L10n.render("폰 연결을 확인하고 다시 시도해 주세요.")
        case .deviceChanged: return L10n.render("폰이 바뀌어 작업을 멈췄어요. 원래 폰을 선택한 뒤 다시 시도해 주세요.")
        case .cancelled: return nil
        }
    }

}

enum AudioSharePresentation {
    static func failureDetail(_ failure: GatewayError?, mode: AudioCaptureMode) -> String {
        if mode == .systemOutput, let failure, ScreenGatewayIssue.classify(failure) == .phoneSetup {
            return L10n.render("폰 전체 소리는 ADB가 켜져 있어야 해요. 앱 재생 소리로 바꿔 주세요.")
        }
        return failureDetail(failure)
    }
    static func failureDetail(_ gateway: GatewayError?) -> String {
        guard let gateway else { return L10n.render("이 Mac에서 소리를 재생하지 못했어요. 연결을 확인해 주세요.") }
        switch ScreenGatewayIssue.classify(gateway) {
        case .phoneSetup: return L10n.render("폰에서 화면 공유가 허용되어 있는지 확인해 주세요.")
        case .busy: return ScreenGatewayIssue.busy.title
        case .updatePhone: return L10n.render("폰 앱을 업데이트해야 이 기능을 쓸 수 있어요.")
        case .unavailable: return L10n.render("지금은 폰 오디오를 받을 수 없어요.")
        }
    }
}
