import AndroidRelayCore
import Foundation
import SwiftUI

enum MessageSIMAttribution: Equatable {
    case known(String)
    case unknown
    case notShown

    static func resolve(actual: Int64?, subscriptions: [ProductSubscription]) -> Self {
        if let actual, let slot = subscriptions.first(where: { Int64($0.id) == actual })?.slot, slot >= 0 {
            return .known(L10n.render("SIM \(slot + 1)"))
        }
        return subscriptions.count > 1 ? .unknown : .notShown
    }

    var suffix: String? {
        switch self {
        case .known(let sim): sim
        case .unknown: L10n.render("사용한 SIM 확인 불가")
        case .notShown: nil
        }
    }

    var sent: String { suffix.map { L10n.render("전송됨, \($0)") } ?? L10n.render("전송됨") }
    var delivered: String { suffix.map { L10n.render("수신 확인됨, \($0)") } ?? L10n.render("수신 확인됨") }
}

struct MessageSendStatus: Equatable {
    enum Tone: Equatable { case neutral, attention, failure }
    enum Action: Equatable { case checkAgain, retry, edit, resendAll }
    let text: String
    var tone = Tone.neutral
    var inProgress = false
    var action: Action?

    static func resolve(
        _ detail: MessageSendDetail?, sim: MessageSIMAttribution, hasAttachment: Bool,
        checking: Bool = false, check: MessageReceiptCheckResult? = nil,
        subscriptions: [ProductSubscription] = []
    ) -> Self {
        guard let detail else { return unresolved(checking: checking, check: check) }
        switch detail.phase {
        case .preparing, .submitted:
            return .init(text: L10n.render("보내는 중"), inProgress: true)
        case .uploading:
            guard detail.bytesTotal > 0 else { return .init(text: L10n.render("보내는 중"), inProgress: true) }
            let percent = Int(min(100, max(0, detail.bytesSent * 100 / detail.bytesTotal)))
            return .init(text: L10n.render("첨부 업로드 \(percent)%"), inProgress: true)
        case .checking:
            return .init(text: L10n.render("전송 결과 확인 중"), inProgress: true)
        case .unknown:
            return unresolved(checking: checking, check: check)
        case .partial:
            return .init(
                text: partialText(detail), tone: .attention,
                action: detail.needsDuplicateConfirmation ? .resendAll : nil)
        case .sent:
            return .init(text: sim.sent)
        case .delivered:
            return .init(text: sim.delivered)
        case .failed:
            let text =
                detail.failure == .size
                ? detail.sizeFailure.map { MessageSizeFailureText.text($0, subscriptions: subscriptions) } : nil
            return .init(
                text: text ?? MessageSendFailureText.text(detail.failure, hasAttachment: hasAttachment), tone: .failure,
                action: detail.failure?.needsEditing == true
                    ? .edit : MessageSendFailureText.retryable(detail.failure) ? .retry : nil)
        }
    }

    private static func unresolved(checking: Bool, check: MessageReceiptCheckResult?) -> Self {
        if checking { return .init(text: L10n.render("전송 결과 확인 중"), inProgress: true) }
        switch check {
        case .phoneUnreachable:
            return .init(text: L10n.render("폰에 연결할 수 없어 결과를 확인하지 못했어요."), tone: .attention, action: .checkAgain)
        case .stillUnknown:
            return .init(text: L10n.render("아직 전송 결과를 확인하지 못했어요."), tone: .attention, action: .checkAgain)
        case .failed(let reason) where reason != .cancelled:
            return .init(text: MessageCheckFailureText.text(reason), tone: .attention, action: .checkAgain)
        default:
            return .init(text: L10n.render("전송 결과를 확인할 수 없어요"), tone: .attention, action: .checkAgain)
        }
    }

    @MainActor func displayedText(for message: LocalOutgoingMessage, in model: ProductPhoneModel) -> String {
        guard model.messageSendFailure == .participantsUnknown, action == .retry || action == .resendAll,
            !model.retryRecipientsMatch(message)
        else { return text }
        return MessageSendFailureText.text(.participantsUnknown, hasAttachment: message.attachmentName != nil)
    }

    static func partialText(_ detail: MessageSendDetail) -> String {
        var text: String
        if let total = detail.partsTotal, let sent = detail.partsSent, total > 0 {
            text = L10n.render("\(total)개 중 \(sent)개 전송됨")
            if let delivered = detail.partsDelivered, delivered > 0 {
                text = L10n.render("\(text), \(delivered)개 수신 확인됨")
            }
        } else {
            text = L10n.render("일부만 전송됨")
        }
        if detail.replacementID != nil { text = L10n.render("\(text), 다시 보내기 요청됨") }
        return text
    }
}

enum MessageSendFailureText {
    static func text(_ failure: MessageSendDetail.Failure?, hasAttachment: Bool) -> String {
        switch failure {
        case .permission: L10n.render("폰에서 문자 보내기 권한을 허용해 주세요.")
        case .sim: L10n.render("보낼 SIM을 골라 주세요.")
        case .size: hasAttachment ? L10n.render("첨부가 보낼 수 있는 크기를 넘었어요.") : L10n.render("메시지가 너무 길어 보내지 못했어요.")
        case .space: L10n.render("폰 저장 공간이 부족해요.")
        case .unsupported: L10n.render("폰이 이 전송을 지원하지 않아요.")
        case .groupUnsupported: L10n.render("그룹 MMS 답장은 아직 지원하지 않아요.")
        case .participantsUnknown: L10n.render("참여자를 확인할 수 없어 보내지 않았어요.")
        case .deviceChanged: L10n.render("연결된 폰이 바뀌어 보내지 않았어요.")
        case .expired: L10n.render("첨부가 만료되어 다시 업로드해야 해요.")
        case .storage: L10n.render("전송 기록을 저장하지 못해 보내지 않았어요.")
        case .disabled: L10n.render("문자 기능이 꺼져 있어 보내지 않았어요.")
        case .paused: L10n.render("연결이 멈춰 있어서 보내지 않았어요.")
        case .identity: L10n.render("폰을 확인하지 못해 보내지 않았어요.")
        case .corrupt: L10n.render("첨부를 읽지 못해 보내지 않았어요.")
        case .cancelled: L10n.render("전송이 취소됐어요.")
        case .unavailable, nil: L10n.render("보내지 못했어요.")
        }
    }

    static func retryable(_ failure: MessageSendDetail.Failure?) -> Bool {
        guard let failure else { return true }
        return !failure.needsEditing && ![.groupUnsupported, .participantsUnknown, .unsupported].contains(failure)
    }
}

enum MessageCheckFailureText {
    static func text(_ reason: MessageSendDetail.Failure) -> String {
        switch reason {
        case .permission: L10n.render("폰에서 문자 권한을 허용해야 결과를 확인할 수 있어요.")
        case .disabled: L10n.render("문자 기능이 꺼져 있어 결과를 확인하지 못했어요.")
        case .paused: L10n.render("연결이 멈춰 있어서 결과를 확인하지 못했어요.")
        case .deviceChanged: L10n.render("연결된 폰이 바뀌어 결과를 확인하지 못했어요.")
        default: L10n.render("전송 결과를 확인하지 못했어요.")
        }
    }
}

enum MessageSizeFailureText {
    static func text(_ failure: MessageSizeFailure, subscriptions: [ProductSubscription] = []) -> String {
        let sim = simName(failure.subscriptionID, subscriptions: subscriptions)
        switch (failure.source, failure.maximum) {
        case (.appAttachment, let maximum?): return L10n.render("첨부가 앱 첨부 한도 \(bytes(maximum))를 넘었어요.")
        case (.appMessage, let maximum?): return L10n.render("메시지가 앱 전송 한도 \(bytes(maximum))를 넘었어요.")
        case (.appBody, let maximum?): return L10n.render("본문이 \(maximum.formatted())자 한도를 넘었어요.")
        case (.carrierAttachment, let maximum?):
            return failure.known == false
                ? L10n.render("첨부가 \(sim)에 적용한 보수적인 제한 \(bytes(maximum))를 넘었어요.")
                : L10n.render("첨부가 \(sim)의 통신사 첨부 제한 \(bytes(maximum))를 넘었어요.")
        case (.carrierMessage, let maximum?):
            return failure.known == false
                ? L10n.render("메시지가 \(sim)에 적용한 보수적인 제한 \(bytes(maximum))를 넘었어요.")
                : L10n.render("메시지가 \(sim)의 통신사 제한 \(bytes(maximum))를 넘었어요.")
        case (.unknownRemote, _), (_, nil):
            return L10n.render("폰이 크기 제한으로 거부했지만 제한값은 알려주지 않았어요.")
        }
    }

    static func notice(_ limit: V2MmsLimit?) -> String {
        guard let limit else { return L10n.render("파일은 MMS로 한 번에 하나씩 보내요. 보낼 수 있는 크기는 통신사가 정하고, 더 큰 사진은 줄여서 보내요.") }
        return L10n.render(
            "파일은 MMS로 한 번에 하나씩 보내요. 이 회선은 통신사 한도에 따라 \(bytes(min(limit.maxAttachmentBytes, Int64(MessagePolicy.attachmentMaximumBytes))))까지 보낼 수 있고, 더 큰 사진은 줄여서 보내요."
        )
    }

    static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file).locale(L10n.language.locale))
    }

    static func simName(_ id: Int64?, subscriptions: [ProductSubscription]) -> String {
        if case .known(let name) = MessageSIMAttribution.resolve(actual: id, subscriptions: subscriptions), id != nil {
            return name
        }
        return L10n.render("이 SIM")
    }
}

enum MessageProviderState: Equatable {
    case received, sent, delivered, draft, queued, failed, partial, unknown

    static func resolve(_ fields: V2MessageFields?) -> Self {
        guard let fields else { return .unknown }
        return resolve(box: fields.box, status: fields.status)
    }
    static func preview(_ thread: AndroidMessageThread) -> String {
        let state = resolve(
            box: thread.fieldsV2?.box ?? thread.providerBox ?? .unknown, status: thread.fieldsV2?.status ?? .unknown)
        guard let label = state.label else { return thread.shownMessage }
        return label + " " + thread.shownMessage
    }
    static func resolve(message: AndroidTextMessage?) -> Self {
        guard let message else { return .unknown }
        if let fields = message.fieldsV2 { return resolve(fields) }
        guard message.participantsResolved == false else { return .unknown }
        return resolve(box: message.providerBox ?? .unknown, status: message.providerStatus ?? .unknown)
    }
    private static func resolve(box: V2MessageBox, status: V2MessageStatus) -> Self {
        if box == .failed || status == .failed { return .failed }
        if box == .draft { return .draft }
        if status == .partially_sent { return .partial }
        if box == .outbox || box == .queued || status == .pending || status == .sending { return .queued }
        if status == .delivered { return .delivered }
        if box == .sent || status == .sent { return .sent }
        if box == .inbox || status == .received { return .received }
        return .unknown
    }

    var label: String? {
        switch self {
        case .draft: L10n.render("폰 초안")
        case .queued: L10n.render("폰에서 전송 대기 중")
        case .failed: L10n.render("전송 실패")
        case .partial: L10n.render("일부만 전송됨")
        case .received, .sent, .delivered, .unknown: nil
        }
    }

    var symbol: String {
        switch self {
        case .draft: "square.and.pencil"
        case .queued: "clock"
        case .failed, .partial: "exclamationmark.circle"
        case .received, .sent, .delivered, .unknown: "message"
        }
    }

    var isUnsent: Bool { [.draft, .queued, .failed, .partial].contains(self) }
}

enum MessageBodyLimit {
    static let maximumUnits = 10_000
    static let counterThreshold = 9_000

    static func units(_ text: String) -> Int { text.utf16.count }
    static func showsCounter(units: Int) -> Bool { units > counterThreshold }
    static func exceeds(units: Int) -> Bool { units > maximumUnits }
    static func counter(units: Int) -> String { L10n.render("\(units.formatted()) / \(maximumUnits.formatted())") }
    static func accessibilityCounter(units: Int) -> String {
        L10n.render("글자 수 \(units.formatted()), 최대 \(maximumUnits.formatted())")
    }
}

enum MessageComposerNotice: Equatable {
    case draftsNotSaved, groupReply, participantsUnknown, latestConversationRequired, simUnavailable, bodyTooLong,
        outboxFull

    static func current(
        persistence: MessageSendDetail.Failure?, reply: MessageReplyAvailability, historySettled: Bool,
        bodyUnits: Int, sendFailure: MessageSendDetail.Failure?, simUnavailable: Bool = false,
        outgoingCount: Int = MessageRecordCleanupPreview.maximumRecords
    ) -> [Self] {
        var notices: [Self] = []
        if persistence != nil { notices.append(.draftsNotSaved) }
        switch reply {
        case .groupUnsupported: notices.append(.groupReply)
        case .participantsUnknown where historySettled: notices.append(.participantsUnknown)
        case .latestConversationRequired where historySettled: notices.append(.latestConversationRequired)
        case .latestConversationRequired: break
        case .participantsUnknown, .allowed: break
        }
        if simUnavailable { notices.append(.simUnavailable) }
        if MessageBodyLimit.exceeds(units: bodyUnits) { notices.append(.bodyTooLong) }
        if sendFailure == .space, outgoingCount >= MessageRecordCleanupPreview.maximumRecords {
            notices.append(.outboxFull)
        }
        return notices
    }

    static func simUnavailable(
        selection: String, subscriptions: [ProductSubscription], roster: MessageMetadataLoadState
    ) -> Bool {
        guard !selection.isEmpty, roster == .loaded else { return false }
        return !subscriptions.contains { String($0.id) == selection }
    }

    var text: String {
        switch self {
        case .draftsNotSaved: L10n.render("초안을 저장하지 못해 보내기를 멈췄어요.")
        case .groupReply: L10n.render("그룹 MMS 답장은 아직 지원하지 않아요. 폰에서 답장해 주세요.")
        case .participantsUnknown: L10n.render("참여자를 확인할 수 없어 답장할 수 없어요. 폰에서 답장해 주세요.")
        case .latestConversationRequired: L10n.render("최신 대화를 확인한 뒤 답장할 수 있어요.")
        case .simUnavailable: L10n.render("선택한 SIM을 사용할 수 없어요. 다른 회선을 선택해 주세요.")
        case .bodyTooLong: L10n.render("메시지가 너무 길어요. 10,000자 이하로 줄여 주세요.")
        case .outboxFull: L10n.render("전송 기록이 가득 차서 지금은 보낼 수 없어요.")
        }
    }

    var symbol: String {
        switch self {
        case .draftsNotSaved, .outboxFull: "exclamationmark.triangle"
        case .groupReply, .participantsUnknown: "person.2.slash"
        case .latestConversationRequired: "arrow.clockwise"
        case .simUnavailable: "simcard"
        case .bodyTooLong: "text.badge.xmark"
        }
    }

    var blocksSending: Bool { self == .simUnavailable || self == .bodyTooLong || self == .outboxFull }
}

enum MessageCarrierLimitStatus: Equatable {
    case notApplicable
    case checking
    case failed(MessageSendDetail.Failure)
    case unavailableForSIM
    case ready(V2MmsLimit)

    static func resolve(
        available: Bool, roster: MessageMetadataLoadState, limits: MessageMetadataLoadState,
        limit: V2MmsLimit?
    ) -> Self {
        guard available else { return .notApplicable }
        if case .failed(let reason) = limits { return .failed(reason) }
        if case .failed(let reason) = roster {
            if reason == .permission, limits == .loaded, let limit { return .ready(limit) }
            return .failed(reason)
        }
        guard limits == .loaded, roster != .loading else { return .checking }
        guard let limit else { return .unavailableForSIM }
        return .ready(limit)
    }

    var text: String? {
        switch self {
        case .notApplicable: nil
        case .checking: L10n.render("통신사 제한 확인 중")
        case .failed(.permission): L10n.render("폰에서 전화 상태 권한을 허용해야 SIM과 통신사 제한을 확인할 수 있어요.")
        case .failed: L10n.render("통신사 제한을 확인하지 못했어요.")
        case .ready(let limit) where limit.known: nil
        case .unavailableForSIM, .ready: L10n.render("통신사 한도를 알 수 없어 보낼 때 폰에서 크기를 확인해요.")
        }
    }

    var canRetry: Bool { if case .failed(let reason) = self { reason != .permission } else { false } }
    var isProblem: Bool {
        switch self {
        case .failed: true
        case .notApplicable, .checking, .unavailableForSIM, .ready: false
        }
    }
}

enum MessageCompletenessNotice: Equatable {
    case partial(canLoadAll: Bool)
    case failed
    case aged

    static func resolve(
        loadState: MessageLoadingState, complete: Bool, pagingAvailable: Bool, hasContent: Bool,
        capturedComplete: Bool = false, stale: Bool = false
    ) -> Self? {
        guard hasContent else { return nil }
        switch loadState {
        case .notRequested, .loading: return nil
        case .failed: return .failed
        case .loaded: return capturedComplete && stale ? .aged : complete ? nil : .partial(canLoadAll: pagingAvailable)
        }
    }

    func title(list: Bool) -> String {
        switch self {
        case .partial: list ? L10n.render("일부 대화만 표시 중") : L10n.render("일부 기록만 표시 중")
        case .failed: list ? L10n.render("문자 목록을 불러오지 못했어요") : L10n.render("기록을 불러오지 못했어요")
        case .aged: L10n.render("마지막으로 받은 내용")
        }
    }

    func hint(list: Bool) -> String? {
        guard self == .partial(canLoadAll: false) else { return nil }
        return list
            ? L10n.render("폰 앱을 업데이트하면 모든 대화를 볼 수 있어요.")
            : L10n.render("폰 앱을 업데이트하면 전체 기록을 볼 수 있어요.")
    }

    func actionTitle(list: Bool) -> String? {
        switch self {
        case .partial(canLoadAll: true): list ? L10n.render("모두 불러오기") : L10n.render("전체 기록 불러오기")
        case .partial(canLoadAll: false): nil
        case .failed: L10n.render("다시 시도")
        case .aged: L10n.render("새로고침")
        }
    }

    var symbol: String { self == .failed ? "exclamationmark.circle" : "info.circle" }

    static func listAccessibilityValue(loadState: MessageLoadingState, complete: Bool) -> String? {
        loadState == .loaded && complete ? L10n.render("전체 대화 목록을 불러왔어요.") : nil
    }
}

enum MessageUnreadPresentation: Equatable {
    case allRead, unread(Int), viewedOnMac(Int)

    static func resolve(phoneUnread: Int, viewedOnMac: Bool) -> Self {
        guard phoneUnread > 0 else { return .allRead }
        return viewedOnMac ? .viewedOnMac(phoneUnread) : .unread(phoneUnread)
    }

    var count: Int {
        switch self {
        case .allRead: 0
        case .unread(let count), .viewedOnMac(let count): count
        }
    }

    var isEmphasized: Bool { if case .unread = self { true } else { false } }

    var accessibilityLabel: String? {
        switch self {
        case .allRead: nil
        case .unread(let count): L10n.render("폰에서 읽지 않은 문자 \(count)개")
        case .viewedOnMac(let count): L10n.render("폰에서 읽지 않은 문자 \(count)개, Mac에서 확인함")
        }
    }
}

enum MessageRecordCleanupText {
    static let ageOptions = [7, 30, 90]

    static func summary(_ preview: MessageRecordCleanupPreview) -> String {
        preview.removable > 0
            ? L10n.render("지울 기록 \(preview.removable)개, 유지할 기록 \(preview.protected)개")
            : L10n.render("지금 지울 수 있는 기록이 없어요.")
    }

    static func question(_ preview: MessageRecordCleanupPreview) -> String {
        preview.selection == .resolvedOnly
            ? L10n.render("확인된 전송 기록 \(preview.resolved)개를 이 Mac에서 지울까요?")
            : L10n.render(
                "확인된 전송 기록 \(preview.resolved)개와 \(preview.unresolvedOlderThanDays)일이 지난 미확인 기록 \(preview.oldUnresolved)개를 이 Mac에서 지울까요?"
            )
    }

    static func consequence(_ preview: MessageRecordCleanupPreview) -> String {
        let base = L10n.render("폰 전송은 취소되지 않고, 지운 기록은 결과를 다시 확인할 수 없어요.")
        guard preview.protected > 0 else { return base }
        return base + " " + L10n.render("나머지 기록 \(preview.protected)개는 유지돼요.")
    }

    static func outcome(_ result: MessageRecordCleanupResult) -> (text: String, cleared: Bool) {
        switch result {
        case .cleared(_, let resolved, let oldUnresolved):
            (L10n.render("전송 기록 \(resolved + oldUnresolved)개를 이 Mac에서 지웠어요."), true)
        case .stalePreview: (L10n.render("그사이 기록이 바뀌어 지우지 않았어요. 바뀐 개수를 확인한 뒤 다시 지워 주세요."), false)
        case .storageFailure: (L10n.render("기록을 저장하지 못해 지우지 않았어요. 기록은 그대로 있어요."), false)
        case .deviceChanged: (L10n.render("연결된 폰이 바뀌어 지우지 않았어요."), false)
        case .busy: (L10n.render("다른 정리가 진행 중이에요. 잠시 뒤 다시 시도해 주세요."), false)
        case .ageTooShort(let days): (L10n.render("미확인 기록은 \(days)일이 지난 것만 지울 수 있어요."), false)
        case .ageTooLarge, .confirmationRequired: (L10n.render("기록을 지우지 못했어요."), false)
        }
    }
}

struct MessageUnseenBadge: Equatable {
    let count: Int
    let complete: Bool

    var text: String? { count > 0 ? String(count) + (complete ? "" : "+") : nil }

    var accessibilityValue: String {
        guard count > 0 else { return "" }
        return complete
            ? L10n.render("Mac에서 아직 확인하지 않은 대화 \(count)개")
            : L10n.render("Mac에서 아직 확인하지 않은 대화 \(count)개 이상")
    }

    var help: String? { complete ? nil : L10n.render("Mac 미확인 상태를 모두 확인할 수 없어요.") }
}

enum MessageContactsNotice: Equatable {
    case permission, updatePhone, failed

    static func resolve(
        loadState: CallListLoadState, contactsReady: Bool, callsAllowed: Bool,
        pagingAvailable: Bool, capabilitiesKnown: Bool, connected: Bool = true
    ) -> Self? {
        guard connected else { return nil }
        switch loadState {
        case .loading, .loaded: return nil
        case .failed: return .failed
        case .permissionRequired: return .permission
        case .notRequested:
            if !contactsReady { return .permission }
            if !callsAllowed, !pagingAvailable, capabilitiesKnown { return .updatePhone }
            return nil
        }
    }

    var text: String {
        switch self {
        case .permission: L10n.render("폰에서 연락처 권한을 허용하면 이름으로 찾을 수 있어요.")
        case .updatePhone: L10n.render("연락처에서 찾으려면 폰 앱을 업데이트해 주세요.")
        case .failed: L10n.render("연락처를 불러오지 못했어요")
        }
    }
}

enum MessageJournalRecoveryPresentation {
    static var text: String { L10n.render("문자 전송 기록을 읽을 수 없어 따로 보관하고 새로 시작했어요.") }
    static var detail: String { L10n.render("그동안의 임시 저장본과 전송 기록은 불러오지 못했어요.") }
    static var actionTitle: String { L10n.render("확인") }
    static func help(_ notice: MessageJournalRecoveryNotice) -> String {
        L10n.render(
            "보관한 파일: \(notice.preservedFileName), \(notice.recoveredAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.language.locale)))"
        )
    }
}

struct MessageInlineNotice: View {
    let symbol: String
    let text: String
    var detail: String?
    var tint: Color = .secondary
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: RelayMetrics.Spacing.m)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(RelayActionButtonStyle()).fixedSize()
            }
        }.font(.caption)
            .onChange(of: text, initial: true) { announceGuide(text) }
    }
}
