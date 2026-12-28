import AndroidRelayCore
import Foundation

enum ClipboardDeliveryPresentation {
    static func message(_ result: ClipboardDeliveryResult) -> String {
        switch result {
        case .applied: L10n.render("폰에 복사했어요")
        case .acceptedUnconfirmed: L10n.render("폰이 받았지만 복사됐는지는 확인하지 못했어요")
        case .superseded: L10n.render("폰에 새로 복사한 내용이 있을 수 있어 덮어쓰지 않았어요.")
        case .expired: L10n.render("대기 시간이 지나 보내지 않았어요")
        case .rejected(let reason): rejection(reason)
        case .failed(.local(let reason)): refusal(reason)
        case .failed(.transport): L10n.render("클립보드를 전송하지 못했어요. 연결과 공유 설정을 확인해 주세요.")
        case .updatePhone: L10n.render("폰 앱을 업데이트해 주세요")
        }
    }

    static func refusal(_ reason: ClipboardLocalRefusalReason) -> String {
        switch reason {
        case .directionDisabled: L10n.render("Mac → 폰 공유가 꺼져 있어요")
        case .disconnected: L10n.render("폰이 연결되면 보낼 수 있어요")
        case .phoneSharingDisabled: L10n.render("폰에서 클립보드 공유를 켜 주세요")
        case .changedDevice: L10n.render("폰이 바뀌어 보내지 않았어요")
        case .pasteboardChanged: L10n.render("보내는 사이 복사한 내용이 바뀌었어요")
        case .empty: L10n.render("먼저 텍스트나 이미지를 복사해 주세요")
        case .oversizedText: L10n.render("내용이 너무 커서 보내지 않았어요")
        case .oversizedImage: L10n.render("이미지가 너무 커서 보내지 않았어요")
        case .imageUnavailable: L10n.render("이미지를 읽지 못했어요")
        case .capture(let issue): issue.message
        case .busy: L10n.render("이전 이미지 전송이 끝난 뒤 다시 시도해 주세요")
        case .cancelled: ""
        }
    }

    static func rejection(_ reason: V2ErrorCode?) -> String {
        switch reason {
        case .permission?: L10n.render("폰에서 클립보드 접근을 허용해 주세요")
        case .size?: L10n.render("내용이 너무 커서 폰이 받지 않았어요")
        case .busy?: L10n.render("폰에 최근 복사한 이미지가 많아요. 잠시 후 다시 시도해 주세요.")
        case .space?, .storage?, .clipboard_storage_failed?: L10n.render("폰에 저장하지 못했어요. 폰 저장 공간을 확인해 주세요.")
        default: L10n.render("폰 클립보드에 적용됐는지 확인하지 못했어요")
        }
    }
    static func marksOnPhone(_ result: ClipboardDeliveryResult) -> Bool { result.confirmedApplied }
}

enum ClipboardImageReceivePresentation {
    static func notice(message: String, failure: ClipboardLocalRefusalReason?) -> String {
        guard let failure, message == ProductError.invalidFile.localizedDescription else { return message }
        switch failure {
        case .oversizedImage: return L10n.render("폰 이미지가 너무 커서 받지 않았어요")
        case .imageUnavailable: return L10n.render("폰 이미지를 열 수 없어 받지 않았어요")
        default: return message
        }
    }
}

enum ClipboardManualSendOutcome: Equatable, Sendable {
    case directionOff, disconnected, phoneSharingOff, empty
    case delivered(ClipboardDeliveryResult)

    var succeeded: Bool { self == .delivered(.applied) }
    var message: String {
        switch self {
        case .directionOff: L10n.render("Mac → 폰 공유가 꺼져 있어요")
        case .disconnected: L10n.render("폰이 연결되면 보낼 수 있어요")
        case .phoneSharingOff: L10n.render("폰에서 클립보드 공유를 켜 주세요")
        case .empty: L10n.render("먼저 텍스트나 이미지를 복사해 주세요")
        case .delivered(let result): ClipboardDeliveryPresentation.message(result)
        }
    }

    static func preflight(directionOn: Bool, connected: Bool, phoneSharingOn: Bool) -> Self? {
        if !directionOn { return .directionOff }
        if !connected { return .disconnected }
        if !phoneSharingOn { return .phoneSharingOff }
        return nil
    }
}

extension ClipboardCaptureIssue {
    fileprivate var message: String {
        switch self {
        case .accessDenied: L10n.render("macOS에서 이 앱의 클립보드 접근이 거부되어 있어요")
        case .permissionRequired: L10n.render("macOS 클립보드 접근 허용이 필요해요. 자동으로 반복 요청하지 않아요")
        case .unavailable: L10n.render("복사 내용을 읽지 못했어요. 빈 클립보드로 처리하지 않았어요")
        case .expired: L10n.render("읽기 대기 시간이 지나 이전 복사 내용은 보내지 않았어요")
        }
    }
}

enum ClipboardAutomaticDeliveryStatus {
    static func text(
        lastDelivery: ClipboardDeliveryResult?, pending: Bool, canDeliver: Bool, captureFailed: Bool,
        captureIssue: ClipboardCaptureIssue? = nil
    ) -> String? {
        if let captureIssue { return captureIssue.message }
        if captureFailed { return L10n.render("복사 내용을 읽지 못했어요") }
        if pending {
            if canDeliver, lastDelivery == .failed { return L10n.render("다시 전송 중") }
            return canDeliver ? L10n.render("최신 복사 내용을 보내는 중") : L10n.render("최신 복사 내용 전송 대기")
        }
        switch lastDelivery {
        case nil, .applied?, .failed(.transport)?, .failed(.local(.cancelled))?: return nil
        case let result?: return ClipboardDeliveryPresentation.message(result)
        }
    }
}

enum ClipboardWorkspaceStatus {
    static func line(
        notice: String, automatic: String?, connected: Bool, phoneSharingOn: Bool, busy: Bool,
        receiving: Bool = false, directionOff: String? = nil
    ) -> String {
        if !notice.isEmpty { return notice }
        if receiving { return L10n.render("폰 클립보드를 가져오는 중") }
        if connected && !phoneSharingOn { return L10n.render("폰에서 클립보드 공유를 켜 주세요") }
        if let automatic { return automatic }
        if !connected { return L10n.render("폰과 연결되어 있지 않아요") }
        if busy { return L10n.render("클립보드를 전송하는 중") }
        return directionOff ?? ""
    }

    static func directionOff(_ policy: ProductPolicy) -> String? {
        switch (policy.clipboardMacToPhone, policy.clipboardPhoneToMac) {
        case (true, true): nil
        case (false, true): L10n.render("Mac → 폰 공유가 꺼져 있어요")
        case (true, false): L10n.render("폰 → Mac 공유가 꺼져 있어요")
        case (false, false): L10n.render("클립보드 공유가 양쪽 모두 꺼져 있어요")
        }
    }
}

struct ClipboardHistoryLoadNotice: Equatable {
    let title: String
    let detail: String?

    static func notice(for state: ClipboardHistoryLoadState, operation: ClipboardHistoryOperationState = .idle) -> Self?
    {
        switch state {
        case .loading, .ready: nil
        case .locked:
            Self(
                title: L10n.render("기록 보호 키를 읽지 못해 기록을 열 수 없어요"),
                detail: L10n.render("기록 파일은 지우지 않고 그대로 두었어요."))
        case .partial(let unreadable):
            Self(
                title: L10n.render("기록 \(unreadable)개를 읽지 못했어요"),
                detail: (operation == .failed(.incompleteLoad)
                    ? nil : ClipboardHistoryOperationPresentation.message(operation))
                    ?? L10n.render("새로 복사한 내용이 기록에 남지 않아요. 관리에서 고정하지 않은 기록을 지우면 다시 남아요."))
        case .failed:
            Self(
                title: L10n.render("기록을 읽지 못했어요"),
                detail: L10n.render("기록 파일은 지우지 않고 그대로 두었어요."))
        }
    }
    static func offersRetry(_ state: ClipboardHistoryLoadState) -> Bool { notice(for: state) != nil }
}

enum ClipboardHistoryOperationPresentation {
    static func message(_ state: ClipboardHistoryOperationState) -> String? {
        guard case .failed(let failure) = state else { return nil }
        return message(failure)
    }
    static func message(_ failure: ClipboardHistoryFailure, pinnedCount: Int = 0) -> String {
        switch failure {
        case .keyUnavailable: L10n.render("기록 보호 키를 읽지 못해 저장하지 못했어요")
        case .read: L10n.render("기록을 읽지 못했어요")
        case .write: L10n.render("기록에 저장하지 못했어요")
        case .oversizedText: L10n.render("내용이 너무 커서 기록에 저장하지 않았어요")
        case .oversizedImage: L10n.render("이미지가 너무 커서 기록에 저장하지 않았어요")
        case .historyFull where pinnedCount >= ClipboardHistoryStore.maximumItems:
            L10n.render("고정한 기록이 가득 찼어요. 고정을 풀거나 기록을 지워 주세요.")
        case .historyFull: L10n.render("기록이 가득 찼어요. 기록을 정리하거나 기기별 기록 상한을 늘려 주세요.")
        case .incompleteLoad: L10n.render("기록을 모두 불러온 뒤 다시 시도해 주세요")
        case .invalidItem: L10n.render("이 항목은 기록에 저장하거나 바꿀 수 없어요")
        case .cleanupInProgress: L10n.render("기록을 정리하는 중이에요")
        }
    }
    static func isLimit(_ failure: ClipboardHistoryFailure) -> Bool {
        [.oversizedText, .oversizedImage, .historyFull].contains(failure)
    }
}

enum ClipboardRetentionChoices {
    static let presets = ClipboardTuning.retentionPresets
    static func normalized(_ value: Int) -> Int { ClipboardHistoryStore.boundedLimit(value) }
    static func parseCustom(_ text: String) -> Int? {
        guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            (1...ClipboardHistoryStore.maximumItems).contains(value)
        else { return nil }
        return value
    }
    static func choices(including current: Int) -> [Int] {
        let value = normalized(current)
        return presets.contains(value) ? presets : (presets + [value]).sorted()
    }
}

enum ClipboardEditorLimits {
    static func exceedsTransfer(_ text: String) -> Bool { text.utf8.count > SharingContract.maximumClipboardBytes }
    static func notice(for text: String) -> String? {
        if exceedsTransfer(text) { return L10n.render("폰으로 보내기에는 너무 커요. 내용을 줄여 주세요.") }
        if text.utf8.count > ClipboardHistoryStore.maximumTextBytes {
            return L10n.render("64KB를 넘는 내용은 기록에 저장하지 않아요")
        }
        return nil
    }
}

extension ClipboardDetection {
    var phoneLabel: RelayFeatureState {
        switch self {
        case .pairingRequired, .approvalRequired: .needed
        case .startFromMac, .preparing, .unchecked, .failed: .unchecked
        }
    }

    var summary: RelayFeatureState { self == .unchecked ? .unchecked : .partial }

    @MainActor var title: String {
        switch self {
        case .pairingRequired: L10n.render("폰 ADB 페어링 필요")
        case .approvalRequired: L10n.render("폰에서 승인이 필요해요")
        case .startFromMac, .preparing: L10n.render("폰 복사 감지 재연결 중")
        case .unchecked: L10n.render("폰 복사 감지 확인 대기")
        case .failed(let state): ClipboardCaptureStatePresentation.title(state)
        }
    }

    @MainActor var captureNotice: String? {
        if case .failed = self { return nil }
        return title
    }

    var guidance: String? {
        switch self {
        case .pairingRequired: L10n.render("폰 앱의 ‘ADB 페어링’에서 ‘페어링 코드로 기기 페어링’을 눌러 페어링해 주세요.")
        case .approvalRequired: L10n.render("폰이 이 Mac의 디버깅을 허용하지 않았어요")
        default: nil
        }
    }
}

@MainActor enum ClipboardCaptureStatePresentation {
    enum Tone: Equatable { case normal, privacy, problem, unknown }
    static func title(_ state: ProductClipboardCaptureState) -> String {
        switch state {
        case .healthy: L10n.render("감지 중")
        case .waiting: L10n.render("복사를 기다리는 중")
        case .sensitive: L10n.render("민감한 내용은 공유하지 않아요")
        case .disabled: L10n.render("폰에서 꺼져 있어요")
        case .captureFailed: L10n.render("폰에서 복사 내용을 읽지 못했어요")
        case .imageFailed: L10n.render("폰에서 이미지를 읽지 못했어요")
        case .publishFailed: L10n.render("폰에서 보낼 준비를 하지 못했어요")
        case .unknown: L10n.render("알 수 없는 상태")
        }
    }
    static func tone(_ state: ProductClipboardCaptureState) -> Tone {
        switch state {
        case .healthy, .waiting, .disabled: .normal
        case .sensitive: .privacy
        case .captureFailed, .imageFailed, .publishFailed: .problem
        case .unknown: .unknown
        }
    }
    static func lastSuccess(_ background: ProductClipboardBackground?, now: Date, calendar: Calendar = .current)
        -> String?
    {
        guard let milliseconds = background?.lastSuccessAtMilliseconds, milliseconds > 0 else { return nil }
        let last = min(Date(timeIntervalSince1970: Double(milliseconds) / 1_000), now)
        return calendar.isDate(last, inSameDayAs: now) ? RelayFormat.time(last) : RelayFormat.dayAndTime(last)
    }
    static func line(_ background: ProductClipboardBackground?, now: Date) -> String? {
        guard let state = background?.captureState else { return nil }
        var text = L10n.render("폰 복사 감지: \(title(state))")
        if let last = lastSuccess(background, now: now) { text += ", " + L10n.render("마지막 감지 \(last)") }
        return text
    }
}

enum ClipboardForegroundCapturePresentation {
    static func isEligible(
        localRoute: Bool, connected: Bool, clipboardAllowed: Bool, receiveEnabled: Bool,
        backgroundActive: Bool
    ) -> Bool {
        localRoute && connected && clipboardAllowed && receiveEnabled && !backgroundActive
    }
    static func isActive(_ state: ClipboardForegroundCaptureState) -> Bool {
        state == .openingPhone || state == .waitingForCopy
    }
    static func text(_ state: ClipboardForegroundCaptureState) -> String? {
        switch state {
        case .idle, .unavailable(.cancelled): nil
        case .openingPhone: L10n.render("폰 앱을 여는 중")
        case .waitingForCopy: L10n.render("새 복사 내용을 기다리는 중")
        case .offered: L10n.render("폰에 새 복사 내용이 준비됐어요")
        case .unavailable(.timeout): L10n.render("새 내용을 받지 못했어요")
        case .unavailable(.localConnectionRequired): L10n.render("USB나 같은 네트워크로 연결된 폰에서만 쓸 수 있어요")
        case .unavailable(.backgroundAvailable): L10n.render("폰이 이미 복사를 자동으로 감지하고 있어요")
        case .unavailable(.policyDisabled): L10n.render("폰에서 클립보드 공유를 켜 주세요")
        case .unavailable(.changedDevice): L10n.render("폰이 바뀌어 중단했어요")
        case .unavailable(.failed): L10n.render("폰 앱을 열지 못했어요")
        }
    }
}
