package local.androidrelay.companion.product

import android.content.Context
import local.androidrelay.companion.UiText

internal object ProductHomeLayout {
    const val SMALL = "small"
    const val LARGE = "large"
    const val RECENT_PHOTOS = "recentPhotos"
    private val offByDefault = setOf("notifications")

    private fun prefs(context: Context) = context.getSharedPreferences("product_home_layout", Context.MODE_PRIVATE)

    fun title(id: String) = when (id) {
        "control" -> UiText.text("컴퓨터 제어")
        "messages" -> UiText.text("문자")
        "calls" -> UiText.text("전화")
        "notifications" -> UiText.text("알림")
        "photos" -> UiText.text("사진 보내기")
        "files" -> UiText.text("파일 보내기")
        "clipboard" -> UiText.text("클립보드")
        "trackpad" -> UiText.text("트랙패드")
        else -> UiText.text("앱 부하")
    }

    fun glyph(id: String) = when (id) {
        "control" -> "speaker"
        "messages" -> "chat"
        "calls" -> "phone"
        "notifications" -> "bell"
        "photos" -> "photo"
        "files" -> "file"
        "clipboard" -> "clip"
        "trackpad" -> "pad"
        else -> "chart"
    }

    private fun hidden(context: Context): Set<String> = prefs(context).getStringSet("hidden", emptySet()) ?: emptySet()
    fun visible(context: Context, id: String): Boolean {
        val prefs = prefs(context)
        if (prefs.contains("shown_$id")) return prefs.getBoolean("shown_$id", true)
        return id !in offByDefault && id !in hidden(context)
    }
    fun size(context: Context, id: String) = if (prefs(context).getString("size_$id", SMALL) == LARGE) LARGE else SMALL
    fun setVisible(context: Context, id: String, show: Boolean) {
        val next = HashSet(hidden(context))
        if (show) next.remove(id) else next.add(id)
        prefs(context).edit().putStringSet("hidden", next).putBoolean("shown_$id", show).apply()
    }
    fun setSize(context: Context, id: String, value: String) { prefs(context).edit().putString("size_$id", value).apply() }


}
