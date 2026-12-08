package local.androidrelay.companion.product

import android.content.SharedPreferences
import org.json.JSONObject

data class ContentSyncPolicy(val revision: Long = 0, val automaticContentSync: Boolean = true,
    val allowCellularContentSync: Boolean = false, val allowMeteredContentSync: Boolean = false) {
    fun json() = JSONObject().put("revision", revision.toString()).put("automaticContentSync", automaticContentSync)
        .put("allowCellularContentSync", allowCellularContentSync).put("allowMeteredContentSync", allowMeteredContentSync)
    fun permits(cellular: Boolean?, metered: Boolean?): Boolean = automaticContentSync && when (cellular) {
        true -> allowCellularContentSync
        false -> metered == false || allowMeteredContentSync
        null -> allowCellularContentSync && allowMeteredContentSync
    }
    fun permits(origin: ContentReadCost, cellular: Boolean?, metered: Boolean?): Boolean =
        when (origin) {
            ContentReadCost.LOCAL -> automaticContentSync
            ContentReadCost.CELLULAR -> permits(true, true)
            ContentReadCost.METERED -> permits(false, true)
            ContentReadCost.UNMETERED -> permits(false, false)
            ContentReadCost.INTERNET -> permits(cellular, metered)
            ContentReadCost.UNKNOWN -> permits(null, null)
        }
}
enum class ContentReadCost { LOCAL, INTERNET, UNKNOWN, CELLULAR, METERED, UNMETERED }
internal class ContentSyncPolicyStore(private val prefs: SharedPreferences, private val changed: () -> Unit) {
    fun read(): ContentSyncPolicy = synchronized(lock) { readLocked() }
    private fun readLocked(): ContentSyncPolicy {
        unavailable.removeAll { it.get() == null }
        check(unavailable.none { it.get() === prefs }) { "unavailable" }
        return ContentSyncPolicy(prefs.getLong("contentSyncRevision", 0).also { check(it >= 0) },
        prefs.getBoolean("automaticContentSync", true), prefs.getBoolean("allowCellularContentSync", false),
        prefs.getBoolean("allowMeteredContentSync", false))
    }
    private fun write(value: ContentSyncPolicy): Boolean = prefs.edit().putLong("contentSyncRevision", value.revision)
        .putBoolean("automaticContentSync", value.automaticContentSync)
        .putBoolean("allowCellularContentSync", value.allowCellularContentSync)
        .putBoolean("allowMeteredContentSync", value.allowMeteredContentSync).commit()
    fun patch(expectedRevision: Long?, patch: Map<String, Boolean>): Pair<Boolean, ContentSyncPolicy> = synchronized(lock) {
        require(patch.isNotEmpty() && patch.keys.all { it in fields }) { "invalid" }
        val old = readLocked()
        if (expectedRevision != null && expectedRevision != old.revision) return@synchronized false to old
        val desired = old.copy(automaticContentSync = patch["automaticContentSync"] ?: old.automaticContentSync,
            allowCellularContentSync = patch["allowCellularContentSync"] ?: old.allowCellularContentSync,
            allowMeteredContentSync = patch["allowMeteredContentSync"] ?: old.allowMeteredContentSync)
        if (desired == old) return@synchronized true to old
        check(old.revision < Long.MAX_VALUE) { "unavailable" }
        val next = desired.copy(revision = old.revision + 1)
        if (runCatching { write(next) }.getOrDefault(false) == false) {
            try { write(old) } catch (_: Exception) {
                unavailable.add(java.lang.ref.WeakReference(prefs))
            }
            throw IllegalStateException("unavailable")
        }
        changed()
        true to next
    }
    fun request(parameters: Map<String, Any?>): JSONObject {
        val operation = parameters["operation"]
        if (operation == "get") {
            require(parameters.keys == setOf("operation")) { "invalid" }
            return JSONObject().put("applied", false).put("policy", read().json())
        }
        require(operation == "patch" && parameters.keys.all { it in fields || it in setOf("operation", "expectedRevision") }) { "invalid" }
        val raw = parameters["expectedRevision"] as? String ?: throw IllegalArgumentException("invalid")
        val revision = raw.toLongOrNull()?.takeIf { it >= 0 && it.toString() == raw } ?: throw IllegalArgumentException("invalid")
        val changes = parameters.filterKeys { it in fields }.mapValues {
            when (it.value) { "true" -> true; "false" -> false; else -> throw IllegalArgumentException("invalid") }
        }
        val (applied, policy) = patch(revision, changes)
        return JSONObject().put("applied", applied).put("policy", policy.json())
    }
    companion object {
        private val lock = Any()
        private val unavailable = mutableListOf<java.lang.ref.WeakReference<SharedPreferences>>()
        val fields = setOf("automaticContentSync", "allowCellularContentSync", "allowMeteredContentSync")
    }
}

internal object AutomaticContentRead {
    val actions = setOf("threads", "messages", "search", "contacts", "messageContacts", "calls", "notifications",
        "notificationDetail", "recent", "recentThumbnail", "recentThumbnails", "photos", "files", "apps", "icon", "icons", "contactProfile")
    val downloadActions = setOf("recent", "recentThumbnail", "recentThumbnails", "photos", "files", "icon", "icons")
    fun marked(action: String, parameters: Map<String, Any?>): Boolean {
        val value = parameters["automaticContentRead"] ?: return false
        require(value == "true" || value == "false") { "invalid" }
        require(action in actions) { "invalid" }
        return value == "true"
    }
}

internal enum class ProductNetworkKind(val wire: String) {
    WIFI("wifi"), ETHERNET("ethernet"), CELLULAR("cellular"), VPN("vpn"), NONE("none"), UNKNOWN("unknown");
    companion object {
        fun from(active: Boolean, cellular: Boolean, wifi: Boolean, ethernet: Boolean, vpn: Boolean) = when {
            !active -> NONE
            cellular -> CELLULAR
            wifi -> WIFI
            ethernet -> ETHERNET
            vpn -> VPN
            else -> UNKNOWN
        }
    }
}
