package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.clipboard.ClipboardCaptureHealth
import local.androidrelay.companion.clipboard.ClipboardOneTimeRejection
import local.androidrelay.companion.clipboard.ClipboardOneTimeState

internal object ClipboardOneTimePresentation {
    const val CAPABILITY_REQUIRED_KEY = "민감한 내용을 보내려면 Mac 앱을 업데이트하고 {0} Direct로 연결해 주세요."
    fun rejection(reason: ClipboardOneTimeRejection): String = when (reason) {
        ClipboardOneTimeRejection.EMPTY -> UiText.text("이미지나 텍스트를 복사한 뒤 다시 보내 주세요.")
        ClipboardOneTimeRejection.UNSUPPORTED -> UiText.text("이 형식은 보낼 수 없어요. 텍스트나 이미지를 복사해 주세요.")
        ClipboardOneTimeRejection.CAPABILITY_REQUIRED ->
            UiText.format(CAPABILITY_REQUIRED_KEY, ProductName.app)
        ClipboardOneTimeRejection.POLICY_DISABLED -> UiText.text("클립보드 공유가 꺼져 있거나 연결을 잠시 멈췄어요.")
        ClipboardOneTimeRejection.CLIPBOARD_CHANGED -> UiText.text("보내는 사이에 복사한 내용이 바뀌었어요. 다시 보내 주세요.")
        ClipboardOneTimeRejection.READ_FAILED -> UiText.text("복사한 내용을 읽지 못했어요.")
        ClipboardOneTimeRejection.SIZE -> UiText.text("너무 커서 보낼 수 없어요.")
        ClipboardOneTimeRejection.INVALID_IMAGE -> UiText.text("이미지를 읽지 못했어요.")
    }

    fun state(state: ClipboardOneTimeState): String? = when (state) {
        ClipboardOneTimeState.IDLE -> null
        ClipboardOneTimeState.OFFERED -> UiText.text("Mac이 받을 때까지 기다리고 있어요. 10분 뒤 지워져요.")
        ClipboardOneTimeState.APPLIED -> UiText.text("Mac에 복사했어요.")
        ClipboardOneTimeState.ACCEPTED_UNCONFIRMED -> UiText.text("Mac이 받았지만 복사됐는지는 확인하지 못했어요.")
        ClipboardOneTimeState.SUPERSEDED -> UiText.text("새로 복사한 내용이 있어서 Mac에 적용하지 않았어요.")
        ClipboardOneTimeState.EXPIRED -> UiText.text("10분이 지나 보내지 않고 지웠어요.")
        ClipboardOneTimeState.CANCELLED -> UiText.text("보내지 않고 지웠어요.")
    }

    fun pending(state: ClipboardOneTimeState): Boolean = state == ClipboardOneTimeState.OFFERED

    fun finished(previous: ClipboardOneTimeState?, current: ClipboardOneTimeState): String? =
        if (previous == ClipboardOneTimeState.OFFERED && current != ClipboardOneTimeState.OFFERED) state(current) else null
}

internal object ClipboardHealthPresentation {
    fun title(state: ClipboardCaptureHealth.State): String = when (state) {
        ClipboardCaptureHealth.State.WAITING -> UiText.text("복사를 기다리는 중")
        ClipboardCaptureHealth.State.HEALTHY -> UiText.text("감지 중")
        ClipboardCaptureHealth.State.SENSITIVE -> UiText.text("민감한 내용은 공유하지 않아요")
        ClipboardCaptureHealth.State.CAPTURE_FAILED -> UiText.text("복사한 내용을 읽지 못했어요")
        ClipboardCaptureHealth.State.IMAGE_FAILED -> UiText.text("복사한 이미지를 읽지 못했어요")
        ClipboardCaptureHealth.State.PUBLISH_FAILED -> UiText.text("Mac으로 보낼 준비를 하지 못했어요")
        ClipboardCaptureHealth.State.DISABLED -> UiText.text("꺼짐")
    }

    fun status(state: ClipboardCaptureHealth.State): ProductState? = when (state) {
        ClipboardCaptureHealth.State.WAITING -> null
        ClipboardCaptureHealth.State.DISABLED -> ProductState.OFF
        ClipboardCaptureHealth.State.CAPTURE_FAILED -> ProductState.REQUIRED
        else -> ProductState.ON
    }

    fun needsAccess(state: ClipboardCaptureHealth.State): Boolean = status(state) == ProductState.REQUIRED

    fun line(state: ClipboardCaptureHealth.State, lastSuccessAt: Long, now: Long): String {
        if (state == ClipboardCaptureHealth.State.WAITING && lastSuccessAt <= 0) return UiText.text("아직 감지한 복사가 없어요")
        val text = title(state)
        return if (lastSuccessAt > 0) UiText.format("{0}, 마지막 감지 {1}", text, ago(now - lastSuccessAt)) else text
    }

    private fun ago(elapsedMs: Long): String {
        val minutes = elapsedMs.coerceAtLeast(0) / 60_000
        return when {
            minutes < 1 -> UiText.text("방금 전")
            minutes < 60 -> UiText.format("{0}분 전", minutes)
            minutes < 60 * 24 -> UiText.format("{0}시간 전", minutes / 60)
            else -> UiText.format("{0}일 전", minutes / (60 * 24))
        }
    }
}
