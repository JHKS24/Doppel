import AndroidRelayCore
import Foundation

extension ProductCallState {
    var hasLiveCall: Bool { state == .active || isRinging }
    var canDial: Bool { dialReady == true && !hasLiveCall }
}

enum CallRequestKind: Equatable {
    case answer, reject, end, dial, other

    init(action: String?) {
        switch action {
        case "callAnswer": self = .answer
        case "callReject": self = .reject
        case "callEnd": self = .end
        case "callDial": self = .dial
        default: self = .other
        }
    }

    var confirmation: String {
        switch self {
        case .answer: L10n.render("폰에서 전화를 받았어요")
        case .reject: L10n.render("폰에서 전화를 거절했어요")
        case .end: L10n.render("폰에서 통화를 종료했어요")
        case .dial: L10n.render("폰에서 전화를 걸었어요")
        case .other: L10n.render("폰에서 요청을 처리했어요")
        }
    }
}

enum CallCommandNotice: Equatable {
    case inProgress
    case checking
    case unconfirmed
    case lookupUnavailable
    case confirmed(CallRequestKind)
    case failed(CallCommandOutcome.Failure)

    static func current(_ outcome: CallCommandOutcome) -> Self? {
        switch outcome {
        case .idle, .confirmed: nil
        case .requested, .accepted: .inProgress
        case .unknown: .unconfirmed
        case .failed(let reason): .failed(reason)
        }
    }

    static func visible(
        _ outcome: CallCommandOutcome, pending: Bool,
        resultState: ProductCallState.State?, currentState: ProductCallState.State
    ) -> Self? {
        visible(
            outcome, receipt: nil, action: nil, pending: pending, checking: false, checkedByUser: false,
            resultState: resultState, currentState: currentState)
    }

    static func visible(
        _ outcome: CallCommandOutcome, receipt: ActionReceiptResult?, action: String?,
        pending: Bool, checking: Bool, checkedByUser: Bool,
        resultState: ProductCallState.State?, currentState: ProductCallState.State
    ) -> Self? {
        if checking { return .checking }
        switch outcome {
        case .idle: return nil
        case .requested, .accepted: return pending ? .inProgress : nil
        case .confirmed:
            return checkedByUser && resultState == currentState ? .confirmed(CallRequestKind(action: action)) : nil
        case .unknown:
            guard resultState == currentState else { return nil }
            return receipt == .unavailable ? .lookupUnavailable : .unconfirmed
        case .failed(let reason):
            return resultState == currentState ? .failed(reason) : nil
        }
    }

    static func canCheck(
        outcome: CallCommandOutcome, receipt: ActionReceiptResult?, requestID: String?,
        receiptsAvailable: Bool?
    ) -> Bool {
        outcome == .unknown && requestID != nil && receiptsAvailable == true && receipt != .unavailable
    }

    var message: String {
        switch self {
        case .inProgress: L10n.render("전화 응답을 기다리는 중")
        case .checking: L10n.render("결과를 확인하는 중이에요")
        case .unconfirmed: L10n.render("통화 요청 결과를 확인하지 못했어요")
        case .lookupUnavailable: L10n.render("이 폰에서는 결과를 확인할 수 없어요")
        case .confirmed(let kind): kind.confirmation
        case .failed(let reason):
            switch reason {
            case .staleCall: L10n.render("통화가 바뀌어 요청을 실행하지 않았어요")
            case .permission: L10n.render("폰에서 '전화' 권한을 허용해 주세요")
            case .invalidNumber: L10n.render("전화번호 형식을 확인해 주세요")
            case .emergencyUnsupported: L10n.render("긴급 전화는 폰에서 직접 걸어 주세요")
            case .callInProgress: L10n.render("통화 중에는 새로 걸 수 없어요")
            case .disabled: L10n.render("기능이 꺼져 있어요. 두 기기의 설정에서 켠 뒤 다시 시도해 주세요.")
            case .unavailable: L10n.render("지금은 폰에서 처리할 수 없어요")
            case .cancelled: L10n.render("요청을 취소했어요")
            }
        }
    }

    var isFailure: Bool { if case .failed = self { true } else { false } }
    var isProgress: Bool { self == .inProgress || self == .checking }

    var symbol: String {
        switch self {
        case .inProgress, .checking: "hourglass"
        case .unconfirmed: "questionmark.circle"
        case .lookupUnavailable: "info.circle"
        case .confirmed: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        }
    }
}

enum CallSimPresentation: Equatable {
    case none
    case label(String)
    case permissionRequired
    case unavailable
    case failed

    static func resolve(
        subscriptionID: Int64?, roster: ProductPhoneModel.SubscriptionRosterState,
        subscriptions: [ProductSubscription]
    ) -> Self {
        guard subscriptionID != nil else { return .none }
        switch roster {
        case .permissionRequired: return .permissionRequired
        case .unavailable: return .unavailable
        case .notRequested, .loading, .loaded, .failed:
            if let label = CallHeadline.simLabel(subscriptionID: subscriptionID, subscriptions: subscriptions) {
                return .label(label)
            }
            return roster == .failed ? .failed : .none
        }
    }

    var label: String? { if case .label(let value) = self { value } else { nil } }

    var note: String? {
        switch self {
        case .permissionRequired: L10n.render("통화 SIM을 표시하려면 폰 권한이 필요해요")
        case .unavailable: L10n.render("이 폰에서는 SIM 정보를 확인할 수 없어요")
        case .failed: L10n.render("통화 SIM을 불러오지 못했어요")
        case .none, .label: nil
        }
    }
}

enum CallReadinessNotice: Equatable {
    case checking
    case phonePermission
    case controlPermission
    case dialPermission
    case controlAndDialPermission
    case legacyUnavailable

    static func current(callsAllowed: Bool, state: ProductCallState, capabilities: CallCapabilities?) -> Self? {
        guard callsAllowed else { return nil }
        if let capabilities {
            if !capabilities.observe { return .phonePermission }
            return missingPermission(control: capabilities.control, dial: capabilities.dial)
                ?? (state.state == .unavailable ? .checking : nil)
        }
        if state.state == .unavailable, state.dialReady == nil { return .checking }
        if CallControlAvailability.current(state: state, capabilities: nil).hidesControls { return nil }
        guard state.state != .unavailable, let dial = state.dialReady else { return .legacyUnavailable }
        return missingPermission(control: state.controlReady, dial: dial)
    }

    private static func missingPermission(control: Bool, dial: Bool) -> Self? {
        switch (control, dial) {
        case (false, false): .controlAndDialPermission
        case (false, true): .controlPermission
        case (true, false): .dialPermission
        case (true, true): nil
        }
    }

    func footerMessage(during call: ProductCallState.State) -> String? {
        switch (call, self) {
        case (.ringing, _): nil
        case (.active, .controlPermission), (.active, .controlAndDialPermission):
            L10n.render("Mac에서 통화를 종료할 수 없어요. 폰에서 ‘전화 받기’ 권한을 허용해 주세요.")
        default: message
        }
    }

    var message: String {
        switch self {
        case .checking: L10n.render("통화 상태 확인 중")
        case .phonePermission: L10n.render("Mac에서 전화를 보려면 폰에서 ‘통화 상태’ 권한을 허용해 주세요.")
        case .controlPermission: L10n.render("Mac에서 전화를 받을 수 없어요. 폰에서 ‘전화 받기’ 권한을 허용해 주세요.")
        case .dialPermission: L10n.render("Mac에서 전화를 걸려면 폰에서 ‘전화 걸기’ 권한을 허용해 주세요.")
        case .controlAndDialPermission: L10n.render("폰에서 ‘전화 받기’와 ‘전화 걸기’ 권한을 허용해 주세요.")
        case .legacyUnavailable: L10n.render("폰 앱에서 통화 권한을 확인해 주세요.")
        }
    }

    var symbol: String { self == .checking ? "arrow.triangle.2.circlepath" : "exclamationmark.circle" }
    var offersSettings: Bool { self != .checking }
}

extension ProductCallState {
    var answerReady: Bool? {
        guard state != .unavailable, dialReady != nil,
            !CallControlAvailability.current(state: self, capabilities: nil).hidesControls
        else { return nil }
        return controlReady
    }
}

enum CallControlAvailability: Equatable {
    case ready
    case phoneOnly(waiting: Bool)
    case unconfirmed
    case unavailable

    static func current(state: ProductCallState, capabilities: CallCapabilities?) -> Self {
        if state.controlReady { return .ready }
        guard let fields = state.fieldsV2, capabilities?.control != false,
            state.state == .ringing || state.state == .active
        else { return .unavailable }
        if fields.waiting || capabilities?.control == true { return .phoneOnly(waiting: fields.waiting) }
        return .unconfirmed
    }

    var hidesControls: Bool {
        switch self {
        case .phoneOnly, .unconfirmed: true
        case .ready, .unavailable: false
        }
    }

    var reason: String? {
        switch self {
        case .phoneOnly(waiting: true): L10n.render("대기 중인 전화는 폰에서 받아 주세요")
        case .phoneOnly(waiting: false): L10n.render("통화가 여러 개일 수 있어 폰에서 처리해 주세요")
        case .unconfirmed: L10n.render("Mac에서 이 전화를 다룰 수 있는지 폰이 아직 알려 주지 않았어요. 폰에서 처리해 주세요")
        case .ready, .unavailable: nil
        }
    }
}

struct CallHeadline: Equatable {
    let title: String
    let detail: String
    let avatarName: String

    static func incoming(name: String?, number: String?, fields: V2CallFields?, simLabel: String?) -> Self {
        let unknown = fields?.identityKnown == false
        let caller =
            unknown
            ? nil
            : name?.callPanelNonEmpty ?? number?.callPanelNonEmpty.map { RecentGroup.displayNumber($0, country: nil) }
        let title = caller ?? (unknown ? L10n.render("발신자 정보 없음") : L10n.render("번호 표시 제한"))
        let detail: String
        if fields?.waiting == true {
            detail = simLabel.map { L10n.render("통화 대기 중, \($0)") } ?? L10n.render("통화 대기 중")
        } else {
            detail = simLabel.map { L10n.render("\($0)로 전화가 왔어요") } ?? L10n.render("폰에 전화가 왔어요")
        }
        return Self(title: title, detail: detail, avatarName: caller ?? "")
    }

    static func simLabel(subscriptionID: Int64?, subscriptions: [ProductSubscription]) -> String? {
        guard subscriptions.count > 1, let subscriptionID,
            let slot = subscriptions.first(where: { Int64($0.id) == subscriptionID })?.slot, slot >= 0
        else { return nil }
        return L10n.render("SIM \(slot + 1)")
    }

    var summary: String { detail + ", " + title }
}

enum IncomingCallNotificationIssue: Equatable {
    case askPermission
    case openSettings

    static func current(
        delivery: RelayUserNotifications.IncomingDelivery,
        authorization: RelayUserNotifications.AuthorizationState
    ) -> Self? {
        switch authorization {
        case .notDetermined: return .askPermission
        case .denied, .alertsDisabled: return .openSettings
        case .unknown, .enabled, .deliveryFailed: return delivery == .permissionRequired ? .openSettings : nil
        }
    }

    var message: String { L10n.render("수신 전화 알림을 허용해 주세요") }
    var actionTitle: String { self == .askPermission ? L10n.render("알림 허용") : L10n.render("시스템 설정 열기") }
}

enum CallEndPresentation {
    static var neutral: String { L10n.render("통화가 종료됐어요") }
    static let linger: Duration = .milliseconds(1_500)
}
