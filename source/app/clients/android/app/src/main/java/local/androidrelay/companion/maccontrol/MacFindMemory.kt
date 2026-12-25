package local.androidrelay.companion.maccontrol

import org.json.JSONArray
import org.json.JSONObject

internal data class MacFindJob(
    val token: String,
    val scene: MacFindScene,
    val deadline: Long,
    val sent: Boolean = false,
    val sound: String? = null,
    val startedAt: Long? = null,
    val reason: MacFindSilence? = null,
    val displayOnly: Boolean = false,
) {
    val waiting get() = scene == MacFindScene.CALLING || scene == MacFindScene.WAITING
    fun offline() = if (waiting) copy(scene = MacFindScene.WAITING) else this
}

internal data class MacFindStop(val token: String, val deadline: Long, val silent: Boolean = false)

internal data class MacFindMemory(
    val pairing: String,
    val supported: Boolean? = null,
    val enabled: Boolean? = null,
    val modern: Boolean = false,
    val lid: MacFindLid = MacFindLid.UNKNOWN,
    val library: MacFindLibrary = MacFindLibrary(),
    val soundEnabled: Boolean = true,
    val job: MacFindJob? = null,
    val stop: MacFindStop? = null,
) {
    fun encode() = JSONObject().apply {
        put("pairing", pairing)
        put("supported", supported)
        put("enabled", enabled)
        put("modern", modern)
        put("lid", lid.name)
        put("soundEnabled", soundEnabled)
        put("selected", library.selected)
        put("sounds", JSONArray().apply {
            library.sounds.forEach { put(JSONObject().put("id", it.id).put("name", it.name)) }
        })
        job?.let { active ->
            put("job", JSONObject().apply {
                put("token", active.token)
                put("scene", active.scene.name)
                put("deadline", active.deadline)
                put("sent", active.sent)
                put("displayOnly", active.displayOnly)
                put("sound", active.sound)
                put("startedAt", active.startedAt)
                put("reason", active.reason?.name)
            })
        }
        stop?.let { put("stop", JSONObject().put("token", it.token).put("deadline", it.deadline).put("silent", it.silent)) }
    }.toString()

    companion object {
        fun decode(value: String, pairing: String): MacFindMemory? = runCatching {
            val json = JSONObject(value)
            require(json.getString("pairing") == pairing && pairing.isNotBlank())
            val sounds = json.getJSONArray("sounds")
            require(sounds.length() <= MacFindContract.MAX_SOUNDS)
            val library = MacFindLibrary(json.getString("selected"), List(sounds.length()) {
                val row = sounds.getJSONObject(it)
                MacFindSound(row.getString("id"), row.getString("name"))
            })
            require(library.valid())
            fun JSONObject.token() = getString("token").also { require(MacFindContract.custom(it.lowercase())) }
            val job = json.optJSONObject("job")?.run {
                val sound = opt("sound") as? String
                require(sound == null || MacFindContract.builtin(sound) || MacFindContract.custom(sound))
                MacFindJob(token(), MacFindScene.valueOf(getString("scene")), getLong("deadline"), getBoolean("sent"),
                    sound, (opt("startedAt") as? Number)?.toLong(), (opt("reason") as? String)?.let(MacFindSilence::valueOf),
                    optBoolean("displayOnly", false))
            }
            val stop = json.optJSONObject("stop")?.run { MacFindStop(token(), getLong("deadline"), optBoolean("silent", false)) }
            MacFindMemory(pairing, json.opt("supported") as? Boolean, json.opt("enabled") as? Boolean,
                json.getBoolean("modern"), MacFindLid.valueOf(json.getString("lid")), library, json.getBoolean("soundEnabled"),
                job?.offline(), stop)
        }.getOrNull()
    }
}
