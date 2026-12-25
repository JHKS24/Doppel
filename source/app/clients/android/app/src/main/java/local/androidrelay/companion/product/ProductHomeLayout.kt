package local.androidrelay.companion.product

import android.content.Context

internal object ProductHomeLayout {
    const val RECENT_PHOTOS = "recentPhotos"
    private val offByDefault = setOf("v4.pause", "v4.off")

    private fun prefs(context: Context) = context.getSharedPreferences("product_home_layout", Context.MODE_PRIVATE)

    private fun hidden(context: Context): Set<String> = prefs(context).getStringSet("hidden", emptySet()) ?: emptySet()

    fun visible(context: Context, id: String): Boolean {
        val prefs = prefs(context)
        if (prefs.contains("shown_$id")) return prefs.getBoolean("shown_$id", true)
        return id !in offByDefault && id !in hidden(context)
    }

    fun setVisible(context: Context, id: String, show: Boolean) {
        val next = HashSet(hidden(context))
        if (show) next.remove(id) else next.add(id)
        prefs(context).edit().putStringSet("hidden", next).putBoolean("shown_$id", show).apply()
    }

    fun macKind(context: Context, pairing: String): MacKind? =
        prefs(context).getString("mac_$pairing", null)?.let { saved -> MacKind.entries.firstOrNull { it.name == saved } }

    fun keepMacKind(context: Context, pairing: String, kind: MacKind) {
        if (macKind(context, pairing) != kind) prefs(context).edit().putString("mac_$pairing", kind.name).apply()
    }
}
