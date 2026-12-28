package local.androidrelay.companion.bridge

import android.content.Intent
import android.net.NetworkCapabilities
import android.os.Build
import android.os.ext.SdkExtensions

internal fun NetworkCapabilities.isLANClient(name: String?, tethered: Set<String>): Boolean {
    val supportsLocal = Build.VERSION.SDK_INT >= 35 ||
        (Build.VERSION.SDK_INT == Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
            SdkExtensions.getExtensionVersion(Build.VERSION_CODES.UPSIDE_DOWN_CAKE) >= 12)
    return NativeLANHotspot.client(name, tethered, supportsLocal && hasCapability(NetworkCapabilities.NET_CAPABILITY_LOCAL_NETWORK))
}

internal enum class NativeLANNetwork(val label: String, val connected: String) {
    WIFI("같은 Wi-Fi", "같은 Wi-Fi로 연결됨"),
    HOTSPOT("핫스팟", "핫스팟으로 연결됨"),
    NETWORK("같은 네트워크", "같은 네트워크로 연결됨");

    companion object {
        fun of(binding: NativeLANBinding?, hotspots: List<String>?, wifi: Set<String>): NativeLANNetwork = when {
            binding == null -> NETWORK
            binding.endpoint.address?.hostAddress in hotspots.orEmpty() -> HOTSPOT
            binding.interfaceName in wifi -> WIFI
            else -> NETWORK
        }
    }
}

internal object NativeLANHotspot {
    const val TETHER_STATE_CHANGED = "android.net.conn.TETHER_STATE_CHANGED"

    fun tethered(intent: Intent?): Set<String> =
        (intent?.getStringArrayListExtra("tetherArray").orEmpty() +
            intent?.getStringArrayListExtra("android.net.extra.ACTIVE_LOCAL_ONLY").orEmpty()).toSet()

    fun client(name: String?, tethered: Set<String>, localNetwork: Boolean): Boolean =
        name !in tethered && !localNetwork

    fun wirelessInterface(name: String): Boolean = Regex("^(wlan|wifi|swlan|ap|softap)[_a-zA-Z0-9]*$").matches(name)
    fun reported(values: List<String>?, enabled: Boolean?): List<String>? {
        val addresses = values?.let(::addresses) ?: return null
        return addresses.takeUnless { it.isEmpty() && enabled != false }
    }
    fun downstream(name: String, tethered: Set<String>, clients: Set<String>, softAP: Boolean): Boolean =
        wirelessInterface(name) && (name in tethered || softAP && name !in clients)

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
