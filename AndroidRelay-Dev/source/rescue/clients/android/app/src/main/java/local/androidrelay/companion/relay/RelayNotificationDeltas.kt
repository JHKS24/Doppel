package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import java.security.MessageDigest

internal class RelayNotificationDeltas {
    private data class Base(val sequence: String, val positions: Map<String, Int>)
    private val pages = linkedMapOf<String, Base>()
    private val pushes = linkedMapOf<String, Base>()
    private var confirmed: String? = null

    @Synchronized fun acknowledge(sequence: String) {
        if (sequence in pushes && (confirmed?.toLong() ?: -1) < sequence.toLong()) confirmed = sequence
    }

    @Synchronized fun project(value: Map<String, Any?>, requested: String?, push: Boolean): Map<String, Any?> {
        val observation = v2Object(value["observation"])
        if (observation["domain"] != "notifications" || observation["delivery"] != "live") return value
        val sequence = v2String(observation["sequence"])
        val page = value["type"] == "page"
        val payload = if (page) value else v2Object(value["payload"])
        val key = if (page) "items" else "notifications"
        val rows = payload[key] as? List<*> ?: return value
        if (!page && (payload["complete"] != true || payload["permissionGranted"] != true)) return value
        val token = if (page) v2String(value["requestID"]) else sequence
        val bases = if (push) pushes else pages
        val reference = if (push) confirmed else requested
        val previous = bases[reference]?.takeIf { it.sequence.toLong() < sequence.toLong() }
        val hash = MessageDigest.getInstance("SHA-256")
        val positions = HashMap<String, Int>(rows.size)
        var reused = 0
        val projected = rows.mapIndexed { index, raw ->
            val row = v2Object(raw)
            val digest = V2Bytes.hex(hash.digest(V2JSON.encodeObject(row)))
            positions[digest] = index
            val old = previous?.positions?.get(digest)
            if (old != null) {
                reused++
                mapOf("reuse" to old)
            } else row
        }
        val base = Base(sequence, positions)
        val stored = bases[token]
        bases[token] = if (stored == null || stored == base) base else Base(sequence, emptyMap())
        while (bases.size > if (push) 3 else 8) bases.remove(bases.keys.first())
        if (reused == 0) return value
        val compact = payload + mapOf("rowBase" to reference, key to projected)
        return if (page) compact else value + ("payload" to compact)
    }
}
