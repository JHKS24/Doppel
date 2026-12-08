package local.androidrelay.companion.bridge

import local.androidrelay.companion.product.ProductSignals

internal class NativeLANEndpointPublication {
    @Volatile var endpoints: List<String> = emptyList(); private set

    fun update(next: List<String>) {
        if (endpoints == next) return
        endpoints = next.toList()
        ProductSignals.changed()
        ProductSignals.localChanged()
    }
}
