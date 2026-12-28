package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.Base64

internal object HelperPhoneShellProtocol {
    const val SCHEMA = 1
    const val SHELL_UID = 2000
    const val MAX_CONFIG_BYTES = 64 * 1024
    const val MAX_FRAME_BYTES = 64 * 1024
    const val MAX_RESULT_BYTES = 128 * 1024
    const val OUTPUT_BYTES = 64 * 1024
    const val OUTPUT_CHUNK_BYTES = 8 * 1024
    const val LEASE_MS = 5_000L
    const val TERM_GRACE_MS = 2_000L
    const val STARTUP_MS = 8_000L
    val noncePattern = Regex("[0-9a-f]{64}")

    fun requireNonce(value: String): String = value.also { require(it.matches(noncePattern)) { "invalid_nonce" } }
    fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it) }
    fun bytes(value: JSONObject, maximum: Int): ByteArray = value.toString().toByteArray(Charsets.UTF_8)
        .also { require(it.size <= maximum) { "size" } }
    fun objectFrom(bytes: ByteArray, maximum: Int): JSONObject {
        require(bytes.size in 2..maximum) { "size" }
        return JSONObject(String(bytes, Charsets.UTF_8))
    }
    fun fields(value: JSONObject, required: Set<String>, optional: Set<String> = emptySet()) {
        require(value.keySet().containsAll(required) && (value.keySet() - required - optional).isEmpty()) { "invalid_fields" }
    }
    fun long(value: JSONObject, key: String, range: LongRange = 0..Long.MAX_VALUE): Long {
        val raw = value.get(key)
        require(raw is Int || raw is Long) { "invalid_number" }
        return (raw as Number).toLong().also { require(it in range) { "invalid_number" } }
    }
}

internal data class HelperPhoneShellConfig(
    val nonce: String,
    val originalCommand: String,
    val canonicalText: String,
    val classification: String,
    val profileID: String,
    val filterIDs: List<String>,
    val bindingUses: List<HelperShellBindingUse>,
    val bindingValues: Map<String, List<String>>,
    val shellPath: String,
    val executablePaths: List<String>,
    val originalCommandDigest: String,
    val executionPlanDigest: String,
    val shellPolicyHash: String,
    val timeoutMs: Long,
    val leaseMs: Long = HelperPhoneShellProtocol.LEASE_MS
) {
    init {
        HelperPhoneShellProtocol.requireNonce(nonce)
        require(originalCommand.toByteArray(Charsets.UTF_8).size <= 4096 && canonicalText.isNotEmpty())
        require(classification in HelperShellClass.entries.map { it.wire } && profileID.isNotEmpty())
        require(shellPath == "/system/bin/sh" && executablePaths.isNotEmpty() && executablePaths.size <= 4)
        require((executablePaths + shellPath).all { it.matches(Regex("/system/bin/[A-Za-z0-9_.-]+")) })
        require(listOf(originalCommandDigest, executionPlanDigest, shellPolicyHash).all { it.matches(Regex("[0-9a-f]{64}")) })
        require(timeoutMs in 100..900_000 && leaseMs in 1_000..30_000)
        require(filterIDs.size <= 3 && bindingUses.size <= 16 && bindingValues.size <= 16)
        require(bindingValues.values.all { it.isNotEmpty() && it.size <= 16 })
    }

    fun json() = JSONObject().apply {
        put("schemaVersion", HelperPhoneShellProtocol.SCHEMA)
        put("nonce", nonce); put("originalCommand", originalCommand); put("canonicalText", canonicalText)
        put("classification", classification); put("profileID", profileID); put("filterIDs", JSONArray(filterIDs))
        put("bindingUses", JSONArray(bindingUses.map { JSONObject().put("kind", it.kind).put("value", it.value) }))
        put("bindingValues", JSONObject().apply { bindingValues.toSortedMap().forEach { (kind, values) -> put(kind, JSONArray(values)) } })
        put("shellPath", shellPath); put("executablePaths", JSONArray(executablePaths))
        put("originalCommandDigest", originalCommandDigest); put("executionPlanDigest", executionPlanDigest)
        put("shellPolicyHash", shellPolicyHash); put("timeoutMs", timeoutMs); put("leaseMs", leaseMs)
    }
    fun wire() = HelperPhoneShellProtocol.bytes(json(), HelperPhoneShellProtocol.MAX_CONFIG_BYTES)

    fun replan(shell: HelperShell): HelperShellPlan {
        val plan = shell.phone(originalCommand, HelperShellBindings(bindingValues))
        require(plan.route == HelperShellRoute.PHONE_FIXED && plan.canonicalText == canonicalText)
        require(plan.classification.wire == classification && plan.profileID == profileID && plan.filterIDs == filterIDs)
        require(plan.bindingUses == bindingUses && plan.shellPath == shellPath && plan.executablePaths == executablePaths)
        require(plan.originalCommandDigest == originalCommandDigest && plan.executionPlanDigest == executionPlanDigest)
        return plan
    }

    fun matches(shell: HelperShell, current: HelperShellBindings): Boolean = runCatching {
        val plan = shell.phone(originalCommand, current)
        plan.route == HelperShellRoute.PHONE_FIXED && plan.canonicalText == canonicalText &&
            plan.classification.wire == classification && plan.profileID == profileID && plan.filterIDs == filterIDs &&
            plan.bindingUses == bindingUses && plan.shellPath == shellPath && plan.executablePaths == executablePaths &&
            plan.originalCommandDigest == originalCommandDigest && plan.executionPlanDigest == executionPlanDigest &&
            bindingUses.all { current.accepts(it.kind, it.value) }
    }.getOrDefault(false)

    companion object {
        fun create(plan: HelperShellPlan, original: String, bindings: HelperShellBindings, policyHash: String,
                   nonce: String, timeoutMs: Long): HelperPhoneShellConfig {
            require(plan.route == HelperShellRoute.PHONE_FIXED && plan.canonicalText != null && plan.profileID != null)
            require(plan.originalCommandDigest == HelperShellPlan.digest(original))
            require(plan.bindingUses.all { bindings.accepts(it.kind, it.value) })
            val exact = plan.bindingUses.groupBy { it.kind }.mapValues { (_, uses) -> uses.map { it.value }.distinct() }
            return HelperPhoneShellConfig(nonce, original, plan.canonicalText, plan.classification.wire, plan.profileID,
                plan.filterIDs, plan.bindingUses, exact, plan.shellPath, plan.executablePaths,
                plan.originalCommandDigest, plan.executionPlanDigest, policyHash, timeoutMs)
        }

        fun parse(bytes: ByteArray): HelperPhoneShellConfig {
            val value = HelperPhoneShellProtocol.objectFrom(bytes, HelperPhoneShellProtocol.MAX_CONFIG_BYTES)
            val required = setOf("schemaVersion", "nonce", "originalCommand", "canonicalText", "classification", "profileID",
                "filterIDs", "bindingUses", "bindingValues", "shellPath", "executablePaths", "originalCommandDigest",
                "executionPlanDigest", "shellPolicyHash", "timeoutMs", "leaseMs")
            HelperPhoneShellProtocol.fields(value, required)
            require(HelperPhoneShellProtocol.long(value, "schemaVersion") == 1L)
            fun strings(key: String, maximum: Int = 16): List<String> = value.getJSONArray(key).let { array ->
                require(array.length() <= maximum); (0 until array.length()).map { array.getString(it) }
            }
            val uses = value.getJSONArray("bindingUses").let { array -> (0 until array.length()).map { index ->
                val row = array.getJSONObject(index); HelperPhoneShellProtocol.fields(row, setOf("kind", "value"))
                HelperShellBindingUse(row.getString("kind"), row.getString("value"))
            } }
            val bindingObject = value.getJSONObject("bindingValues")
            val bindings = bindingObject.keys().asSequence().associateWith { kind ->
                val array = bindingObject.getJSONArray(kind); require(array.length() in 1..16)
                (0 until array.length()).map { array.getString(it) }
            }
            return HelperPhoneShellConfig(value.getString("nonce"), value.getString("originalCommand"),
                value.getString("canonicalText"), value.getString("classification"), value.getString("profileID"),
                strings("filterIDs", 3), uses, bindings, value.getString("shellPath"), strings("executablePaths", 4),
                value.getString("originalCommandDigest"), value.getString("executionPlanDigest"),
                value.getString("shellPolicyHash"), HelperPhoneShellProtocol.long(value, "timeoutMs"),
                HelperPhoneShellProtocol.long(value, "leaseMs"))
        }
    }
}

internal data class HelperPhoneShellProcessIdentity(
    val bootID: String, val pid: Long, val ppid: Long, val pgid: Long, val sid: Long, val processStartedAt: String
) {
    init {
        require(bootID.isNotEmpty() && listOf(pid, ppid, pgid, sid).all { it > 0 })
        require(processStartedAt.isNotEmpty())
    }
    fun json() = JSONObject().put("bootID", bootID).put("pid", pid).put("ppid", ppid).put("pgid", pgid)
        .put("sid", sid).put("processStartedAt", processStartedAt)
    fun execution(watcher: HelperPhoneShellProcessIdentity? = null) = HelperExecutionIdentity(
        bootID, pid, pgid, sid, processStartedAt,
        watcher?.let { HelperExecutionIdentity(it.bootID, it.pid, it.pgid, it.sid, it.processStartedAt) })
    companion object {
        fun parse(value: JSONObject): HelperPhoneShellProcessIdentity {
            HelperPhoneShellProtocol.fields(value, setOf("bootID", "pid", "ppid", "pgid", "sid", "processStartedAt"))
            return HelperPhoneShellProcessIdentity(value.getString("bootID"), HelperPhoneShellProtocol.long(value, "pid", 1..Long.MAX_VALUE),
                HelperPhoneShellProtocol.long(value, "ppid", 1..Long.MAX_VALUE), HelperPhoneShellProtocol.long(value, "pgid", 1..Long.MAX_VALUE),
                HelperPhoneShellProtocol.long(value, "sid", 1..Long.MAX_VALUE), value.getString("processStartedAt"))
        }
    }
}

internal data class HelperPhoneShellRawResult(
    val metadata: HelperShellResultMetadata,
    val stdout: ByteArray,
    val stderr: ByteArray
) {
    init {
        require(stdout.size <= HelperPhoneShellProtocol.OUTPUT_BYTES && stderr.size <= HelperPhoneShellProtocol.OUTPUT_BYTES - stdout.size)
        require(metadata.exitCode == null || metadata.exitCode in 0..255)
        require(metadata.observedSignal == null || metadata.observedSignal in 1..64)
        require(metadata.elapsedMs >= 0 && metadata.stageExitCodes.size <= 4 && metadata.stageExitCodes.all { it == null || it in 0..255 })
        require(metadata.timedOut == (metadata.state == HelperShellResultState.TIMED_OUT))
        require(metadata.facts.distinct().size == metadata.facts.size)
    }
    fun json() = JSONObject().apply {
        put("schemaVersion", 1); put("state", metadata.state.wire); put("exitCode", metadata.exitCode ?: JSONObject.NULL)
        put("observedSignal", metadata.observedSignal ?: JSONObject.NULL); put("timedOut", metadata.timedOut)
        put("truncated", metadata.truncated); put("elapsedMs", metadata.elapsedMs)
        put("stageExitCodes", JSONArray(metadata.stageExitCodes.map { it ?: JSONObject.NULL }))
        put("facts", JSONArray(metadata.facts.map { it.wire }))
        put("stdout", Base64.getEncoder().encodeToString(stdout)); put("stderr", Base64.getEncoder().encodeToString(stderr))
    }
    fun wire() = HelperPhoneShellProtocol.bytes(json(), HelperPhoneShellProtocol.MAX_RESULT_BYTES)
    companion object {
        fun parse(bytes: ByteArray): HelperPhoneShellRawResult {
            val value = HelperPhoneShellProtocol.objectFrom(bytes, HelperPhoneShellProtocol.MAX_RESULT_BYTES)
            HelperPhoneShellProtocol.fields(value, setOf("schemaVersion", "state", "exitCode", "observedSignal", "timedOut",
                "truncated", "elapsedMs", "stageExitCodes", "facts", "stdout", "stderr"))
            require(HelperPhoneShellProtocol.long(value, "schemaVersion") == 1L)
            fun nullableLong(key: String): Long? = if (value.isNull(key)) null else HelperPhoneShellProtocol.long(value, key)
            val stages = value.getJSONArray("stageExitCodes").let { array ->
                require(array.length() <= 4); (0 until array.length()).map { index ->
                    if (array.isNull(index)) null else {
                        val raw = array.get(index)
                        require(raw is Int || raw is Long) { "invalid_number" }
                        (raw as Number).toLong()
                    }
                }
            }
            val facts = value.getJSONArray("facts").let { array -> (0 until array.length()).map { index ->
                HelperShellResultFact.entries.single { it.wire == array.getString(index) }
            } }
            val stdout = Base64.getDecoder().decode(value.getString("stdout")); val stderr = Base64.getDecoder().decode(value.getString("stderr"))
            return HelperPhoneShellRawResult(HelperShellResultMetadata(
                HelperShellResultState.entries.single { it.wire == value.getString("state") }, nullableLong("exitCode"),
                nullableLong("observedSignal"), value.getBoolean("timedOut"), value.getBoolean("truncated"),
                HelperPhoneShellProtocol.long(value, "elapsedMs"), stages, facts), stdout, stderr)
        }
    }
}

internal object HelperPhoneShellFrames {
    fun write(output: OutputStream, value: JSONObject) {
        val bytes = HelperPhoneShellProtocol.bytes(value, HelperPhoneShellProtocol.MAX_FRAME_BYTES)
        synchronized(output) { DataOutputStream(output).apply { writeInt(bytes.size); write(bytes); flush() } }
    }
    fun read(input: InputStream): JSONObject? {
        val data = DataInputStream(input)
        val size = try { data.readInt() } catch (_: EOFException) { return null }
        require(size in 2..HelperPhoneShellProtocol.MAX_FRAME_BYTES) { "frame_size" }
        return JSONObject(String(ByteArray(size).also { data.readFully(it) }, Charsets.UTF_8))
    }
    fun frame(kind: String, nonce: String) = JSONObject().put("kind", kind).put("nonce", HelperPhoneShellProtocol.requireNonce(nonce))
}

internal class HelperPhoneShellOutputAccumulator(private val maximum: Int = HelperPhoneShellProtocol.OUTPUT_BYTES) {
    private val out = ByteArrayOutputStream(); private val err = ByteArrayOutputStream()
    var truncated = false; private set
    @Synchronized fun append(stdout: Boolean, bytes: ByteArray): Boolean {
        require(bytes.size <= HelperPhoneShellProtocol.OUTPUT_CHUNK_BYTES)
        val room = (maximum - out.size() - err.size()).coerceAtLeast(0)
        val count = minOf(room, bytes.size)
        if (count > 0) (if (stdout) out else err).write(bytes, 0, count)
        if (count != bytes.size) truncated = true
        return count != bytes.size
    }
    @Synchronized fun stdout() = out.toByteArray()
    @Synchronized fun stderr() = err.toByteArray()
    @Synchronized fun size() = out.size() + err.size()
}

internal enum class HelperPhoneShellPhase { STARTING, READY, COMMITTED, FINISHED }
internal enum class HelperPhoneShellAction { NONE, CANCEL_BEFORE_START, TERMINATE }

internal class HelperPhoneShellLifecycle(private val leaseMs: Long) {
    var phase = HelperPhoneShellPhase.STARTING; private set
    var leaseDeadlineMs = Long.MIN_VALUE; private set
    var sequence = -1L; private set
    fun ready(now: Long): Boolean {
        if (phase != HelperPhoneShellPhase.STARTING) return false
        phase = HelperPhoneShellPhase.READY; leaseDeadlineMs = now + leaseMs; return true
    }
    fun commit(now: Long): Boolean {
        if (phase != HelperPhoneShellPhase.READY || now >= leaseDeadlineMs) return false
        phase = HelperPhoneShellPhase.COMMITTED; return true
    }
    fun renew(next: Long, now: Long): Boolean {
        if (phase == HelperPhoneShellPhase.STARTING || next <= sequence) return false
        if (phase != HelperPhoneShellPhase.FINISHED) {
            if (now >= leaseDeadlineMs) return false
            leaseDeadlineMs = now + leaseMs
        }
        sequence = next
        return true
    }
    fun cancel(): HelperPhoneShellAction = when (phase) {
        HelperPhoneShellPhase.STARTING, HelperPhoneShellPhase.READY -> { phase = HelperPhoneShellPhase.FINISHED; HelperPhoneShellAction.CANCEL_BEFORE_START }
        HelperPhoneShellPhase.COMMITTED -> { phase = HelperPhoneShellPhase.FINISHED; HelperPhoneShellAction.TERMINATE }
        HelperPhoneShellPhase.FINISHED -> HelperPhoneShellAction.NONE
    }
    fun expired(now: Long): HelperPhoneShellAction =
        if (phase in setOf(HelperPhoneShellPhase.READY, HelperPhoneShellPhase.COMMITTED) && now >= leaseDeadlineMs) cancel() else HelperPhoneShellAction.NONE
    fun finish(): Boolean {
        if (phase == HelperPhoneShellPhase.FINISHED) return false
        phase = HelperPhoneShellPhase.FINISHED; return true
    }
}

internal class HelperPhoneShellCommitFence {
    private enum class Phase { READY, COMMITTING, COMMITTED, REJECTED, RECOVERING, CLOSED }
    private var phase = Phase.READY
    private var recoveryMayHaveStarted = false

    val recoveryInProgress: Boolean get() = phase == Phase.RECOVERING
    val mayHaveStarted: Boolean get() = when (phase) {
        Phase.COMMITTING, Phase.COMMITTED -> true
        Phase.RECOVERING -> recoveryMayHaveStarted
        else -> false
    }

    fun begin(localAdmitted: Boolean): Boolean {
        if (phase != Phase.READY || !localAdmitted) return false
        phase = Phase.COMMITTING
        return true
    }

    fun remoteReply(accepted: Boolean): Boolean {
        if (phase != Phase.COMMITTING) return false
        phase = if (accepted) Phase.COMMITTED else Phase.REJECTED
        return true
    }

    fun beginRecovery(): Boolean? {
        if (phase in setOf(Phase.RECOVERING, Phase.CLOSED)) return null
        recoveryMayHaveStarted = mayHaveStarted
        phase = Phase.RECOVERING
        return recoveryMayHaveStarted
    }

    fun close() { phase = Phase.CLOSED }
}
