package local.androidrelay.companion.relay

internal class RelayNetworkReachability {
    data class Evidence(val internet: Boolean = false, val validated: Boolean = false, val captive: Boolean = false) {
        val usable: Boolean get() = internet && validated && !captive
        val dialable: Boolean get() = internet && !captive
    }
    private val networks = mutableMapOf<Long, Evidence>()
    fun available(id: Long) { networks.putIfAbsent(id, Evidence()) }
    fun update(id: Long, evidence: Evidence): Boolean = networks.put(id, evidence) != evidence
    fun retain(ids: Set<Long>) { networks.keys.retainAll(ids) }
    fun lost(id: Long) { networks.remove(id) }
    fun usable(id: Long?): Boolean = networks[id]?.usable == true
    private fun dialable(id: Long?): Boolean = networks[id]?.dialable == true
    val hasSignal: Boolean get() = networks.isNotEmpty()
    fun select(cellular: Long?, default: Long?, cellularRetryAllowed: Boolean = true, authenticated: Long? = null): Long? =
        default?.takeIf(::usable) ?: cellular?.takeIf { cellularRetryAllowed && usable(it) }
            ?: authenticated?.takeIf { networks.containsKey(it) }
            ?: default?.takeIf(::dialable) ?: cellular?.takeIf { cellularRetryAllowed && dialable(it) }
    fun needsCellular(default: Long?): Boolean = !usable(default)
    fun shouldReconnect(ready: Boolean?, selectedNetwork: Long?, next: Long? = selectedNetwork): Boolean =
        ready != false || !dialable(selectedNetwork) || next != selectedNetwork && usable(next)
    fun fallbackDelay(bestPath: Boolean, remoteAnswered: Boolean = false, signalingPending: Boolean = false, retryPending: Boolean = false): Long? =
        if (hasSignal && !bestPath && !remoteAnswered && !signalingPending && !retryPending) 30_000 else null
}
