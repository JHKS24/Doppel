package local.androidrelay.companion.notifications

import android.content.SharedPreferences
import local.androidrelay.companion.protocolv2.V2Bytes
import org.json.JSONObject
import java.security.MessageDigest

internal class NotificationOperationJournal(
    private val load: () -> String?, private val save: (String) -> Unit,
    private val now: () -> Long = System::currentTimeMillis,
    private val compacted: () -> Unit = {},
    private val progress: SharedPreferences? = null,
) {
    private var cached: JSONObject? = null
    private var compactAt = Long.MIN_VALUE
    private fun records() = cached ?: (load()?.let(::JSONObject) ?: JSONObject()).also { records ->
        progress?.let { store ->
            val orphaned = store.all.keys.filterNot(records::has)
            if (orphaned.isNotEmpty()) store.edit().apply { orphaned.forEach { remove(it) } }.apply()
        }
        cached = records
    }
    @Synchronized fun execute(id: String, binding: String, unknown: JSONObject, queryOnly: Boolean = false,
        validate: () -> Unit = {}, effect: () -> JSONObject): JSONObject {
        val records = records()
        val hash = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(binding.toByteArray()))
        records.optJSONObject(id)?.let {
            check(it.getString("binding") == hash) { "stale_action" }
            val result = it.getJSONObject("result")
            if (result.optBoolean("pending")) {
                val checkpoint = progress?.getString(id, null)?.let(::JSONObject)
                if (checkpoint != null && checkpoint.getString("binding") == hash && checkpoint.getLong("at") == it.getLong("at")) {
                    return checkpoint.getJSONObject("result")
                }
            }
            return JSONObject(result.toString())
        }
        if (queryOnly) return unknown
        validate()
        val clock = now()
        if (clock >= compactAt) {
            compacted()
            compactAt = Long.MAX_VALUE
            var cleanup: SharedPreferences.Editor? = null
            records.keys().asSequence().toList().forEach { key ->
                val expires = Math.addExact(records.getJSONObject(key).getLong("at"), RETENTION_MS)
                if (clock >= expires) {
                    records.remove(key)
                    if (progress != null) cleanup = (cleanup ?: progress.edit()).remove(key)
                } else compactAt = minOf(compactAt, expires)
            }
            cleanup?.apply()
        }
        compactAt = minOf(compactAt, Math.addExact(clock, RETENTION_MS))
        check(records.length() < 4096) { "busy" }
        val checkpointStore = progress?.takeIf { unknown.optBoolean("pending") }
        val reservation = if (checkpointStore != null) JSONObject().put("pending", true) else unknown
        val record = JSONObject().put("binding", hash).put("at", clock).put("result", reservation)
        records.put(id, record)
        val pending = records.toString()
        if (pending.toByteArray(Charsets.UTF_8).size > 4 * 1024 * 1024) {
            records.remove(id)
            error("busy")
        }
        try {
            if (checkpointStore != null) saveProgress(checkpointStore, id, record, unknown)
            save(pending)
        } catch (error: Exception) {
            compactAt = Long.MIN_VALUE
            cached = null
            throw error
        }
        val result = effect()
        if (progress != null && result.optBoolean("pending")) {
            saveProgress(progress, id, record, result)
            return JSONObject(result.toString())
        }
        record.put("result", result)
        try { save(records.toString()) } catch (_: Exception) { record.put("result", unknown); return JSONObject(unknown.toString()) }
        return JSONObject(result.toString())
    }
    private fun saveProgress(store: SharedPreferences, id: String, record: JSONObject, result: JSONObject) {
        val value = JSONObject().put("binding", record.getString("binding"))
            .put("at", record.getLong("at")).put("result", result).toString()
        if (store.getString(id, null) != value) {
            check(store.edit().putString(id, value).commit()) { "unavailable" }
        }
    }
    @Synchronized fun updatePending(id: String, binding: String, result: JSONObject) {
        val records = records()
        val record = checkNotNull(records.optJSONObject(id)) { "not_found" }
        val hash = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(binding.toByteArray()))
        check(record.getString("binding") == hash) { "stale_action" }
        if (!record.getJSONObject("result").optBoolean("pending")) return
        if (progress != null && result.optBoolean("pending")) {
            saveProgress(progress, id, record, result)
            return
        }
        val previous = record.getJSONObject("result")
        record.put("result", JSONObject(result.toString()))
        try { save(records.toString()) } catch (error: Exception) {
            record.put("result", previous)
            throw error
        }
        progress?.edit()?.remove(id)?.apply()
    }
    companion object {
        const val RETENTION_MS = 86_400_000L
        private val owners = java.util.IdentityHashMap<SharedPreferences, NotificationOperationJournal>()
        @Synchronized fun forPreferences(prefs: SharedPreferences, progress: SharedPreferences? = null): NotificationOperationJournal = owners.getOrPut(prefs) {
            NotificationOperationJournal({ prefs.getString("records", null) }, {
                check(prefs.edit().putString("records", it).commit()) { "unavailable" }
            }, progress = progress)
        }
    }
}
