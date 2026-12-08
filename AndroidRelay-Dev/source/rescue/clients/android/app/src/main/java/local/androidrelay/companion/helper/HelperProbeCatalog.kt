package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject

internal enum class HelperProbeFieldType(val wire: String) {
    BOOLEAN("boolean"), INTEGER("integer"), STRING("string"), STRING_ARRAY("stringArray");

    fun accepts(value: Any): Boolean = when (this) {
        BOOLEAN -> value is Boolean
        INTEGER -> value is Int || value is Long
        STRING -> value is String
        STRING_ARRAY -> value is JSONArray && value.values().all { it is String }
    }
}

internal data class HelperProbeDefinition(val id: String, val devices: List<String>, val arguments: JSONObject,
    val fields: Map<String, HelperProbeFieldType>, val source: List<String>, val scope: String, val timeoutMs: Long) {
    fun resolvedScope(arguments: JSONObject) = if (scope == "endpoint") arguments.getString("endpoint") else scope
}

internal class HelperProbeCatalog(table: JSONObject) {
    private val rows: Map<String, HelperProbeDefinition>
    val definitions: Map<String, HelperProbeDefinition>
        get() = rows.mapValues { (_, definition) -> detached(definition) }

    init {
        try {
            HelperWire.closed(table, "schemaVersion", "probes")
            if (table.get("schemaVersion") != 1) throw HelperFailure(HelperError.UNSUPPORTED)
            validateText(table)
            val parsed = linkedMapOf<String, HelperProbeDefinition>()
            for (entry in table.getJSONArray("probes").values()) {
                val row = entry as JSONObject
                HelperWire.closed(row, "id", "devices", "arguments", "fields", "source", "scope", "timeoutMs")
                val id = row.getString("id")
                require(id in IDS && id !in parsed)
                val devices = if (id == "endpoint.reachability") listOf("mac", "phone") else listOf(if (id.startsWith("phone.")) "phone" else "mac")
                val scope = when (id) { "endpoint.reachability" -> "endpoint"; "screen.progress" -> "mainScreen"; else -> "local" }
                require(row.getJSONArray("devices").values() == devices && row.getString("scope") == scope)
                require((row.get("timeoutMs") is Int || row.get("timeoutMs") is Long) && row.getLong("timeoutMs") == 10_000L)
                val arguments = row.getJSONObject("arguments")
                require(same(arguments, argumentSchema(id == "endpoint.reachability")))
                val sources = row.getJSONArray("source").values()
                require(sources.isNotEmpty() && sources.all { it is String && it.isNotEmpty() } && sources.toSet().size == sources.size)
                val fields = row.getJSONObject("fields")
                require(fields.length() > 0)
                val types = fields.keySet().associateWith { name ->
                    require(name.matches(Regex("[a-z][A-Za-z0-9]*")))
                    HelperProbeFieldType.entries.firstOrNull { it.wire == fields.get(name) } ?: throw HelperFailure(HelperError.INVALID)
                }
                parsed[id] = HelperProbeDefinition(id, devices, arguments.copy(), types, sources.map { it as String }, scope, 10_000)
            }
            require(parsed.keys == IDS)
            rows = parsed
        } catch (failure: HelperFailure) { throw failure }
        catch (_: Exception) { throw HelperFailure(HelperError.INVALID) }
    }

    fun definition(id: String) = detached(rows[id] ?: throw HelperFailure(HelperError.UNSUPPORTED))

    private fun detached(definition: HelperProbeDefinition) = definition.copy(devices = definition.devices.toList(),
        arguments = definition.arguments.copy(), fields = definition.fields.toMap(), source = definition.source.toList())

    fun validate(id: String, device: String, arguments: Any): HelperProbeDefinition {
        val definition = definition(id)
        if (device !in definition.devices) throw HelperFailure(HelperError.FORBIDDEN)
        HelperRules.validate(arguments, definition.arguments)
        return definition
    }

    companion object {
        const val RESULT_LIMIT_BYTES = 16_384
        private val IDS = setOf("phone.network", "phone.wifi", "phone.power", "phone.doppel", "phone.notifications", "mac.network", "mac.adb", "screen.progress", "endpoint.reachability")
        private fun argumentSchema(endpoint: Boolean) = obj("type" to "object", "additionalProperties" to false,
            "required" to JSONArray(if (endpoint) listOf("endpoint") else emptyList<String>()),
            "properties" to if (endpoint) obj("endpoint" to obj("type" to "string", "enum" to JSONArray(listOf("peer", "relay")))) else obj())
        private fun validateText(value: Any) {
            when (value) {
                is String -> require('\u0000' !in value && '\n' !in value)
                is JSONArray -> value.values().forEach(::validateText)
                is JSONObject -> value.keySet().forEach { validateText(it); validateText(value.get(it)) }
            }
        }
    }
}
