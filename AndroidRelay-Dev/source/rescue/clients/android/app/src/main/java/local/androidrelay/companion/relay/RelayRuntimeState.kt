package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText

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
    fun authenticated(pairingID: String, at: Long) {
        val state = states[pairingID] ?: RelayConnectionState(RelayConnectionPhase.WAITING_FOR_MAC)
        transition(pairingID, state.copy(lastAuthenticatedAtMs = at))
    }
    fun status(pairingID: String): String = messages[pairingID] ?: UiText.text("연결 대기")
    fun transition(pairingID: String, value: RelayConnectionState, notify: (RelayConnectionState) -> Unit = {}) {
        val before = states.put(pairingID, value)
        if (pairingID == primaryPairing) transition(value) else if (before != value) local.androidrelay.companion.product.ProductSignals.localChanged()
        notify(value)
    }
    fun update(pairingID: String, connected: Boolean, message: String) {
        messages[pairingID] = message.take(120)
        if (pairingID == primaryPairing) update(connected, message)
    }
    fun selectPrimary(pairingID: String?) {
        primaryPairing = pairingID
        setConnection(pairingID?.let(states::get) ?: RelayConnectionState(if (pairingID == null) RelayConnectionPhase.UNCONFIGURED else RelayConnectionPhase.CONNECTING))
        update(connection.phase == RelayConnectionPhase.CONNECTED, pairingID?.let(messages::get) ?: UiText.text("연결 대기"))
    }

    @Volatile var connection = RelayConnectionState(RelayConnectionPhase.UNCONFIGURED)
        private set
    fun transition(value: RelayConnectionState, notify: (RelayConnectionState) -> Unit = {}) {
        setConnection(value)
        notify(value)
    }
    fun setConnection(value: RelayConnectionState) {
        val changed = connection != value
        val phaseChanged = connection.phase != value.phase
        connection = value
        isConnected = value.phase == RelayConnectionPhase.CONNECTED
        if (changed) local.androidrelay.companion.product.ProductSignals.localChanged()
        if (phaseChanged) local.androidrelay.companion.product.ProductSignals.changed()
    }
    @Volatile var isConnected: Boolean = false
        private set
    @Volatile var status: String = UiText.text("설정되지 않음")
        private set

    fun update(connected: Boolean, message: String) {
        val changed = isConnected != connected || status != message.take(120)
        isConnected = connected
        status = message.take(120)
        if (changed) local.androidrelay.companion.product.ProductSignals.changed()
    }
}
