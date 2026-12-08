package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.RelayConnectionPhase
import local.androidrelay.companion.relay.RelayConnectionState

object RelayConnectionPresentation {
    fun pill(state: RelayConnectionState): String = when (state.phase) {
        RelayConnectionPhase.CONNECTED -> UiText.text("●  연결됨")
        RelayConnectionPhase.WAITING_FOR_MAC -> UiText.text("●  Mac 기다리는 중")
        RelayConnectionPhase.AUTHENTICATION_REQUIRED -> UiText.text("●  다시 연결 필요")
        else -> UiText.text("●  연결 대기")
    }

    fun detail(state: RelayConnectionState, nowWallMs: Long, nowElapsedMs: Long): String = when (state.phase) {
        RelayConnectionPhase.CONNECTED -> UiText.text("Mac과 연결됨")
        RelayConnectionPhase.WAITING_FOR_MAC -> state.lastAuthenticatedAtMs?.let {
            UiText.format("Mac을 기다리는 중이에요. 마지막 연결 {0}", ago(nowWallMs - it))
        } ?: UiText.text("Mac을 기다리는 중이에요")
        RelayConnectionPhase.BACKOFF -> withLastSeen(state.retryAtElapsedMs?.let {
            val minutes = ((it - nowElapsedMs + 59_999) / 60_000).coerceAtLeast(0)
            if (minutes == 0L) UiText.text("곧 다시 연결해요") else UiText.format("{0}분 뒤 다시 연결해요", minutes)
        } ?: UiText.text("잠시 뒤 다시 연결해요"), state, nowWallMs)
        RelayConnectionPhase.NETWORK_WAIT -> withLastSeen(if (state.reason == "network_unvalidated")
            UiText.text("신호는 있지만 인터넷 연결 안 됨") else UiText.text("인터넷 연결을 기다리는 중이에요"), state, nowWallMs)
        RelayConnectionPhase.AUTHENTICATION_REQUIRED ->
            withLastSeen(UiText.text("Mac에서 이 휴대폰을 다시 연결해 주세요"), state, nowWallMs)
        RelayConnectionPhase.CONNECTING, RelayConnectionPhase.POLICY, RelayConnectionPhase.HANDSHAKING ->
            UiText.text("연결하는 중이에요")
        RelayConnectionPhase.STOPPED -> UiText.text("연결을 멈췄어요")
        RelayConnectionPhase.UNCONFIGURED -> UiText.text("Mac에서 먼저 페어링해 주세요")
    }

    private fun withLastSeen(text: String, state: RelayConnectionState, nowWallMs: Long): String =
        state.lastAuthenticatedAtMs?.let { UiText.format("{0}. 마지막 연결 {1}", text, ago(nowWallMs - it)) } ?: text

    fun offersRetry(state: RelayConnectionState): Boolean = state.phase == RelayConnectionPhase.WAITING_FOR_MAC ||
        state.phase == RelayConnectionPhase.BACKOFF || state.phase == RelayConnectionPhase.NETWORK_WAIT

    fun offersPairingCleanup(state: RelayConnectionState): Boolean = state.canRetirePairing && state.phase in setOf(
        RelayConnectionPhase.WAITING_FOR_MAC, RelayConnectionPhase.BACKOFF, RelayConnectionPhase.NETWORK_WAIT,
        RelayConnectionPhase.AUTHENTICATION_REQUIRED, RelayConnectionPhase.STOPPED)

    fun pairingCleanupDetail(state: RelayConnectionState, nowWallMs: Long): String {
        val last = state.lastAuthenticatedAtMs
        return if (last != null && nowWallMs - last >= STALE_PAIRING_MS)
            UiText.text("오래 연결되지 않은 Mac이에요. 지우면 이 휴대폰이 다시 연결을 시도하지 않아요")
        else UiText.text("지우면 이 휴대폰이 이 Mac에 다시 연결을 시도하지 않아요")
    }

    const val STALE_PAIRING_MS = 24L * 60 * 60 * 1000

    fun cleanupResult(result: ProductSettings.PairingCleanupResult): String = when (result) {
        ProductSettings.PairingCleanupResult.REMOVED -> UiText.text("이 Mac의 연결 정보를 지웠어요")
        ProductSettings.PairingCleanupResult.STORAGE_UNAVAILABLE -> UiText.text("연결 정보를 읽지 못해 지우지 못했어요")
        ProductSettings.PairingCleanupResult.STORAGE_WRITE_FAILED -> UiText.text("연결 정보를 지우지 못했어요. 다시 시도해 주세요")
    }

    private fun ago(elapsedMs: Long): String {
        val minutes = (elapsedMs.coerceAtLeast(0) / 60_000)
        return when {
            minutes < 1 -> UiText.text("방금 전")
            minutes < 60 -> UiText.format("{0}분 전", minutes)
            minutes < 60 * 24 -> UiText.format("{0}시간 전", minutes / 60)
            else -> UiText.format("{0}일 전", minutes / (60 * 24))
        }
    }
}
