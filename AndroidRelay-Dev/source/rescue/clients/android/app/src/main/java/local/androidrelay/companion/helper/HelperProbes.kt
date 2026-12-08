package local.androidrelay.companion.helper

import kotlinx.coroutines.async
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.selects.select
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal data class HelperProbeFreshness(val kind: String, val ageMs: Long?)

internal data class HelperProbeField(val status: String, val value: Any, val reason: String?, val freshness: HelperProbeFreshness) {
    companion object {
        fun read(value: Any) = HelperProbeField("read", value, null, HelperProbeFreshness("current", 0))
        fun cached(value: Any, ageMs: Long? = null) = HelperProbeField("read", value, null, HelperProbeFreshness("cached", ageMs))
        fun unreadable(reason: String) = HelperProbeField("unreadable", JSONObject.NULL, reason, HelperProbeFreshness("unknown", null))
    }
}

internal data class HelperProbeSnapshot(val fields: Map<String, HelperProbeField>, val knownLiterals: Map<String, String> = emptyMap())

internal interface HelperProbeSource {
    suspend fun collect(id: String, arguments: JSONObject): HelperProbeSnapshot
}

internal data class HelperProbeTarget(val device: String, val installationID: String)

internal data class HelperProbeObservation(val observationID: String, val probeID: String, val target: HelperProbeTarget,
    val scope: String, val source: List<String>, val observedAtUtcMs: Long, val fields: Map<String, HelperProbeField>) {
    val ok get() = fields.values.any { it.status == "read" }

    fun json() = obj("schemaVersion" to 1, "observationID" to observationID, "probeID" to probeID,
        "target" to obj("device" to target.device, "installationID" to target.installationID), "scope" to scope,
        "source" to JSONArray(source), "observedAtUtcMs" to observedAtUtcMs.toString(),
        "freshness" to JSONObject().also { out -> fields.forEach { (name, field) -> out.put(name, obj("kind" to field.freshness.kind, "ageMs" to field.freshness.ageMs)) } },
        "fields" to JSONObject().also { out -> fields.forEach { (name, field) -> out.put(name, obj("status" to field.status, "value" to detachedValue(field.value), "reason" to field.reason)) } },
        "ok" to ok)

    fun detached() = copy(source = source.toList(), fields = fields.mapValues { (_, field) -> field.copy(value = detachedValue(field.value)) })

    companion object {
        private fun detachedValue(value: Any): Any = if (value is JSONArray) JSONArray(value.toString()) else value
    }
}

internal data class HelperProbeEvidence(val observation: HelperProbeObservation, val fieldName: String, val value: Any,
    val freshness: HelperProbeFreshness)

internal class HelperProbeEvidenceStore {
    private data class Key(val probeID: String, val target: HelperProbeTarget, val scope: String)
    private val observations = linkedMapOf<String, HelperProbeObservation>()
    private val newest = linkedMapOf<Key, String>()
    private var closed=false

    @Synchronized internal fun close() {closed=true;observations.clear();newest.clear()}

    @Synchronized fun observation(id: String) = observations[id]?.detached()
    @Synchronized fun latest(probeID: String, target: HelperProbeTarget, scope: String) = newest[Key(probeID, target, scope)]?.let { observations[it]?.detached() }
    @Synchronized fun field(observationID: String, name: String): HelperProbeEvidence? {
        val observation = observations[observationID]?.detached() ?: return null
        val field = observation.fields[name]?.takeIf { it.status == "read" } ?: return null
        return HelperProbeEvidence(observation, name, field.value, field.freshness)
    }
    @Synchronized internal fun publish(observation: HelperProbeObservation) {
        if(closed) throw HelperFailure(HelperError.CANCELLED)
        if (observation.observationID in observations) throw HelperFailure(HelperError.CONFLICT)
        if (!observation.ok) return
        observations[observation.observationID] = observation.detached()
        newest[Key(observation.probeID, observation.target, observation.scope)] = observation.observationID
    }
}

internal data class HelperProbeResult(val observation: JSONObject, val redactor: HelperRedactor)

internal class HelperProbeRunner(private val catalog: HelperProbeCatalog, device: String, installationID: String,
    private val source: HelperProbeSource, val evidence: HelperProbeEvidenceStore = HelperProbeEvidenceStore(),
    private val clock: HelperClock = HelperClock(), private val uuid: () -> String = { UUID.randomUUID().toString() }) {
    val target = HelperProbeTarget(device, installationID)

    init {
        if (device !in listOf("mac", "phone")) throw HelperFailure(HelperError.INVALID)
        try { HelperWire.uuid(installationID) } catch (_: Exception) { throw HelperFailure(HelperError.INVALID) }
    }

    suspend fun run(id: String, arguments: Any = obj(), redactor: HelperRedactor = HelperRedactor()): HelperProbeResult {
        val definition = catalog.validate(id, target.device, arguments)
        val args = (arguments as JSONObject).copy()
        currentCoroutineContext().ensureActive()
        val started = clock.monotonic()
        val snapshot = try {
            coroutineScope {
                val read = async { source.collect(id, args.copy()) }
                val timeout = async { clock.sleep(definition.timeoutMs) }
                try {
                    select<HelperProbeSnapshot?> { read.onAwait { it }; timeout.onAwait { null } }
                } finally { read.cancel(); timeout.cancel() }
            }
        } catch (cancelled: CancellationException) { throw cancelled }
        catch (failure: HelperFailure) {
            if (failure.code == HelperError.CANCELLED) throw failure
            return failed(definition, args, failure.code.wireCode, redactor)
        } catch (_: Exception) {
            return failed(definition, args, "readFailed", redactor)
        }
        currentCoroutineContext().ensureActive()
        if (snapshot == null || clock.monotonic() - started >= definition.timeoutMs) return failed(definition, args, "timeout", redactor)
        validate(snapshot, definition)
        val raw = observation(definition, args, snapshot.fields).detached()
        val updated = HelperRedactor(redactor.correspondence.toMutableMap(), redactor.source).also { it.counts.putAll(redactor.counts) }
        val redacted = raw.copy(fields = raw.fields.toSortedMap().mapValues { (_, field) ->
            field.copy(value = updated.redact(field.value, snapshot.knownLiterals), reason = field.reason?.let { updated.redact(it, snapshot.knownLiterals) })
        }).json()
        if (canonical(redacted).toByteArray(Charsets.UTF_8).size > HelperProbeCatalog.RESULT_LIMIT_BYTES) {
            return failed(definition, args, "tooLarge", redactor, raw.observationID, raw.observedAtUtcMs)
        }
        currentCoroutineContext().ensureActive()
        evidence.publish(raw)
        return HelperProbeResult(redacted, updated)
    }

    private fun observation(definition: HelperProbeDefinition, arguments: JSONObject, fields: Map<String, HelperProbeField>,
        observationID: String? = null, observedAt: Long? = null): HelperProbeObservation {
        val id = observationID ?: uuid()
        val at = observedAt ?: clock.utc()
        try { HelperWire.uuid(id); require(at >= 0) } catch (_: Exception) { throw HelperFailure(HelperError.INVALID) }
        return HelperProbeObservation(id, definition.id, target, definition.resolvedScope(arguments), definition.source, at, fields)
    }

    private suspend fun failed(definition: HelperProbeDefinition, arguments: JSONObject, reason: String, redactor: HelperRedactor,
        observationID: String? = null, observedAt: Long? = null): HelperProbeResult {
        currentCoroutineContext().ensureActive()
        val result = observation(definition, arguments, definition.fields.mapValues { HelperProbeField.unreadable(reason) }, observationID, observedAt).json()
        if (canonical(result).toByteArray(Charsets.UTF_8).size > HelperProbeCatalog.RESULT_LIMIT_BYTES) throw HelperFailure(HelperError.TOO_LARGE)
        return HelperProbeResult(result, redactor)
    }

    private fun validate(snapshot: HelperProbeSnapshot, definition: HelperProbeDefinition) {
        fun invalid(): Nothing = throw HelperFailure(HelperError.INVALID)
        if (snapshot.fields.keys != definition.fields.keys) invalid()
        for ((name, field) in snapshot.fields) {
            if (field.freshness.ageMs?.let { it < 0 } == true) invalid()
            if (field.status == "read") {
                if (!definition.fields.getValue(name).accepts(field.value) || field.reason != null ||
                    !(field.freshness.kind == "cached" || (field.freshness.kind == "current" && field.freshness.ageMs == 0L))) invalid()
                noNUL(field.value)
            } else {
                if (field.status != "unreadable" || field.value != JSONObject.NULL || field.reason.isNullOrEmpty() ||
                    field.freshness != HelperProbeFreshness("unknown", null)) invalid()
                noNUL(field.reason)
            }
        }
    }

    private fun noNUL(value: Any) {
        if (value is String && '\u0000' in value) throw HelperFailure(HelperError.INVALID)
        if (value is JSONArray) value.values().forEach(::noNUL)
    }
}
