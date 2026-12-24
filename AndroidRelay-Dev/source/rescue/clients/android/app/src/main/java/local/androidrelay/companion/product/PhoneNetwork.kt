package local.androidrelay.companion.product

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import local.androidrelay.companion.UiText

internal object PhoneNetwork {
    fun kind(context: Context): ProductNetworkKind {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val network = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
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
