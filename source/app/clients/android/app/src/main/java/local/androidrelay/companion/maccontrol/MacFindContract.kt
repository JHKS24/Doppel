package local.androidrelay.companion.maccontrol

import local.androidrelay.companion.protocolv2.V2JSON
import local.androidrelay.companion.protocolv2.v2Boolean
import local.androidrelay.companion.protocolv2.v2List
import local.androidrelay.companion.protocolv2.v2Long
import local.androidrelay.companion.protocolv2.v2Object
import local.androidrelay.companion.protocolv2.v2String
import org.json.JSONObject
import java.util.Base64

enum class MacFindSilence(val wire: String) { SOUND_OFF("soundOff"), CALL("call"), OUTPUT("output") }

enum class MacFindTone(val id: String) {
    BELL("bell"), DROP("drop"), SIGNAL("signal"), WHISTLE("whistle")
}

object MacFindContract {
    const val MAX_SOUNDS = 5
    const val MAX_BYTES = 256 * 1024
    const val DURATION_MS = 60_000L
    private val uuid = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
    fun custom(id: String) = uuid.matches(id)
    fun builtin(id: String) = MacFindTone.entries.any { it.id == id }
    fun name(value: String) = value.isNotBlank() && value.toByteArray().size <= 255 &&
        value.none { it == '/' || it == '\\' || it.isISOControl() || it.category == CharCategory.FORMAT }
    fun audio(raw: Any): ByteArray = Base64.getDecoder().decode(v2String(raw)).also { require(it.size in 1..MAX_BYTES) }
}

data class MacFindSound(val id: String, val name: String)
data class MacFindLibrary(val selected: String = MacFindTone.BELL.id, val sounds: List<MacFindSound> = emptyList()) {
    fun contains(id: String) = MacFindContract.builtin(id) || sounds.any { it.id == id }
    fun valid() = sounds.size <= MacFindContract.MAX_SOUNDS && sounds.distinctBy { it.id }.size == sounds.size &&
        sounds.all { MacFindContract.custom(it.id) && MacFindContract.name(it.name) } && contains(selected)
}

data class MacFindInput(val operation: Operation, val id: String? = null, val name: String? = null, val audio: ByteArray? = null) {
    enum class Operation { WATCH, RING, DISPLAY, SELECT, ADD, DELETE, READ }
    val startsFind get() = operation == Operation.RING || operation == Operation.DISPLAY

    fun valid(): Boolean {
        if (operation == Operation.ADD) return id == null && name != null && MacFindContract.name(name) &&
            audio != null && audio.size in 1..MacFindContract.MAX_BYTES
        if (name != null || audio != null) return false
        if (operation == Operation.WATCH || operation == Operation.DISPLAY) return id == null
        if (id == null) return operation == Operation.RING
        return MacFindContract.custom(id) || ((operation == Operation.SELECT || operation == Operation.RING) && MacFindContract.builtin(id))
    }

    fun json() = JSONObject().apply {
        put("operation", operation.name.lowercase())
        id?.let { put("id", it) }
        name?.let { put("name", it) }
        audio?.let { put("audio", Base64.getEncoder().encodeToString(it)) }
    }

    companion object {
        fun decode(value: Map<String, Any?>): MacFindInput {
            require(value.keys.all { it in setOf("operation", "id", "name", "audio") })
            val op = Operation.entries.single { it.name.lowercase() == value["operation"] }
            return MacFindInput(op, value["id"]?.let(::v2String), value["name"]?.let(::v2String),
                value["audio"]?.let(MacFindContract::audio)).also { require(it.valid()) }
        }
    }
}

data class MacFindReport(
    val revision: Long,
    val soundEnabled: Boolean,
    val library: MacFindLibrary,
    val lid: MacFindLid? = null,
    val shownToken: String? = null,
    val startedAtMs: Long? = null,
    val remainingMs: Long = 0,
    val reason: MacFindSilence? = null,
    val audio: ByteArray? = null,
) {
    fun valid(active: Boolean?, token: String?): Boolean {
        if (revision < 0 || !library.valid() || active == null || active != (startedAtMs != null) ||
            remainingMs !in 0..MacFindContract.DURATION_MS || (audio != null && audio.size !in 1..MacFindContract.MAX_BYTES)) return false
        if (shownToken == null) return !active && remainingMs == 0L && reason == null
        if (!MacFindContract.custom(shownToken.lowercase()) || remainingMs == 0L) return false
        return if (active) token == shownToken && reason == null && (startedAtMs ?: 0) > 0 else reason != null && token == null
    }

    companion object {
        fun decode(json: JSONObject): MacFindReport {
            val v = V2JSON.parse(json.toString().toByteArray())
            require(v.keys.all { it in setOf("revision", "soundEnabled", "library", "lid", "shownToken",
                "startedAtMs", "remainingMs", "reason", "audio") })
            val lib = v2Object(v["library"])
            require(lib.keys == setOf("selected", "sounds"))
            val rows = v2List(lib["sounds"])
            require(rows.size <= MacFindContract.MAX_SOUNDS)
            val library = MacFindLibrary(v2String(lib["selected"]), rows.map {
                val row = v2Object(it)
                require(row.keys == setOf("id", "name"))
                MacFindSound(v2String(row["id"]), v2String(row["name"]))
            })
            return MacFindReport(v2Long(v["revision"]), v2Boolean(v["soundEnabled"]), library,
                v["lid"]?.let { raw -> MacFindLid.entries.single { it.name.lowercase() == raw } },
                v["shownToken"]?.let(::v2String), v["startedAtMs"]?.let(::v2Long), v2Long(v["remainingMs"]),
                v["reason"]?.let { raw -> MacFindSilence.entries.single { it.wire == raw } }, v["audio"]?.let(MacFindContract::audio))
        }
    }
}
