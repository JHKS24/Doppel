package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.maccontrol.MacFindLid
import local.androidrelay.companion.maccontrol.MacFindScene
import local.androidrelay.companion.product.MacFindPresentation

internal enum class V4MacFind {
    NONE, CALLING, RINGING, SHOWN, WAITING;

    companion object {
        private var last: Pair<String?, Boolean>? = null

        fun of(state: MacControlUiState): V4MacFind = when (state.findScene) {
            MacFindScene.CALLING -> CALLING
            MacFindScene.WAITING -> WAITING
            MacFindScene.RINGING -> if (state.findReport == null) SHOWN else RINGING
            MacFindScene.DISPLAYED -> SHOWN
            MacFindScene.NONE -> if (MacFindPresentation.canStop(state)) SHOWN else NONE
        }

        fun shut(mac: String?, lid: MacFindLid): Boolean {
            if (lid != MacFindLid.UNKNOWN) last = mac to (lid == MacFindLid.CLOSED)
            return last?.takeIf { it.first == mac }?.second == true
        }

        fun line(state: MacControlUiState, shut: Boolean): String? = when (of(state)) {
            NONE -> null
            CALLING -> UiText.text("Mac을 부르는 중")
            RINGING -> UiText.text(if (shut) "덮개가 닫힌 채 소리 나는 중" else "소리 나는 중")
            SHOWN -> if (state.findScene == MacFindScene.DISPLAYED) MacFindPresentation.subtitle(state)
                else state.findMessage.takeIf { state.findReport?.reason != null } ?: UiText.text("찾는 중")
            WAITING -> MacFindPresentation.subtitle(state)
        }

        fun title(state: MacControlUiState): String = UiText.text(when (of(state)) {
            NONE -> "Mac 찾기"
            CALLING, RINGING -> "소리 끄기"
            SHOWN, WAITING -> "그만두기"
        })
    }
}
