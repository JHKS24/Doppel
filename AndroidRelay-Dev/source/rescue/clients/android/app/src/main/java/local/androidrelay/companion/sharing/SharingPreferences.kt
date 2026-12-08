package local.androidrelay.companion.sharing

import android.content.Context

class SharingDisabledException : IllegalStateException("Sharing disabled")

object SharingPreferences {
    const val CLIPBOARD = "clipboard"
    const val FILES = "files"
    const val DEVELOPER = "developer"

    fun enabled(context: Context, key: String): Boolean = when (key) {
        DEVELOPER -> context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
            .getBoolean("developer", false)
        else -> local.androidrelay.companion.product.ProductSettings(context).enabled(key)
    }

    fun set(context: Context, key: String, enabled: Boolean) {
        if (key == DEVELOPER) {
            context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).edit()
                .putBoolean("developer", enabled).apply()
        } else {
            local.androidrelay.companion.product.ProductSettings(context).set(key, enabled)
        }
        if (key == CLIPBOARD && !enabled) SharedClipboardStore.clear(context)
    }

    fun requireEnabled(context: Context, key: String) {
        if (!local.androidrelay.companion.product.ProductSettings(context).connected || !enabled(context, key)) throw SharingDisabledException()
    }
}
