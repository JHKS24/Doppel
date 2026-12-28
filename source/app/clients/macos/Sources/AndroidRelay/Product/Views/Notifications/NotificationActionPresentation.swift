import AndroidRelayCore
import Foundation

enum NotificationRowOperation: Equatable { case dismiss, read, action, reply }

extension ProductCollections.NotificationActionOperation {
    var rowKind: NotificationRowOperation { action == "notificationAction" ? .action : .dismiss }
}

enum NotificationOperationNotice: Equatable {
    case checking
    case unconfirmed(NotificationRowOperation)
    case requested
    case actionRequested
    case delivered
    case lookupUnavailable
    case failed(NotificationRowOperation)
    case changed, notClearable
    case permission
    case locked
    case unavailable(NotificationRowOperation)
    case expired

    static func current(
        kind: NotificationRowOperation, operation: ProductCollections.NotificationActionOperation?,
        acknowledged: Bool, stillListed: Bool, checking: Bool
    ) -> Self? {
        if checking { return .checking }
        guard let operation else { return nil }
        if operation.buttonState == .expired { return .expired }
        if kind == .dismiss, !stillListed { return nil }
        switch operation.issue {
        case nil:
            return kind != .dismiss && operation.receiptResult == .confirmed ? .delivered : nil
        case .unknown?:
            if kind == .read && acknowledged { return .requested }
            if kind == .action && acknowledged { return .actionRequested }
            return .unconfirmed(kind)
        case .failed?, .storage?:
            if kind == .dismiss {
                if operation.receiptResult == .failed(.remote(.stale_action)) { return .changed }
                if operation.receiptResult == .failed(.remote(.unsupported_operation)) { return .notClearable }
            }
            return operation.receiptResult == .failed(.remote(.permission)) ? .permission : .failed(kind)
        case .locked?: return .locked
        case .unavailable?, .paused?: return .unavailable(kind)
        case .updatePhone?: return .lookupUnavailable
        }
    }

    static func canCheck(_ operation: ProductCollections.NotificationActionOperation?, receiptsAvailable: Bool) -> Bool
    {
        guard let operation, receiptsAvailable, operation.issue == .unknown,
            operation.transportRequestID != nil
        else { return false }
        return operation.receiptResult != .unavailable
    }

    var message: String {
        switch self {
        case .checking: L10n.render("결과를 확인하는 중이에요")
        case .unconfirmed(.dismiss): L10n.render("지웠는지 확인하지 못했어요")
        case .unconfirmed(.reply): NotificationReplyPresentation.status(.unknown)
        case .unconfirmed(.read), .unconfirmed(.action): L10n.render("이 동작의 결과를 확인하지 못했어요")
        case .requested: L10n.render("읽음 요청됨")
        case .actionRequested: L10n.render("폰에 요청했어요")
        case .delivered: L10n.render("폰 앱에 전달했어요")
        case .lookupUnavailable: L10n.render("이 폰에서는 결과를 확인할 수 없어요")
        case .changed: L10n.render("알림이 바뀌어 지우지 않았어요")
        case .notClearable: L10n.render("폰에서 지울 수 없는 알림이에요")
        case .failed(.dismiss): L10n.render("알림을 지우지 못했어요")
        case .failed(.reply): NotificationReplyPresentation.status(.failed)
        case .failed(.read), .failed(.action): L10n.render("이 동작을 실행하지 못했어요")
        case .permission: L10n.render("폰 권한을 확인해 주세요")
        case .locked: L10n.render("Mac 잠금을 해제한 뒤 다시 시도해 주세요")
        case .unavailable(.dismiss): L10n.render("지금은 폰에서 지울 수 없어요")
        case .unavailable(.reply): NotificationReplyPresentation.status(.queued)
        case .unavailable(.read), .unavailable(.action): L10n.render("지금은 폰에서 처리할 수 없어요")
        case .expired: L10n.render("응답 시간이 지났어요. 다시 눌러 주세요")
        }
    }

    var symbol: String {
        switch self {
        case .checking: "hourglass"
        case .requested, .actionRequested, .delivered: "checkmark.circle"
        case .lookupUnavailable: "info.circle"
        case .expired: "arrow.clockwise.circle"
        case .locked: "lock"
        case .unconfirmed: "questionmark.circle"
        case .changed, .notClearable, .failed, .permission, .unavailable: "exclamationmark.circle"
        }
    }

    static func latestButtonResponse(
        _ records: [NotificationButtonResponses.Record],
        notificationID: String
    ) -> NotificationButtonResponses.Record? {
        records.filter { $0.button.notificationID == notificationID }.max { $0.createdAt < $1.createdAt }
    }

    static func restored(_ latest: NotificationButtonResponses.Record?) -> Self? {
        latest?.state == .expired ? .expired : nil
    }

    func offersDismissRetry(_ kind: NotificationRowOperation?, dismissible: Bool, action: String? = nil) -> Bool {
        guard kind == .dismiss, action != "notificationClearAll", dismissible else { return false }
        switch self {
        case .unconfirmed, .failed, .unavailable, .lookupUnavailable: return true
        default: return false
        }
    }

    static func unresolved(
        _ operations: NotificationRowObservation.Operations,
        replies: [NotificationReplyOperation]
    ) -> ProductCollections.NotificationActionOperation? {
        operations.values.filter { operation in
            operation.issue == .unknown
                && ["notification", "notificationAction", "notificationClearAll"].contains(operation.action)
                && !replies.contains { $0.id == operation.key.requestID }
        }.min { $0.key.requestID < $1.key.requestID }
    }
}

enum NotificationRowsAccess: Equatable {
    case live, kept, hidden

    static func resolve(
        allowed: Bool, macPermits: Bool, phonePolicyOn: Bool?, connected: Bool, listener: NotificationListenerState?
    ) -> Self {
        if allowed { return .live }
        guard macPermits, phonePolicyOn != false else { return .hidden }
        switch listener {
        case .connected, .disconnected, .recovering, .readFailed: return .kept
        case .accessDenied, .disabled: return .hidden
        case nil: return connected ? .hidden : .kept
        }
    }
}

enum NotificationPhoneActions {
    static func allowed(notificationsAllowed: Bool, lock: RelayUserNotifications.PhoneActionLockState) -> Bool {
        notificationsAllowed && lock != .locked
    }
}

enum NotificationReplyPresentation {
    enum Recovery: Equatable { case send, check }

    static func needsAttention(_ state: NotificationReplyOperation.State) -> Bool { state != .submitted }

    static func status(_ state: NotificationReplyOperation.State) -> String {
        switch state {
        case .queued: L10n.render("아직 보내지 않았어요")
        case .submitting: L10n.render("보내는 중")
        case .submitted: L10n.render("폰 앱에 전달했어요")
        case .unknown: L10n.render("전송 여부를 확인할 수 없어요")
        case .failed: L10n.render("답장을 보내지 못했어요")
        }
    }

    static func recovery(_ state: NotificationReplyOperation.State) -> Recovery? {
        switch state {
        case .queued: .send
        case .unknown: .check
        case .submitting, .submitted, .failed: nil
        }
    }

    static func recoveryTitle(_ recovery: Recovery) -> String {
        recovery == .send ? L10n.render("보내기") : L10n.render("결과 확인")
    }

    static func keepsText(_ state: NotificationReplyOperation.State) -> Bool {
        state == .queued || state == .unknown || state == .failed
    }

    static let maximumBytes = 16_000
    static func tooLong(_ text: String) -> Bool { text.utf8.count > maximumBytes }

    static func canDiscard(_ state: NotificationReplyOperation.State) -> Bool { state != .submitting }

    static func savedNote(state: NotificationReplyOperation.State, sentBefore: Bool, locked: Bool, running: Bool)
        -> String?
    {
        guard state == .queued, !sentBefore, !running else { return nil }
        return locked
            ? L10n.render("답장을 보관했어요. Mac 잠금을 해제한 뒤 보내 주세요.")
            : L10n.render("답장을 보관했어요. 보내기를 눌러야 보내요.")
    }

    static func attention(_ operations: [NotificationReplyOperation]) -> [NotificationReplyOperation] {
        operations.filter { needsAttention($0.state) }.sorted { $0.createdAt > $1.createdAt }
    }

    static func journalFull(
        _ operations: [NotificationReplyOperation],
        limit: Int = NotificationReplyStore.maximumRecords
    ) -> Bool {
        operations.filter { $0.state == .queued || $0.state == .submitting || $0.state == .unknown }.count >= limit
    }

    static func retentionNote(_ operations: [NotificationReplyOperation]) -> String? {
        guard operations.contains(where: { $0.state == .failed }) else { return nil }
        let days = Int(NotificationReplyStore.terminalRetention / 86_400)
        return L10n.render("처리된 답장은 최대 \(days)일, \(NotificationReplyStore.maximumTerminalRecords)개까지 보관해요")
    }

    static func notSavedMessage(issue: ProductCollections.ActionIssue?, journalFull: Bool) -> String {
        switch issue {
        case .storage?:
            journalFull
                ? L10n.render("미확인 답장을 정리한 뒤 다시 시도해 주세요")
                : L10n.render("답장 보관함을 읽거나 저장하지 못했어요. 저장 공간을 확인한 뒤 다시 시도해 주세요.")
        case .locked?: L10n.render("Mac 잠금을 해제한 뒤 다시 시도해 주세요")
        case .unavailable?, .paused?: L10n.render("지금은 폰에서 처리할 수 없어요")
        default: status(.failed)
        }
    }
}

enum NotificationDetailImageState: Equatable {
    case none, shown, failed, restricted, loading

    static func resolve(status: V2ImageStatus?, hasBytes: Bool, decoded: Bool) -> Self {
        switch status {
        case .restricted?: .restricted
        case .absent?: .none
        case .failed?: .failed
        case .loading?: .loading
        case .available?: decoded ? .shown : .failed
        case nil: decoded ? .shown : hasBytes ? .failed : .none
        }
    }

    var message: String? {
        switch self {
        case .none, .shown: nil
        case .failed: L10n.render("이미지를 불러오지 못했어요")
        case .restricted: L10n.render("폰의 개인정보 설정으로 이미지가 숨겨졌어요")
        case .loading: L10n.render("이미지를 아직 받지 못했어요")
        }
    }

    var canRetry: Bool { self == .failed || self == .loading }
}

enum NotificationPreviewChoice {
    static var help: String {
        L10n.render("민감한 내용 숨기기를 선택하면 인증번호 등 폰에서 공개로 표시하지 않은 알림 내용을 가립니다.")
    }
    static let all: [NotificationPreviewPolicy] = [.phoneDefault, .showContent, .hideContent]

    static func title(_ policy: NotificationPreviewPolicy) -> String {
        switch policy {
        case .phoneDefault: L10n.render("민감한 내용 숨기기")
        case .showContent: L10n.render("받은 내용 표시")
        case .hideContent: L10n.render("모든 내용 숨기기")
        }
    }

    static func showsFullContent(_ fields: V2NotificationFields?, policy: NotificationPreviewPolicy) -> Bool {
        policy.permitsFullContent(visibility: fields?.visibility)
    }
}

enum NotificationContentPrivacy: Equatable {
    case shown, hidden, unknownVisibility

    static func resolve(permitsDetail: Bool, policy: NotificationPreviewPolicy, hasPrivacyMetadata: Bool) -> Self {
        if permitsDetail { return .shown }
        return policy == .phoneDefault && !hasPrivacyMetadata ? .unknownVisibility : .hidden
    }

    var permitsDetail: Bool { self == .shown }

    var message: String? {
        switch self {
        case .shown: nil
        case .hidden: L10n.render("내용이 숨겨져 있어요")
        case .unknownVisibility: L10n.render("폰의 미리보기 설정을 확인할 수 없어 내용을 숨겼어요.")
        }
    }
}

enum NotificationListNotice: Equatable {
    case limitedInventory
    case actionsWhileLocked
    case replyStorage

    static func current(
        complete: Bool, hasRows: Bool, stale: Bool, refreshFailed: Bool,
        unlockRequired: Bool, latestIssue: ProductCollections.ActionIssue?,
        operationIssues: [ProductCollections.ActionIssue?]
    ) -> [Self] {
        var notices: [Self] = []
        if !complete, hasRows, !stale, !refreshFailed { notices.append(.limitedInventory) }
        if unlockRequired { notices.append(.actionsWhileLocked) }
        if latestIssue == .storage, !operationIssues.contains(.storage) { notices.append(.replyStorage) }
        return notices
    }

    var message: String {
        switch self {
        case .limitedInventory: L10n.render("전체 목록을 확인하려면 폰 앱을 업데이트해 주세요")
        case .actionsWhileLocked: L10n.render("Mac이 잠겨 있는 동안 누른 알림 동작은 실행하지 않았어요. 잠금을 해제한 뒤 다시 시도해 주세요.")
        case .replyStorage: L10n.render("답장 보관함을 읽거나 저장하지 못했어요. 저장 공간을 확인한 뒤 다시 시도해 주세요.")
        }
    }

    var symbol: String {
        switch self {
        case .limitedInventory: "arrow.down.circle"
        case .actionsWhileLocked: "lock"
        case .replyStorage: "externaldrive.badge.exclamationmark"
        }
    }
}
