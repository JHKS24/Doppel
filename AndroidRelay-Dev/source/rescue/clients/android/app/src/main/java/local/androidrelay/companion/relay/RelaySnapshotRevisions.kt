package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import java.security.MessageDigest
import java.util.UUID

internal class RelaySnapshotRevisions(private val epoch: String = UUID.randomUUID().toString(),
    private val now: () -> Long = android.os.SystemClock::elapsedRealtime) {
    private val sent = mutableMapOf<String, String>()
    private val attempted = mutableMapOf<String, String>()
    private val failedAt = mutableMapOf<String, Long>()
    private val observed = mutableMapOf<String, String>()
    fun token(revision: String): String = epoch + ":" + V2Bytes.hex(
        MessageDigest.getInstance("SHA-256").digest(revision.toByteArray(Charsets.UTF_8)).copyOf(12))
    fun requires(kind: String, revision: String, force: Boolean, acknowledged: Map<String, String>?): Boolean {
        val token = token(revision)
        if (observed.put(kind, token)?.let { it != token } == true) forget(kind)
        if (!force && acknowledged == null) return attempted[kind] != token ||
            failedAt[kind]?.let { now() - it >= 1_000 } == true
        return (force && acknowledged == null) || sent[kind] != token ||
            (acknowledged != null && acknowledged[kind] != token)
    }
    fun attempted(kind: String, revision: String) {
        attempted[kind] = token(revision); observed[kind] = token(revision); sent.remove(kind); failedAt.remove(kind)
    }
    fun delivered(kind: String, revision: String, fresh: Boolean = true) {
        attempted(kind, revision)
        if (fresh) sent[kind] = token(revision)
    }
    fun failed(kind: String) { failedAt[kind] = now() }
    fun forget(kind: String) { sent.remove(kind); attempted.remove(kind); failedAt.remove(kind) }
    companion object {
        fun acknowledged(parameters: Map<String, Any?>): Map<String, String>? {
            val result = listOf("status", "notifications", "messages", "calls", "clipboard").mapNotNull { kind ->
                (parameters["snapshot.$kind"] as? String)?.takeIf { it.length <= 96 }?.let { kind to it }
            }.toMap()
            return result.takeIf { it.isNotEmpty() }
        }
    }
}

class V2ObservationPublisher {
    val sourceEpoch = V2Bytes.hex(V2KeySchedule.freshNonce().copyOf(16))
    private val sequences = mutableMapOf<V2Domain, Long>()
    @Synchronized fun observe(domain: V2Domain, observedAtMs: Long, observedElapsedMs: Long,
                              callGeneration: String? = null): V2Observation {
        val previous = sequences[domain] ?: -1
        check(previous < Long.MAX_VALUE) { "source_changed" }
        val result = V2Observation(sourceEpoch, domain, (previous + 1).toString(), observedAtMs,
            observedElapsedMs, 0, V2Delivery.LIVE, callGeneration)
        result.validate(); sequences[domain] = previous + 1
        return result
    }
    @Synchronized fun latest(domain: V2Domain): Long = sequences[domain] ?: -1
    fun delivery(observation: V2Observation, elapsedMs: Long, cached: Boolean): V2Observation {
        require(observation.sourceEpoch == sourceEpoch && elapsedMs >= observation.observedElapsedMs &&
            elapsedMs - observation.observedElapsedMs <= 604_800_000) { "expired" }
        return observation.copy(ageAtSendMs = elapsedMs - observation.observedElapsedMs,
            delivery = if (cached) V2Delivery.CACHE else V2Delivery.LIVE).also { it.validate() }
    }
}
