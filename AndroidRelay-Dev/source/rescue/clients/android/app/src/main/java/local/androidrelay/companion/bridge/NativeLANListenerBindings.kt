package local.androidrelay.companion.bridge

import java.net.InetSocketAddress
import java.net.BindException

internal class NativeLANListenerBindings<T>(close: (T) -> Unit, private val port: (T) -> Int) {
    private val listeners = NativeLANListenerSet<Pair<String, String>, T>(close)
    var listeningPort = 0
        private set
    val values get() = listeners.values
    val endpoints: List<String> get() = if (listeningPort !in 1..65535) emptyList() else
        listeners.keys.map { (_, address) ->
            val literal = address.substringBefore('%')
            (if (':' in literal) "[$literal]" else literal) + ":$listeningPort"
        }.distinct().take(16)
    fun remaining(now: Long) = listeners.remaining(now)
    fun terminated(value: T, now: Long) = listeners.terminated(value, now)

    fun reconcile(bindings: List<NativeLANBinding>, now: Long, open: (NativeLANBinding) -> T?): Boolean {
        val previous = listeners.keys
        val byKey = bindings.associateBy { it.interfaceName to it.endpoint.address.hostAddress.orEmpty() }
        var occupied = false
        val attempt: (Pair<String, String>) -> T? = { key ->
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
