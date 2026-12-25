package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*

internal class RelayReadDeltas {
    val notifications = RelayNotificationDeltas()
    private val latest = mutableMapOf<V2Domain, V2Snapshot>()
    private var acknowledgedStatus: V2Snapshot? = null
    private val pushed = linkedMapOf<String, V2Snapshot>()
    private var confirmedPush: String? = null

    @Synchronized fun reply(request: V2ProductRequest, reply: V2ProductReply): V2ProductReply {
        val result = reply.result ?: return reply
        if (result["type"] != "snapshot") return reply
        val domain = when (request.action) {
            "status" -> V2Domain.DEVICE
            "callState" -> V2Domain.CALLS
            else -> return reply
        }
        val next = V2Snapshot.fromMap(result)
        if (next.observation.domain != domain || next.observation.delivery != V2Delivery.LIVE) return reply
        val previous = latest[domain]
        if (previous != null && previous.observation.sequence.toLong() >= next.observation.sequence.toLong()) return reply
        latest[domain] = next
        val base = previous?.takeIf { it.observation.sequence == request.parameters["readBase"] }
        if (domain == V2Domain.DEVICE) acknowledgedStatus = base
        return if (base == null) reply else reply.copy(result = compact(next, base).toMap())
    }

    fun wireReply(value: Map<String, Any?>, rowBase: String?): Map<String, Any?> {
        val observation = v2Object(value["observation"])
        val type = when (observation["domain"]) {
            "notifications" -> return notifications.project(value, rowBase, push = false)
            "calls" -> "callStateDelta"
            "device" -> "statusDelta"
            else -> return value
        }
        if (value["type"] != "snapshot") return value
        val patch = v2Object(value["payload"])
        if ("readBase" !in patch || "changes" !in patch || patch.size != 2) return value
        return patch + mapOf("type" to type, "sequence" to observation["sequence"],
            "observedAtMs" to observation["observedAtMs"], "observedElapsedMs" to observation["observedElapsedMs"],
            "ageAtSendMs" to observation["ageAtSendMs"])
    }

    @Synchronized fun confirmStatus(sequence: String) {
        if (sequence in pushed && (confirmedPush?.toLong() ?: -1) < sequence.toLong()) confirmedPush = sequence
    }

    @Synchronized fun status(snapshot: V2Snapshot): V2Snapshot {
        if (snapshot.observation.delivery != V2Delivery.LIVE) return snapshot
        val base = pushed[confirmedPush] ?: acknowledgedStatus
        pushed[snapshot.observation.sequence] = snapshot
        if (pushed.size > 3) pushed.remove(pushed.keys.first())
        return if (base != null) compact(snapshot, base) else snapshot
    }

    private fun compact(next: V2Snapshot, base: V2Snapshot): V2Snapshot {
        val current = next.observation
        val old = base.observation
        if (current.domain != old.domain || current.sourceEpoch != old.sourceEpoch ||
            current.callGeneration != old.callGeneration || current.delivery != V2Delivery.LIVE ||
            current.sequence.toLong() <= old.sequence.toLong()) return next
        val patch = mapOf("readBase" to old.sequence, "changes" to changes(base.payload, next.payload))
        val size = runCatching { V2JSON.encodeObject(patch).size }.getOrNull() ?: return next
        return if (size < V2JSON.encodeObject(next.payload).size) next.copy(payload = patch) else next
    }

    private fun changes(before: Map<String, Any?>, after: Map<String, Any?>): Map<String, Any?> = buildMap {
        for ((key, value) in after) {
            if (key !in before) put(key, listOf(value))
            else if (before[key] != value) put(key, change(before[key], value))
        }
        for (key in before.keys) if (key !in after) put(key, emptyList<Any>())
    }

    private fun change(before: Any?, after: Any?): Any = when {
        before is Map<*, *> && after is Map<*, *> -> changes(v2Object(before), v2Object(after))
        before is List<*> && after is List<*> && before.size == after.size -> buildMap {
            for (i in after.indices) if (before[i] != after[i]) put(i.toString(), change(before[i], after[i]))
        }
        else -> listOf(after)
    }
}
