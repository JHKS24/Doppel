import AndroidRelayCore
import Foundation

enum RecordedUnlockPresentation {
    static var windowLabels: [String: String] {
        var labels = [
            "unlockRecord": L10n.text("잠금 해제 입력 기록하기"),
            "unlockNormal": L10n.text("기본 잠금 화면"), "unlockPocket": L10n.text("오동작 방지 화면일 때"),
            "unlockConfirmTitle": L10n.render("잠금 해제 입력을 기록할까요?"),
            "unlockConfirmDetail": L10n.render("폰에 고른 잠금 화면을 띄운 뒤 이 창에서 잠금을 직접 풀어 주세요. 한 손가락 터치와 키보드 입력을 기록해요."),
            "unlockConfirmStart": L10n.render("기록 시작"), "unlockCancel": L10n.render("취소"),
            "unlockRecording": L10n.render("잠금 해제 입력 기록 중"), "unlockSteps": L10n.render("기록한 입력"),
            "unlockTimeLimit": timeLimit,
            "unlockStop": stop, "unlockDiscard": discard,
            "unlockSaved": saved, "unlockRecordFailed": L10n.render("잠금 해제 입력을 저장하지 못했어요. 다시 기록해 주세요."),
            "unlockFailed": L10n.render("잠금 해제 입력을 마치지 못했어요"),
            "unlockNeedsRerecord": needsRerecord,
            "unlockReplaying": L10n.render("잠금 해제 입력을 실행하는 중이에요. 창을 누르면 멈춰요."),
            "unlockReplayed": replayed,
        ]
        for reason in RecordedUnlockFailure.allCases { labels["unlockReason\(reason.rawValue)"] = message(reason) }
        return labels
    }

    static var timeLimit: String { L10n.render("잠금이 풀리거나 60초가 지나면 저장하고 멈춰요.") }
    static var stop: String { L10n.render("저장하고 멈추기") }
    static var discard: String { L10n.render("버리기") }
    static var saved: String { L10n.render("잠금 해제 입력을 저장했어요") }
    static var replayed: String { L10n.render("잠금을 해제했어요") }
    static var needsRerecord: String { L10n.render("저장한 입력을 이 화면 엔진에서 그대로 재생할 수 없어요. 다시 기록해 주세요.") }
    static var needsRerecordDetail: String { L10n.render("이전 기록은 지우지 않았어요. 새로 기록하면 바뀌어요.") }
    static var needsOpenScreen: String { L10n.render("폰 화면을 열면 그 창에서 기록할 수 있어요.") }
    static var pathTitle: String { L10n.render("기록할 화면") }

    static func pathTitle(_ path: MirrorLabUnlockPath) -> String {
        switch path {
        case .normal: L10n.text("기본 잠금 화면")
        case .accidentalTouchProtection: L10n.text("오동작 방지 화면일 때")
        }
    }

    static func status(_ activity: RecordedUnlockActivity) -> String? {
        switch activity {
        case .idle, .skipped: nil
        case .recording(let steps): L10n.render("폰 화면 창에서 기록 중이에요. 기록한 입력 \(steps)개")
        case .saved: saved
        case .failed(let failure): message(failure)
        case .needsRerecord: needsRerecord
        case .replaying: L10n.render("잠금 해제 입력을 실행하는 중이에요")
        case .replayed: replayed
        }
    }

    static func isProblem(_ activity: RecordedUnlockActivity) -> Bool {
        switch activity {
        case .failed, .needsRerecord: true
        default: false
        }
    }

    static func message(_ failure: RecordedUnlockFailure) -> String {
        switch failure {
        case .serverConflict: PhoneControlNeed.serverConflict.detail ?? PhoneControlNeed.serverConflict.reason
        case .unavailable: L10n.render("지금은 잠금 해제 입력을 쓸 수 없어요. 폰 화면을 연 뒤 다시 시도해 주세요.")
        case .geometryUnavailable: L10n.render("폰 화면 크기를 확인하지 못했어요. 폰 앱을 업데이트한 뒤 다시 시도해 주세요.")
        case .geometryChanged: L10n.render("기록할 때와 같은 방향과 화면 크기로 돌려 주세요.")
        case .inexactRecording: needsRerecord
        case .unsupportedInput: L10n.render("두 손가락 입력과 스크롤은 기록할 수 없어요. 한 손가락 터치와 키보드로 다시 기록해 주세요.")
        case .invalidRecording: L10n.render("터치와 키보드 입력을 끝까지 마친 뒤 다시 기록해 주세요")
        case .storage: L10n.text("저장된 잠금 해제 동작을 읽을 수 없어요")
        case .timeout: L10n.render("폰 화면 창의 응답이 늦어 멈췄어요. 다시 시도해 주세요.")
        case .disconnected: L10n.text("영상 연결이 끊겨 잠금 해제 동작을 멈췄어요")
        case .userInput: L10n.text("직접 입력하여 잠금 해제 동작을 멈췄어요")
        case .screenUnknown: L10n.render("잠금 화면 종류를 확인하지 못했어요. 폰 화면이 보이면 다시 시도해 주세요.")
        case .screenOff: L10n.render("폰 화면을 켠 뒤 다시 시도해 주세요.")
        case .alreadyUnlocked: L10n.render("이미 잠금이 풀려 있어요. 폰을 잠근 뒤 기록해 주세요.")
        case .screenChanged: L10n.render("폰이 고른 잠금 화면이 아니어서 멈췄어요. 폰 화면을 확인해 주세요.")
        case .verificationUnavailable: L10n.text("동작을 재생했지만 잠금 해제 여부를 확인할 수 없어요")
        case .stillLocked: L10n.text("동작을 재생했지만 폰이 아직 잠겨 있어요")
        case .cancelled: L10n.text("잠금 해제 동작을 취소했어요")
        }
    }
}
