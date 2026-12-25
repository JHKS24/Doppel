package local.androidrelay.companion.bridge

import local.androidrelay.companion.product.ProductSignals

internal class NativeLANEndpointPublication {
    @Volatile var endpoints: List<String> = emptyList(); private set

    @Volatile var clientIPv4: String? = null; private set

    fun update(next: List<String>, client: String? = clientIPv4) {
        val address = client?.takeIf { host -> next.any { it.startsWith("$host:") } }
        if (endpoints == next && address == clientIPv4) return
        clientIPv4 = address
        endpoints = next.toList()
        ProductSignals.changed()
        ProductSignals.localChanged()
    }
}
