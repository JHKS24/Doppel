package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductSignals

enum class RelayConnectionPhase { UNCONFIGURED, CONNECTING, POLICY, WAITING_FOR_MAC, HANDSHAKING, CONNECTED, NETWORK_WAIT, BACKOFF, AUTHENTICATION_REQUIRED, STOPPED }
enum class RelayPresenceCapability { UNCONFIGURED, UNAVAILABLE, SUPPORTED;
    companion object {
        fun configured(relayProtocolVersion: Int?): RelayPresenceCapability = when (relayProtocolVersion) {
            null -> UNCONFIGURED
            2 -> SUPPORTED
            else -> UNAVAILABLE
        }
    }
}
data class RelayConnectionState(val phase: RelayConnectionPhase, val lastAuthenticatedAtMs: Long? = null,
    val retryAtElapsedMs: Long? = null, val reason: String? = null, val canRetirePairing: Boolean = false,
    val relayPresenceAvailable: Boolean = false,
    val configuredPresence: RelayPresenceCapability = RelayPresenceCapability.UNCONFIGURED)

object RelayRuntimeState {
    private val states = java.util.concurrent.ConcurrentHashMap<String, RelayConnectionState>()
    private val messages = java.util.concurrent.ConcurrentHashMap<String, String>()
    @Volatile private var primaryPairing: String? = null
    internal fun isPrimary(pairingID: String) = primaryPairing == pairingID
    fun connection(pairingID: String): RelayConnectionState? = states[pairingID]
    fun authenticated(pairingID: String, at: Long) = publish(pairingID) {
        val state = states[pairingID] ?: RelayConnectionState(RelayConnectionPhase.WAITING_FOR_MAC)
        setForMac(pairingID, state.copy(lastAuthenticatedAtMs = at))
    }
    fun status(pairingID: String): String = messages[pairingID] ?: UiText.text("연결 대기")
    fun transition(pairingID: String, value: RelayConnectionState, notify: (RelayConnectionState) -> Unit = {}) {
        publish(pairingID) { setForMac(pairingID, value) }
        notify(value)
    }
    private fun setForMac(pairingID: String, value: RelayConnectionState) {
        states[pairingID] = value
        if (pairingID == primaryPairing) setCurrent(value)
    }
    fun update(pairingID: String, connected: Boolean, message: String) = publish {
        val text = message.take(120)
        messages[pairingID] = text
        if (pairingID == primaryPairing) {
            isConnected = connected
            status = text
        }
    }
    fun selectPrimary(pairingID: String?) = publish {
        primaryPairing = pairingID
        setCurrent(pairingID?.let(states::get) ?: RelayConnectionState(if (pairingID == null) RelayConnectionPhase.UNCONFIGURED else RelayConnectionPhase.CONNECTING))
        status = pairingID?.let(messages::get) ?: UiText.text("연결 대기")
    }

    @Volatile var connection = RelayConnectionState(RelayConnectionPhase.UNCONFIGURED)
        private set
    fun transition(value: RelayConnectionState, notify: (RelayConnectionState) -> Unit = {}) {
        setConnection(value)
        notify(value)
    }
    fun setConnection(value: RelayConnectionState) = publish { setCurrent(value) }
    private fun setCurrent(value: RelayConnectionState) {
        connection = value
        isConnected = value.phase == RelayConnectionPhase.CONNECTED
    }
    @Volatile var isConnected: Boolean = false
        private set
    @Volatile var status: String = UiText.text("설정되지 않음")
        private set

    fun update(connected: Boolean, message: String) = publish {
        isConnected = connected
        status = message.take(120)
    }

    private inline fun publish(pairingID: String? = null, change: () -> Unit) {
        val localChanged: Boolean
        val statusChanged: Boolean
        synchronized(this) {
            val previous = connection
            val before = pairingID?.let(states::get)
            val connected = isConnected
            val text = status
            change()
            localChanged = previous != connection || (pairingID != null && before != states[pairingID])
            statusChanged = previous.phase != connection.phase || connected != isConnected || text != status
        }
        if (localChanged) ProductSignals.localChanged()
        if (statusChanged) ProductSignals.changed()
    }
}
