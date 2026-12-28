package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.maccontrol.MacFindScene
import local.androidrelay.companion.maccontrol.MacFindLid

internal object MacLockPresentation {
    fun locked(): String = UiText.text("Mac을 잠갔어요")

    fun ready(state: MacControlUiState): Boolean =
        MacControlAction.LOCK !in state.busy && (!state.connected || state.supported && state.lockSupported != false)

    fun waiting(state: MacControlUiState): String? = UiText.text("Mac이 답하면 바로 잠가요")
        .takeIf { MacControlAction.LOCK in state.busy && (!state.connected || state.lockSupported == null) }

    fun subtitle(state: MacControlUiState): String = when {
        MacControlAction.LOCK in state.busy -> waiting(state) ?: UiText.text("잠그는 중")
        !state.connected -> UiText.text("Mac 연결 필요")
        !state.supported || state.lockSupported == false -> UiText.text("지원 안 됨")
        else -> UiText.text("Mac 화면을 잠가요")
    }
}

internal object MacFindPresentation {
    fun canStop(state: MacControlUiState) = state.findScene != MacFindScene.NONE ||
        state.findMacActive || state.findReport?.shownToken != null

    fun ready(state: MacControlUiState): Boolean = when {
        canStop(state) -> true
        state.findMacEnabled == false || state.findMacSupported == false -> false
        !state.connected -> state.findPairingID != null || state.pairingID != null
        else -> state.supported && state.findMacSupported == true && state.findMacEnabled != false
    }

    fun title(state: MacControlUiState): String = when {
        state.findScene == MacFindScene.WAITING || state.findScene == MacFindScene.DISPLAYED -> UiText.text("그만두기")
        canStop(state) -> UiText.text("소리 끄기")
        else -> UiText.text("Mac 찾기")
    }

    private fun waiting(state: MacControlUiState) = UiText.text(
        if (state.findReport?.soundEnabled == true) "Mac이 깨어나면 바로 울려요" else "Mac 기다리는 중")

    fun subtitle(state: MacControlUiState): String = when {
        state.findScene == MacFindScene.CALLING -> UiText.text("부르는 중")
        state.findScene == MacFindScene.WAITING -> waiting(state)
        state.findScene == MacFindScene.DISPLAYED -> if (state.findReport == null) UiText.text("Mac에 알림을 보냈어요")
            else state.findMessage ?: UiText.text("Mac 화면에만 표시돼요")
        state.findScene == MacFindScene.RINGING && state.findLid == MacFindLid.CLOSED -> UiText.text("덮개가 닫힌 채 소리 나는 중")
        state.findScene == MacFindScene.RINGING -> UiText.text("소리 나는 중")
        state.findMacEnabled == false -> UiText.text("Mac에서 찾기 꺼짐")
        state.findMacSupported == false -> UiText.text("이 Mac은 지원하지 않아요")
        state.findMessage != null -> state.findMessage
        !state.connected -> if (ready(state)) waiting(state) else UiText.text("Mac 연결 필요")
        !state.supported -> UiText.text("지원 안 됨")
        state.findMacSupported == null ->
            if (state.lockSupported != null) UiText.text("이 Mac 앱을 업데이트하면 쓸 수 있어요") else UiText.text("확인 중")
        state.findReport == null -> UiText.text("Mac 알림 설정에 따라 한 번 알려요.")
        !state.findReport.soundEnabled -> UiText.text("Mac 화면에만 표시돼요")
        else -> UiText.text("Mac에서 소리를 울려요")
    }
}

internal object MacControlErrorWords {
    fun short(error: MacControlRemoteError): String = when (error) {
        MacControlRemoteError.NO_INTERNAL_DISPLAY -> UiText.text("내장 화면 없음")
        MacControlRemoteError.NO_AUDIO_DEVICE -> UiText.text("출력 장치 없음")
        MacControlRemoteError.PERMISSION_DENIED -> UiText.text("Mac에서 거절됨")
        MacControlRemoteError.UNSUPPORTED -> UiText.text("지원 안 됨")
        else -> UiText.text("사용할 수 없음")
    }
}
