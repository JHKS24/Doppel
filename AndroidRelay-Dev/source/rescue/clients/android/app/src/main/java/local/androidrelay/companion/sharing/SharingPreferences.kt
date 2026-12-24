package local.androidrelay.companion.sharing

import android.content.Context

class SharingDisabledException : IllegalStateException("Sharing disabled")

object SharingPreferences {
    const val CLIPBOARD = "clipboard"
    const val FILES = "files"

    fun requireEnabled(context: Context, key: String) {
        val settings = local.androidrelay.companion.product.ProductSettings(context)
        if (!settings.connected || !settings.enabled(key)) throw SharingDisabledException()
    }
}
