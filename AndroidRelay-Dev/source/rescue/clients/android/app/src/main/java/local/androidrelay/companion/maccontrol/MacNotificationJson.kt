package local.androidrelay.companion.maccontrol

import org.json.JSONObject
object MacNotificationJson {
    fun request(value: MacNotificationInput) = JSONObject().apply {
        require(value.valid()); put("operation", value.operation)
        value.id?.let { put("id", it) }; value.revision?.let { put("revision", it) }; value.source?.let { put("source", it) }
    }
    fun input(raw: Map<String, Any?>): MacNotificationInput {
        require(raw.keys.all { it in setOf("operation", "id", "revision", "source") })
        fun string(key: String): String? = raw[key]?.let { it as? String ?: error("invalid") }
        return MacNotificationInput(string("operation") ?: error("invalid"), string("id"), string("revision"), string("source")).also { require(it.valid()) }
    }
    fun field(raw: JSONObject): MacControlField<MacNotificationSnapshot> = if (!raw.has("macNotifications")) MacControlField() else MacControlField(true, snapshot(raw.getJSONObject("macNotifications")))
    private fun snapshot(raw: JSONObject): MacNotificationSnapshot {
        require(raw.keys().asSequence().all { it in setOf("rows", "hasMore", "locked", "dismissedID") })
        val rows = raw.getJSONArray("rows")
        fun optional(value: JSONObject, key: String): String? = if (!value.has(key) || value.isNull(key)) null else value.getString(key)
        return MacNotificationSnapshot((0 until rows.length()).map { index ->
            val row = rows.getJSONObject(index)
            require(row.keys().asSequence().all { it in setOf("id", "revision", "source", "title", "body", "createdAtEpochMilliseconds", "previewHidden") })
            MacNotificationRow(row.getString("id"), row.getString("revision"), row.getString("source"), row.getString("title"),
                optional(row, "body"), row.getLong("createdAtEpochMilliseconds"), row.getBoolean("previewHidden"))
        }, raw.getBoolean("hasMore"), raw.getBoolean("locked"), optional(raw, "dismissedID")).also { require(it.valid()) }
    }
}
