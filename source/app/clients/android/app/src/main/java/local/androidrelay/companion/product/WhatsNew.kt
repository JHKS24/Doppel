package local.androidrelay.companion.product

import android.content.Context
import android.content.SharedPreferences
import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.RelayConfigurationStore
import org.json.JSONArray

internal class WhatsNewEdition(val version: String, val groups: List<WhatsNewGroup>)

internal class WhatsNewGroup(val topic: WhatsNewTopic, val lines: List<String>)

internal enum class WhatsNewTopic(val key: String, val title: String, val glyph: String) {
    MESSAGES("messages", "문자", "chat"),
    NOTIFICATIONS("notifications", "알림", "bell"),
    FILES("files", "파일", "folder"),
    MAC("mac", "Mac 제어", "computer"),
    DOPP("dopp", "Dopp", "helper"),
    SCREEN("screen", "폰 화면", "phone"),
    OTHER("other", "그 밖의 개선", "check");

    companion object {
        fun of(key: String) = entries.firstOrNull { it.key == key } ?: OTHER
    }
}

internal object WhatsNew {
    const val FIRST_PUBLIC = "1.0.1"
    const val KEY = "whatsNewSeenVersion"
    private const val FILE = "whats-new.json"

    fun unread(context: Context, prefs: SharedPreferences): List<WhatsNewEdition> {
        val current = ProductAppVersion.label(context)
        val stored = prefs.getString(KEY, null)
        if (stored == current) return emptyList()
        val previous = stored ?: runCatching { RelayConfigurationStore.loadProfiles(context).isNotEmpty() }.getOrNull()
            ?.let { usedBefore -> if (usedBefore) FIRST_PUBLIC else current } ?: return emptyList()
        val news = between(read(context.assets.open(FILE).bufferedReader().use { it.readText() }, UiText.language), previous, current)
        if (news.isEmpty() && (stored == null || older(stored, current))) close(context, prefs)
        return news
    }

    fun close(context: Context, prefs: SharedPreferences) {
        prefs.edit().putString(KEY, ProductAppVersion.label(context)).apply()
    }

    fun read(text: String, language: String): List<WhatsNewEdition> = JSONArray(text).let { all ->
        List(all.length()) { index ->
            val edition = all.getJSONObject(index)
            val groups = edition.getJSONArray("phone")
            WhatsNewEdition(edition.getString("version"), List(groups.length()) { at ->
                val group = groups.getJSONObject(at)
                val lines = group.getJSONArray(language)
                WhatsNewGroup(WhatsNewTopic.of(group.getString("topic")), List(lines.length()) { lines.getString(it) })
            })
        }
    }

    fun between(editions: List<WhatsNewEdition>, previous: String, current: String): List<WhatsNewEdition> = editions
        .filter { older(previous, it.version) && !older(current, it.version) && it.groups.isNotEmpty() }
        .sortedWith { left, right -> if (older(left.version, right.version)) 1 else if (older(right.version, left.version)) -1 else 0 }

    fun older(left: String, right: String): Boolean {
        val from = parts(left) ?: return false
        val to = parts(right) ?: return false
        for (index in 0 until maxOf(from.size, to.size)) {
            val difference = from.getOrElse(index) { 0 }.compareTo(to.getOrElse(index) { 0 })
            if (difference != 0) return difference < 0
        }
        return false
    }

    private fun parts(version: String): List<Int>? =
        version.split('.').map { it.toIntOrNull() ?: return null }
}
