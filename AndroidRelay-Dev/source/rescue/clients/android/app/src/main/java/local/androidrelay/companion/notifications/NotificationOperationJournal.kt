package local.androidrelay.companion.notifications

import org.json.JSONObject
import java.security.MessageDigest

internal class NotificationOperationJournal(
    private val load: () -> String?, private val save: (String) -> Unit,
    private val now: () -> Long = System::currentTimeMillis,
    private val compacted: () -> Unit = {},
) {
    private var cached: JSONObject? = null
    private var compactAt = Long.MIN_VALUE
    @Synchronized fun execute(id: String, binding: String, unknown: JSONObject, effect: () -> JSONObject): JSONObject {
        val records = cached ?: (load()?.let(::JSONObject) ?: JSONObject()).also { cached = it }
        val hash = MessageDigest.getInstance("SHA-256").digest(binding.toByteArray()).joinToString("") { "%02x".format(it) }
        records.optJSONObject(id)?.let {
            check(it.getString("binding") == hash) { "stale_action" }
            return JSONObject(it.getJSONObject("result").toString())
        }
        val clock = now()
        if (clock >= compactAt) {
            compacted()
            compactAt = Long.MAX_VALUE
            records.keys().asSequence().toList().forEach { key ->
                val expires = Math.addExact(records.getJSONObject(key).getLong("at"), 86_400_000)
                if (clock >= expires) records.remove(key) else compactAt = minOf(compactAt, expires)
            }
        }
        compactAt = minOf(compactAt, Math.addExact(clock, 86_400_000))
        check(records.length() < 4096) { "busy" }
        val record = JSONObject().put("binding", hash).put("at", clock).put("result", unknown)
        records.put(id, record)
        val pending = records.toString()
        if (pending.toByteArray(Charsets.UTF_8).size > 4 * 1024 * 1024) {
            records.remove(id)
            error("busy")
        }
        try { save(pending) } catch (error: Exception) {
            compactAt = Long.MIN_VALUE
            cached = null
            throw error
        }
        val result = effect()
        record.put("result", result)
        try { save(records.toString()) } catch (_: Exception) { record.put("result", unknown); return JSONObject(unknown.toString()) }
        return JSONObject(result.toString())
    }
    @Synchronized fun updatePending(id: String, binding: String, result: JSONObject) {
        val records = cached ?: (load()?.let(::JSONObject) ?: JSONObject()).also { cached = it }
        val record = checkNotNull(records.optJSONObject(id)) { "not_found" }
        val hash = MessageDigest.getInstance("SHA-256").digest(binding.toByteArray()).joinToString("") { "%02x".format(it) }
        check(record.getString("binding") == hash) { "stale_action" }
        if (!record.getJSONObject("result").optBoolean("pending")) return
        val previous = record.getJSONObject("result")
        record.put("result", JSONObject(result.toString()))
        try { save(records.toString()) } catch (error: Exception) {
            record.put("result", previous)
            throw error
        }
    }
    companion object {
        private val owners = java.util.IdentityHashMap<android.content.SharedPreferences, NotificationOperationJournal>()
        @Synchronized fun forPreferences(prefs: android.content.SharedPreferences): NotificationOperationJournal = owners.getOrPut(prefs) {
            NotificationOperationJournal({ prefs.getString("records", null) }, {
                check(prefs.edit().putString("records", it).commit()) { "unavailable" }
            })
        }
    }
}
