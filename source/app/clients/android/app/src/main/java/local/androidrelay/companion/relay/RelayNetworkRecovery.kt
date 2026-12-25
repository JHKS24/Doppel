package local.androidrelay.companion.relay

import java.net.Inet4Address
import java.net.InetAddress

internal class RelayNetworkRecovery(
    private val backoff: () -> RelayReconnectBackoff,
    private val cancelRetry: () -> Unit,
    private val now: () -> Long,
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val changed: (Long?, Long?, String) -> Unit,
) {
    var networkID: Long? = null
        private set
    data class Link(val interfaceName: String?, val addresses: Set<InetAddress>) {
        val ipv4Addresses: Set<Inet4Address> = addresses.filterIsInstance<Inet4Address>().toSet()
    }
    private var properties: Link? = null
    private var lastChange: Long? = null
    private var pending: Runnable? = null
    private var pendingOld: Long? = null
    private var dialNetwork: Long? = null
    private var dialSucceeded = false

    fun noteDial(network: Long, observedDefault: Long? = network) {
        if (networkID != observedDefault) properties = null
        pending?.let(cancel); pending = null; pendingOld = null
        networkID = observedDefault; dialNetwork = network; dialSucceeded = false
    }
    fun noteSucceeded() { dialSucceeded = true }

    fun available(network: Long) {
        if (networkID != network) change(network, "available")
    }
    fun lost(network: Long) {
        if (networkID == network) change(null, "lost")
    }
    fun linkPropertiesChanged(network: Long, value: Link, boundAddress: InetAddress? = null) {
        if (networkID != network) return
        val previous = properties
        properties = value
        val interfaceChanged = previous != null && previous.interfaceName != value.interfaceName
        val addressChanged = when {
            previous == null -> false
            boundAddress == null -> !value.ipv4Addresses.containsAll(previous.ipv4Addresses)
            boundAddress in previous.addresses -> boundAddress !in value.addresses
            else -> previous.ipv4Addresses != value.ipv4Addresses
        }
        if (interfaceChanged || addressChanged) change(network, "linkProperties", resetProperties = false)
    }
    private fun change(next: Long?, reason: String, resetProperties: Boolean = true) {
        val previous = networkID
        networkID = next
        if (resetProperties) properties = null
        cancelRetry()
        val time = now()
        val elapsed = lastChange?.let { time - it }
        backoff().networkChanged(elapsed == null || elapsed >= 10_000 || dialNetwork == previous && dialSucceeded)
        dialSucceeded = false
        lastChange = time
        val waiting = pending
        if (waiting != null) cancel(waiting)
        if (waiting != null || elapsed != null && elapsed < 400) {
            if (waiting == null) pendingOld = previous
            val task = Runnable {
                pending = null
                changed(pendingOld, networkID, reason)
            }
            pending = task
            schedule(task, 400)
        } else changed(previous, next, reason)
    }
}
