package local.androidrelay.companion.bridge

internal object NativeLANHotspot {
    fun wirelessInterface(name: String): Boolean = Regex("^(wlan|wifi|swlan|ap|softap)[_a-zA-Z0-9]*$").matches(name)
    fun reported(values: List<String>?, enabled: Boolean?): List<String>? {
        val addresses = values?.let(::addresses) ?: return null
        return addresses.takeUnless { it.isEmpty() && enabled != false }
    }
    fun downstream(name: String, tethered: Set<String>, clients: Set<String>, softAP: Boolean): Boolean =
        name !in clients && wirelessInterface(name) &&
            (name in tethered || softAP)

    fun addresses(values: List<String>): List<String> = values.filter {
        !it.startsWith("fe80:", ignoreCase = true) && !it.contains('%')
    }.distinct().sorted().take(16)
}

internal class NativeLANHotspotPublication {
    @Volatile var addresses: List<String>? = null; private set
    fun update(next: List<String>?) {
        if (addresses == next) return
        addresses = next?.toList()
        local.androidrelay.companion.product.ProductSignals.changed()
        local.androidrelay.companion.product.ProductSignals.localChanged()
    }
}
