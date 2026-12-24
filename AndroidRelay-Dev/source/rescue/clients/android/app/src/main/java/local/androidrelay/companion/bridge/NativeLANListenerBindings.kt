package local.androidrelay.companion.bridge

import java.net.InetSocketAddress
import java.net.BindException

internal class NativeLANListenerBindings<T>(close: (T) -> Unit, private val port: (T) -> Int) {
    private val listeners = NativeLANListenerSet<Pair<String, java.net.InetAddress>, T>(close)
    var listeningPort = 0
        private set
    val values get() = listeners.values
    val endpoints: List<String> get() = if (listeningPort !in 1..65535) emptyList() else
        listeners.keys.mapNotNull { (_, address) ->
            if (address is java.net.Inet6Address && address.isLinkLocalAddress) return@mapNotNull null
            val literal = address.hostAddress.orEmpty().substringBefore('%')
            (if (':' in literal) "[$literal]" else literal) + ":$listeningPort"
        }.distinct().take(16)
    fun remaining(now: Long) = listeners.remaining(now)
    fun terminated(value: T, now: Long) = listeners.terminated(value, now)

    fun reconcile(bindings: List<NativeLANBinding>, now: Long, open: (NativeLANBinding) -> T?): Boolean {
        val previous = listeners.keys
        val ordered = if (listeningPort == 0) bindings.sortedByDescending { it.endpoint.address is java.net.Inet4Address } else bindings
        val byKey = ordered.associateBy { it.interfaceName to it.endpoint.address }
        var occupied = false
        val attempt: (Pair<String, java.net.InetAddress>) -> T? = { key ->
            val binding = byKey.getValue(key)
            try {
                open(binding.copy(endpoint = InetSocketAddress(binding.endpoint.address, listeningPort)))?.also {
                    listeningPort = port(it)
                }
            } catch (_: BindException) { occupied = true; null }
        }
        listeners.reconcile(byKey.keys, now, attempt)
        if (occupied && listeners.values.isEmpty() && listeningPort != 0) {
            listeners.clear()
            listeningPort = 0
            listeners.reconcile(byKey.keys, now, attempt)
        }
        return previous != listeners.keys
    }

    fun networkUnavailable() = listeners.clear()
    fun clear() {
        networkUnavailable()
        listeningPort = 0
    }
}
