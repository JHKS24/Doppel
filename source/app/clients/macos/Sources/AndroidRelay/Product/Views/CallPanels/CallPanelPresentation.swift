import AndroidRelayCore
import Foundation

enum CallPanelAudioRoute: Equatable, Sendable {
    case phoneHeadset, mac, phone

    static func incoming(
        decision: HandsFreeConnectionPolicy?, macAvailable: Bool,
        phoneHasHeadset: Bool
    ) -> Self {
        if phoneHasHeadset || decision?.reason == .sharedHeadset { return .phoneHeadset }
        if macAvailable, decision?.allowConnect == true { return .mac }
        return phoneHasHeadset ? .phoneHeadset : .phone
    }

    var incomingLine: String {
        switch self {
        case .phoneHeadset: L10n.render("폰에 무선 이어폰이 연결되어 있어 폰에서 받아요")
        case .mac: L10n.render("받으면 Mac 스피커와 마이크를 써요")
        case .phone: L10n.render("받으면 폰으로 통화해요")
        }
    }

    var activeLine: String {
        switch self {
        case .phoneHeadset: L10n.render("소리: 헤드폰 (폰에 연결됨)")
        case .mac: L10n.render("소리: Mac 스피커와 마이크")
        case .phone: L10n.render("소리: 폰")
        }
    }

    var symbol: String { self == .phoneHeadset ? "headphones" : self == .mac ? "speaker.wave.2" : "iphone" }
    var answerLabel: String { L10n.render(self == .mac ? "Mac에서 받기" : "받기") }
}

enum CallActiveAudio: Equatable, Sendable {
    case mac, requestingMac, returningToPhone, returnUnconfirmed, phoneHeadset, phone

    static func current(
        outcome: BluetoothCallController.AudioState, macConfirmed: Bool,
        externalPhoneAudio: Bool
    ) -> Self {
        switch outcome {
        case .macConfirmed: macConfirmed ? .mac : .requestingMac
        case .requestingMac: .requestingMac
        case .returningToPhone: .returningToPhone
        case .returnUnconfirmed: .returnUnconfirmed
        case .phoneControlled: externalPhoneAudio ? .phoneHeadset : .phone
        }
    }

    init(route: CallPanelAudioRoute) {
        switch route {
        case .mac: self = .mac
        case .phoneHeadset: self = .phoneHeadset
        case .phone: self = .phone
        }
    }

    var line: String {
        switch self {
        case .mac: L10n.render("소리: Mac 스피커와 마이크")
        case .requestingMac: L10n.render("Mac 오디오 요청 중")
        case .returningToPhone: L10n.render("폰으로 오디오를 옮기는 중")
        case .returnUnconfirmed: L10n.render("폰으로 옮겼는지 확인하지 못했어요")
        case .phoneHeadset: L10n.render("소리: 헤드폰 (폰에 연결됨)")
        case .phone: L10n.render("오디오는 폰에서 제어해요")
        }
    }

    var symbol: String {
        switch self {
        case .mac, .requestingMac: "speaker.wave.2"
        case .phoneHeadset: "headphones"
        case .returningToPhone, .returnUnconfirmed, .phone: "iphone"
        }
    }

    var involvesMac: Bool { self == .mac || self == .requestingMac }
}

struct IncomingCallPresentation: Equatable, Sendable {
    let route: CallPanelAudioRoute
    let incomingLine: String
    let disabledReason: String?
    let isAnswering: Bool
    let canReject: Bool
    private let answersNow: Bool
    let phoneOnlyReason: String?
    let fields: V2CallFields?
    let sim: CallSimPresentation
    var simLabel: String? { sim.label }

    init(
        route: CallPanelAudioRoute, callsAllowed: Bool, controlReady: Bool,
        listenOnMac: Bool = false, preparingAudio: Bool = false, actionPending: Bool = false,
        control: CallControlAvailability? = nil, fields: V2CallFields? = nil, sim: CallSimPresentation = .none
    ) {
        self.route = route
        incomingLine = listenOnMac && route == .phone ? L10n.render("받으면 통화 소리를 Mac으로 옮겨요") : route.incomingLine
        self.fields = fields
        self.sim = sim
        phoneOnlyReason = callsAllowed ? control?.reason : nil
        isAnswering = preparingAudio
        answersNow =
            callsAllowed && self.phoneOnlyReason == nil && route != .phoneHeadset && (preparingAudio || actionPending)
        canReject = callsAllowed && controlReady && !preparingAudio && !actionPending && phoneOnlyReason == nil
        if !callsAllowed {
            disabledReason = L10n.render("폰을 연결하고 전화 기능을 켜 주세요.")
        } else if let phoneOnlyReason {
            disabledReason = phoneOnlyReason
        } else if route == .phoneHeadset {
            disabledReason = L10n.render("이어폰과 엉키지 않게 Mac에서 받기를 꺼 두었어요")
        } else if preparingAudio {
            disabledReason = L10n.render(route == .mac ? "Mac 통화 소리 준비 중" : "전화를 받는 중")
        } else if actionPending {
            disabledReason = L10n.render("전화 응답을 기다리는 중")
        } else if !controlReady {
            disabledReason = CallReadinessNotice.controlPermission.message
        } else {
            disabledReason = nil
        }
    }

    var canAnswer: Bool { disabledReason == nil }
    func reasonUnderButtons(said: String?, controlsHidden: Bool) -> String? {
        guard !controlsHidden, !answersNow, disabledReason != said else { return nil }
        return disabledReason
    }
    var showsControls: Bool { phoneOnlyReason == nil }
}

struct MissedCallTrace: Equatable, Sendable {
    let sessionID: String
    let name: String?
    let number: String?
    let time: Date
}

@MainActor final class CallPanelSessionTracker {
    var session = CallPanelSession()
    var postMissed: ((MissedCallTrace) -> Void)?
    private struct Rejection {
        let id: UUID
        let context: String
        let sessionID: String
        let wasRejected: Bool
        var deferredMissed: MissedCallTrace?
    }
    private var rejection: Rejection?

    func beginRejection() -> UUID? {
        guard session.state == .ringing, rejection == nil else { return nil }
        let id = UUID()
        rejection = Rejection(
            id: id, context: session.context, sessionID: session.sessionID,
            wasRejected: session.rejected)
        session.reject()
        return id
    }

    func finishRejection(_ id: UUID?, succeeded: Bool) {
        guard let pending = rejection, pending.id == id else { return }
        rejection = nil
        guard !succeeded, session.context == pending.context, session.sessionID == pending.sessionID else { return }
        if session.state == .ringing { session.reject(pending.wasRejected) }
        if let missed = pending.deferredMissed { postMissed?(missed) }
    }

    func observe(
        _ next: ProductCallState.State, context: String,
        name: String?, number: String?, phoneSession: String? = nil, now: Date = Date()
    ) -> MissedCallTrace? {
        if next == .unavailable || context != session.context || (next == .ringing && session.state != .ringing)
            || (phoneSession != nil && phoneSession != session.sessionID)
        {
            rejection = nil
        }
        if next == .idle, session.state == .ringing, session.wasShown,
            let pending = rejection, !pending.wasRejected
        {
            rejection?.deferredMissed = MissedCallTrace(
                sessionID: session.sessionID,
                name: session.name, number: session.number, time: now)
        }
        return session.observe(next, context: context, name: name, number: number, phoneSession: phoneSession, now: now)
    }

    func reset() {
        rejection = nil
        session = CallPanelSession()
    }
}

struct CallPanelSession: Sendable {
    private(set) var context = ""
    private(set) var state = ProductCallState.State.unavailable
    private(set) var sessionID = UUID().uuidString
    private(set) var name: String?
    private(set) var number: String?
    private(set) var startedAt: Date?
    private(set) var ignored = false
    private(set) var rejected = false
    private(set) var wasShown = false
    private var pendingDial: (name: String?, number: String, at: Date)?
    private(set) var established: (name: String?, number: String?)?

    mutating func rememberOutgoing(name: String?, number: String, now: Date = Date()) {
        pendingDial = (name, number, now)
    }
    func outgoing(at now: Date) -> (name: String?, number: String)? {
        guard let pendingDial, now.timeIntervalSince(pendingDial.at) < CallTiming.outgoingIdentityLifetime else {
            return nil
        }
        return (pendingDial.name, pendingDial.number)
    }
    mutating func clearOutgoing() { pendingDial = nil }
    mutating func markShown() { wasShown = true }
    mutating func forgetCaller() {
        name = nil
        number = nil
    }
    static func changedCaller(_ previous: String?, _ next: String?) -> Bool {
        guard let previous = previous?.callPanelNonEmpty, let next = next?.callPanelNonEmpty else { return false }
        return PhoneNumberFormatting.withoutDisplayFormatting(previous)
            != PhoneNumberFormatting.withoutDisplayFormatting(next)
    }
    static func messageNumber(_ number: String?) -> String? {
        number.flatMap { PhoneRecipient.validated($0) }
    }
    mutating func ignore() { ignored = true }
    mutating func reject(_ value: Bool = true) { rejected = value }

    mutating func observe(
        _ next: ProductCallState.State, context: String,
        name: String?, number: String?, phoneSession: String? = nil, now: Date = Date()
    ) -> MissedCallTrace? {
        if self.context != context {
            self = Self()
            self.context = context
        }
        let previous = state
        var missed: MissedCallTrace?
        if next == .unavailable, phoneSession == sessionID {
            state = next
            clearOutgoing()
            return nil
        }
        let resumed = previous == .unavailable && phoneSession == sessionID
        let changed = phoneSession != nil && phoneSession != sessionID
        if (next == .ringing && !resumed && (changed || previous != .ringing)) || (next == .active && changed) {
            established = next == .ringing && previous == .active ? (self.name, self.number) : nil
            sessionID = phoneSession ?? UUID().uuidString
            self.name = nil
            self.number = nil
            startedAt = nil
            ignored = false
            rejected = false
            wasShown = false
            if next == .ringing { clearOutgoing() }
        }
        if next == .ringing || next == .active {
            if phoneSession == nil, next == .ringing, previous == .ringing, Self.changedCaller(self.number, number) {
                self.name = nil
                sessionID = UUID().uuidString
                ignored = false
                rejected = false
                wasShown = false
            }
            if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.name = name }
            if let number, !number.isEmpty { self.number = number }
            if next == .active, startedAt == nil {
                startedAt = now
                if previous != .ringing && !resumed {
                    let outgoing = outgoing(at: now)
                    self.number = number?.callPanelNonEmpty ?? outgoing?.number
                    self.name = name?.callPanelNonEmpty ?? (self.number == outgoing?.number ? outgoing?.name : nil)
                } else if established != nil {
                    self.name = name?.callPanelNonEmpty
                    self.number = number?.callPanelNonEmpty
                }
                established = nil
                clearOutgoing()
            }
        } else {
            if next == .idle, previous == .ringing, wasShown, !rejected {
                missed = MissedCallTrace(sessionID: sessionID, name: self.name, number: self.number, time: now)
            }
            self.name = nil
            self.number = nil
            startedAt = nil
            ignored = false
            rejected = false
            wasShown = false
            established = nil
            if next == .unavailable { clearOutgoing() }
        }
        state = next
        return missed
    }

    static func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds >= 3_600 { return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

extension String {
    var callPanelNonEmpty: String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
