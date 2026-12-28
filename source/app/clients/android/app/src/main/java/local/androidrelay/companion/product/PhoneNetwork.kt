package local.androidrelay.companion.product

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.NetworkCapabilities
import local.androidrelay.companion.UiText
import local.androidrelay.companion.bridge.NativeLANRuntime
import local.androidrelay.companion.bridge.isLANClient

internal object PhoneNetwork {
    fun active(context: Context, cm: ConnectivityManager): NetworkCapabilities? {
        val network = cm.activeNetwork ?: return null
        val caps = cm.getNetworkCapabilities(network) ?: return null
        if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return caps
        return caps.takeIf { it.isLANClient(cm.getLinkProperties(network)?.interfaceName, NativeLANRuntime.tethered(context)) }
    }

    @Suppress("DEPRECATION")
    fun clientLinks(context: Context, includeEthernet: Boolean = false): List<LinkProperties> {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val tethered = NativeLANRuntime.tethered(context)
        return cm.allNetworks.mapNotNull { network ->
            val caps = cm.getNetworkCapabilities(network) ?: return@mapNotNull null
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return@mapNotNull null
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                !(includeEthernet && caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))) return@mapNotNull null
            cm.getLinkProperties(network)?.takeIf { caps.isLANClient(it.interfaceName, tethered) }
        }
    }

    fun kind(context: Context): ProductNetworkKind {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val network = active(context, connectivity)
        fun over(transport: Int) = network?.hasTransport(transport) == true
        return ProductNetworkKind.from(network != null, over(NetworkCapabilities.TRANSPORT_CELLULAR),
            over(NetworkCapabilities.TRANSPORT_WIFI), over(NetworkCapabilities.TRANSPORT_ETHERNET), over(NetworkCapabilities.TRANSPORT_VPN))
    }

    fun away(context: Context): Boolean = kind(context) !in setOf(ProductNetworkKind.NONE, ProductNetworkKind.WIFI, ProductNetworkKind.ETHERNET)

    fun label(kind: ProductNetworkKind): String = when (kind) {
        ProductNetworkKind.WIFI -> "Wi-Fi"
        ProductNetworkKind.CELLULAR -> UiText.text("모바일 데이터")
        ProductNetworkKind.ETHERNET -> UiText.text("유선")
        ProductNetworkKind.VPN -> "VPN"
        ProductNetworkKind.UNKNOWN -> UiText.text("연결됨")
        ProductNetworkKind.NONE -> UiText.text("인터넷 연결 없음")
    }
}
