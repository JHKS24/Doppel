package local.androidrelay.companion.product

import android.content.Context
import local.androidrelay.companion.protocolv2.*
import org.json.JSONObject

internal class CallCommandStorage(context: Context, private val scanned: () -> Unit = {},
    private val now: () -> Long = System::currentTimeMillis) : CallCommandJournal {
    private val prefs = context.getSharedPreferences("call.commands.v2", Context.MODE_PRIVATE)
    override fun find(id: String): V2CallActionResult? = prefs.getString(id, null)?.let {
        val value = JSONObject(it)
        V2CallActionResult(requestID = id, generation = value.getString("generation"),
            disposition = V2CallDisposition.fromWire(value.getString("disposition")), confirmed = value.getBoolean("confirmed"))
    }
    private var count: Int? = null
    private var compactAt = Long.MIN_VALUE

    private fun expiry(at: Long): Long =
        if (at > Long.MAX_VALUE - 86_400_001L) Long.MAX_VALUE else at + 86_400_001L

    private fun reconcile(timestamp: Long) {
        scanned()
        val entries = prefs.all
        val editor = prefs.edit()
        var changed = false; var remaining = entries.size; var next = Long.MAX_VALUE
        for ((id, raw) in entries) {
            val value = runCatching { JSONObject(raw as String) }.getOrNull() ?: continue
            if (!value.optBoolean("confirmed")) continue
            if (!value.has("at")) {
                value.put("at", timestamp)
                editor.putString(id, value.toString()); changed = true
            }
            val due = expiry(value.getLong("at"))
            if (timestamp >= due) {
                editor.remove(id); changed = true; remaining--
            } else next = minOf(next, due)
        }
        if (changed) check(editor.commit()) { "unavailable" }
        count = remaining; compactAt = next
    }

    override fun save(result: V2CallActionResult) {
        val timestamp = now()
        try {
            if (count == null || timestamp >= compactAt) reconcile(timestamp)
            val exists = prefs.contains(result.requestID)
            check(exists || checkNotNull(count) < 4096) { "busy" }
            val value = JSONObject().put("generation", result.generation).put("disposition", result.disposition.wire)
                .put("confirmed", result.confirmed).put("at", timestamp)
            check(prefs.edit().putString(result.requestID, value.toString()).commit()) { "unavailable" }
            if (!exists) count = checkNotNull(count) + 1
            if (result.confirmed) compactAt = minOf(compactAt, expiry(timestamp))
        } catch (error: Exception) {
            count = null; compactAt = Long.MIN_VALUE
            throw error
        }
    }
}
