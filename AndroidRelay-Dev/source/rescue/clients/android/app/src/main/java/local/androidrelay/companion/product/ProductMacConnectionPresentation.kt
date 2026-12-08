package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.RelayConnectionState
import local.androidrelay.companion.relay.RelayConnectionPhase

internal object ProductMacConnectionPresentation {
    fun status(enabled: Boolean, connectionPermitted: Boolean, internetEnabled: Boolean,
        observed: RelayConnectionState?, nowWallMs: Long, nowElapsedMs: Long,
        localOnly: Boolean = false, authenticatedPath: Boolean = false, phoneHold: String? = null): String = when {
        !enabled -> UiText.text("이 Mac 연결 꺼짐")
        !connectionPermitted -> phoneHold ?: UiText.text("연결을 일시 중지했어요")
        authenticatedPath -> RelayConnectionPresentation.detail(RelayConnectionState(RelayConnectionPhase.CONNECTED), nowWallMs, nowElapsedMs)
        localOnly -> UiText.text("USB 또는 같은 Wi-Fi에서 Mac 연결을 기다려요")
        observed != null -> RelayConnectionPresentation.detail(observed, nowWallMs, nowElapsedMs)
        !internetEnabled -> UiText.text("인터넷 연결 기능이 꺼져 있어요")
        else -> UiText.text("Mac 연결 확인 대기 중")
    }

    fun phoneHold(connectionEnabled: Boolean, pausedUntilMs: Long, offUntilMs: Long, nowWallMs: Long, offText: String = ""): String? {
        val state = ProductConnectionActions.state(connectionEnabled, pausedUntilMs, nowWallMs, linked = true, offUntilMs = offUntilMs)
        return if (state == ProductConnectionActions.State.CONNECTED) null
        else ProductConnectionActions.stateText(state, ProductConnectionActions.minutesLeft(pausedUntilMs, nowWallMs), offText)
    }

    fun phoneHold(context: android.content.Context, settings: ProductSettings, nowWallMs: Long = System.currentTimeMillis()): String? =
        phoneHold(settings.connectionEnabled, settings.pausedUntil, settings.offUntil, nowWallMs,
            if (nowWallMs < settings.offUntil) PhoneOff.noticeText(context, settings.offUntil) else "")

    fun validName(name: String): Boolean = name.isNotBlank() && name.length <= 80 && name.none { it.isISOControl() }
}
