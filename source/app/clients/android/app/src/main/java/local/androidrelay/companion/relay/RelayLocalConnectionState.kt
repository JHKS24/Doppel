package local.androidrelay.companion.relay

import android.content.Context
import local.androidrelay.companion.UiText

internal object RelayLocalConnectionState {
    fun forNotification(connection: RelayConnectionState, path: PathManager.Kind?): RelayConnectionState =
        if (path != null) connection.copy(phase = RelayConnectionPhase.CONNECTED) else connection
    fun phase(connected: Boolean, path: PathManager.Kind?): RelayConnectionPhase = when {
        !connected -> RelayConnectionPhase.STOPPED
        path in setOf(PathManager.Kind.USB, PathManager.Kind.LAN, PathManager.Kind.WIRELESS_ADB) -> RelayConnectionPhase.CONNECTED
        else -> RelayConnectionPhase.WAITING_FOR_MAC
    }
    fun sync(context: Context, configurations: List<RelayConfiguration>, connected: Boolean) {
        RelayRuntimeState.selectPrimary(RelayConfigurationStore.primaryPairingID(context))
        configurations.filter { it.localOnly }.forEach { config ->
            val path = RelayPhoneSessions.current(config.pairingID)?.paths?.kind
            val phase = phase(connected, path)
            RelayRuntimeState.transition(config.pairingID, RelayConnectionState(phase,
                RelayAuthenticatedPeerHistory.latest(context, config.pairingID), canRetirePairing = true))
            RelayRuntimeState.update(config.pairingID, phase == RelayConnectionPhase.CONNECTED, when (phase) {
                RelayConnectionPhase.CONNECTED -> if (path == PathManager.Kind.USB) "USB" else UiText.text("같은 Wi-Fi")
                RelayConnectionPhase.STOPPED -> UiText.text("연결을 잠시 멈췄어요")
                else -> if (local.androidrelay.companion.bridge.NativeLANRuntime.hasLocalSignal)
                    UiText.text("이 Wi-Fi에서 Mac을 찾지 못했어요") else UiText.text("Mac 연결 대기 중")
            })
        }
    }
}
