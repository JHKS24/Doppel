package local.androidrelay.companion.product

import android.content.Context
import local.androidrelay.companion.relay.RelayConfiguration
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayRuntimeState
import local.androidrelay.companion.relay.RelayConnectionPhase
import org.json.JSONObject

internal object ProductInternetRelay {
    fun recipient(context: Context, pairingID: String, expected: RelayConfiguration? = null): JSONObject {
        var enabled = false
        return try {
            val settings = ProductSettings(context)
            enabled = settings.mobileDataEnabled
            val configuration = synchronized(RelayConfigurationStore) {
                RelayConfigurationStore.loadPairing(context, pairingID).takeIf { RelayConfigurationStore.readFailure == null }
            }
            val matches = expected == null || configuration?.let {
                it.pairingID == expected.pairingID && it.encryptionKey == expected.encryptionKey &&
                    it.authorizationToken == expected.authorizationToken && it.channelID == expected.channelID &&
                    it.serverURL == expected.serverURL && it.localOnly == expected.localOnly
            } == true
            recipientStatus(enabled, settings.connected, configuration.takeIf { matches },
                RelayRuntimeState.connection(pairingID)?.phase)
        } catch (_: Exception) { recipientStatus(enabled, true, null, null) }
    }

    internal fun recipientStatus(enabled: Boolean, permitted: Boolean, configuration: RelayConfiguration?,
        phase: RelayConnectionPhase?): JSONObject = when {
        configuration == null -> JSONObject().put("enabled", enabled).put("configured", JSONObject.NULL).put("state", "unknown")
        configuration.localOnly -> status(enabled, false, permitted, RelayConnectionPhase.STOPPED)
        phase == null -> JSONObject().put("enabled", enabled).put("configured", true).put("state", "unknown")
        else -> status(enabled, true, permitted, phase)
    }

    fun status(enabled: Boolean, configured: Boolean?, connectionPermitted: Boolean,
        phase: RelayConnectionPhase): JSONObject = JSONObject()
        .put("enabled", enabled)
        .put("configured", configured ?: JSONObject.NULL)
        .put("state", when {
            !enabled -> "disabled"
            configured == null -> "unknown"
            !configured -> "unconfigured"
            !connectionPermitted -> "paused"
            else -> when (phase) {
                RelayConnectionPhase.UNCONFIGURED, RelayConnectionPhase.STOPPED,
                RelayConnectionPhase.NETWORK_WAIT -> "offline"
                RelayConnectionPhase.CONNECTING -> "connecting"
                RelayConnectionPhase.POLICY, RelayConnectionPhase.HANDSHAKING -> "negotiating"
                RelayConnectionPhase.WAITING_FOR_MAC -> "waiting"
                RelayConnectionPhase.CONNECTED -> "connected"
                RelayConnectionPhase.BACKOFF -> "retrying"
                RelayConnectionPhase.AUTHENTICATION_REQUIRED -> "authenticationRequired"
            }
        })
}
