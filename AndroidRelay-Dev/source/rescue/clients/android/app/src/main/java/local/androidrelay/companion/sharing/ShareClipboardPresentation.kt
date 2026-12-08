package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText
import local.androidrelay.companion.clipboard.ShareClipboardCapture

internal object ShareClipboardPresentation {
    data class Message(val title: String, val body: String)

    fun sensitiveConfirmation() = Message(UiText.text("민감한 내용을 한 번만 보낼까요?"),
        UiText.text("연결된 Mac 클립보드에 한 번만 보내며 기록에는 저장하지 않아요."))

    fun sendOnceAction(): String = UiText.text("한 번만 보내기")

    fun result(result: ShareClipboardCapture.Result, kind: ShareClipboardCapture.Kind): Message = when (result) {
        is ShareClipboardCapture.Result.Offered -> Message(UiText.text("Mac으로 보낼 준비가 됐어요"),
            if (result.oneTimeSensitive) UiText.text("Mac의 확인을 기다리는 중이에요. 기록에는 저장하지 않아요.")
            else UiText.text("Mac이 10분 안에 가져가면 Mac 클립보드에 들어가요."))
        is ShareClipboardCapture.Result.Rejected -> Message(UiText.text("Mac으로 보내지 않았어요"), reason(result.reason, kind))
    }

    fun reason(reason: ShareClipboardCapture.Rejection, kind: ShareClipboardCapture.Kind): String = when (reason) {
        ShareClipboardCapture.Rejection.CONFIRMATION_REQUIRED -> UiText.text("민감한 내용은 확인한 뒤에만 보내요. 다시 공유해 주세요.")
        ShareClipboardCapture.Rejection.CAPABILITY_REQUIRED -> UiText.text("한 번만 보내려면 지원되는 Mac에 다시 연결해 주세요.")
        ShareClipboardCapture.Rejection.POLICY_DISABLED -> UiText.text("클립보드 공유가 꺼져 있거나 연결을 잠시 멈췄어요. 설정을 확인해 주세요.")
        ShareClipboardCapture.Rejection.INPUT_CHANGED -> UiText.text("공유한 내용이나 연결이 바뀌었어요. 다시 공유해 주세요.")
        ShareClipboardCapture.Rejection.ALREADY_OFFERED -> UiText.text("이미 보낼 준비를 한 내용이에요. 다시 보내려면 새로 공유해 주세요.")
        ShareClipboardCapture.Rejection.UNSUPPORTED -> UiText.text("이 내용은 Mac 클립보드로 보낼 수 없어요.")
        ShareClipboardCapture.Rejection.SIZE -> if (kind == ShareClipboardCapture.Kind.IMAGE)
            UiText.text("이미지가 너무 커요. 더 작은 이미지로 다시 시도해 주세요.")
            else UiText.text("텍스트가 너무 길어요. 긴 내용은 파일로 보내 주세요.")
        ShareClipboardCapture.Rejection.READ_FAILED -> UiText.text("공유한 내용을 읽지 못했어요. 다시 공유해 주세요.")
        ShareClipboardCapture.Rejection.INVALID_IMAGE -> UiText.text("이 이미지는 보낼 수 없어요. PNG, JPEG, WebP, GIF 이미지를 보내 주세요.")
        ShareClipboardCapture.Rejection.STORAGE_FAILED -> UiText.text("보낼 준비를 하지 못했어요. 휴대폰 저장 공간을 확인한 뒤 다시 시도해 주세요.")
    }
}
