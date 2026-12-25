package local.androidrelay.companion.notifications

import local.androidrelay.companion.protocolv2.V2Bytes
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID

internal class NotificationRetentionStore(
    private val directory: File,
    private val cipher: Cipher,
    private val syncDirectory: (File) -> Unit,
    private val maximumBytes: Long = 64L * 1024 * 1024,
    private val maximumRecords: Int = 10_000,
    private val now: () -> Long = System::currentTimeMillis,
    private val currentRevisions: () -> Set<String> = { emptySet() },
) {
    interface Cipher { fun seal(name: String, bytes: ByteArray): ByteArray; fun open(name: String, bytes: ByteArray): ByteArray }
    data class Policy(val packageName: String, val mode: String = "both", val revision: Long = 0,
        val activationID: String? = null, val armed: Boolean = false, val authorizationGeneration: String = "") {
        fun json() = JSONObject().put("packageName", packageName).put("mode", mode).put("revision", revision.toString())
            .put("activationID", activationID ?: JSONObject.NULL).put("armed", armed).put("authorizationGeneration", authorizationGeneration)
    }
    data class Row(val id: String, val sequence: Long, val fingerprint: String, val sourceEpoch: String,
        val sourceKey: String, val logicalRevision: String, val payload: String, val at: Long,
        val suppression: String = "pending", val acknowledgedHash: String? = null, val deleted: Boolean = false) {
        fun json() = JSONObject().put("id", id).put("sequence", sequence.toString()).put("fingerprint", fingerprint)
            .put("sourceEpoch", sourceEpoch).put("sourceKey", sourceKey).put("logicalRevision", logicalRevision)
            .put("payload", payload).put("at", at).put("suppression", suppression)
            .put("acknowledgedHash", acknowledgedHash ?: JSONObject.NULL).put("deleted", deleted)
    }
    private val policies = linkedMapOf<String, Policy>()
    @Volatile private var observedPolicies: Map<String, Policy> = emptyMap()
    private val rows = linkedMapOf<String, Row>()
    private val tombstones = linkedMapOf<String, Row>()
    private val lengths = mutableMapOf<String, Long>()
    private val bySequence = java.util.TreeMap<Long, String>()
    private val byFingerprint = HashMap<String, String>()
    private var liveBytes = 0L
    private var summaryProjectionKey: String? = null
    private val summaryHashes = mutableMapOf<String, String>()
    private var lastSummary: Triple<Long, Int, Int>? = null
    val epoch: String
    private var sequence = 0L
    private var reservedThrough = 0L
    private var revision = 0L
    private var failed = false
    private var retryAt = 0L

    init {
        if (!directory.isDirectory) {
            check(directory.mkdir()) { "unavailable" }
            syncDirectory(checkNotNull(directory.parentFile))
        }
        directory.setReadable(false, false); directory.setReadable(true, true)
        directory.setWritable(false, false); directory.setWritable(true, true)
        directory.setExecutable(false, false); directory.setExecutable(true, true)
        val meta = File(directory, META)
        val files = directory.listFiles()?.filter { it.name.endsWith(".row") } ?: error("unavailable")
        check(files.size <= maximumRecords + MAX_TOMBSTONES) { "size" }
        if (meta.exists()) {
            val value = read(META, 4 * 1024 * 1024)
            check(value.getInt("version") == 1) { "corrupt" }
            epoch = uuid(value.getString("epoch"))
            reservedThrough = decimal(value.getString("sequence"))
            sequence = if (value.has("issued")) decimal(value.getString("issued")) else reservedThrough
            revision = decimal(value.getString("revision"))
            val deleted = value.optJSONArray("deleted") ?: JSONArray()
            check(deleted.length() <= MAX_TOMBSTONES) { "size" }
            repeat(deleted.length()) { i ->
                val entry = deleted.getJSONArray(i)
                val id = uuid(entry.getString(0))
                val row = Row(id, decimal(entry.getString(1)), hashValue(entry.getString(2)), "", "",
                    entry.getString(3), "", entry.getLong(4), deleted = true)
                check(row.sequence in 1..reservedThrough && tombstones.put(id, row) == null) { "corrupt" }
                sequence = maxOf(sequence, row.sequence)
                byFingerprint[row.fingerprint] = id
            }
            val values = value.getJSONArray("policies"); check(values.length() <= 1024) { "size" }
            repeat(values.length()) { i ->
                val p = values.getJSONObject(i); val name = packageName(p.getString("packageName"))
                check(name !in policies) { "corrupt" }
                val mode = p.getString("mode"); check(mode in MODES) { "corrupt" }
                policies[name] = Policy(name, mode, decimal(p.getString("revision")),
                    p.optString("activationID").takeIf { it != "null" && it.isNotEmpty() }?.let(::uuid), p.getBoolean("armed"), p.optString("authorizationGeneration"))
            }
        } else {
            check(files.isEmpty()) { "corrupt" }
            epoch = UUID.randomUUID().toString(); persistMeta()
        }
        val obsolete = mutableListOf<File>()
        for (file in files) {
            val id = uuid(file.name.removeSuffix(".row"))
            if (id in tombstones) { obsolete += file; continue }
            val length = file.length()
            val value = read(file.name, MAX_ROW_FILE, length)
            check(value.getString("id") == id) { "corrupt" }
            val row = Row(id, decimal(value.getString("sequence")), hashValue(value.getString("fingerprint")),
                value.getString("sourceEpoch"), value.getString("sourceKey"), value.getString("logicalRevision"),
                value.getString("payload"), value.getLong("at"), value.getString("suppression"),
                value.optString("acknowledgedHash").takeIf { it.isNotEmpty() && it != "null" }?.let(::hashValue), value.getBoolean("deleted"))
            check(row.sequence in 1..reservedThrough && row.payload.toByteArray().size <= MAX_PAYLOAD && row.suppression in SUPPRESSION) { "corrupt" }
            sequence = maxOf(sequence, row.sequence)
            if (value.has("archiveRevision")) revision = maxOf(revision, decimal(value.getString("archiveRevision")))
            check(byFingerprint.put(row.fingerprint, id) == null) { "corrupt" }
            if (row.deleted) { tombstones[id] = row; obsolete += file }
            else {
                check(bySequence.put(row.sequence, id) == null) { "corrupt" }
                rows[id] = row
                lengths[id] = length; liveBytes += length
            }
        }
        check(rows.size <= maximumRecords && liveBytes <= maximumBytes) { "size" }
        if (obsolete.isNotEmpty()) {
            trimTombstones()
            persistMeta()
            obsolete.forEach { check(it.delete() || !it.exists()) { "unavailable" } }
            syncDirectory(directory)
        }
        observedPolicies = policies.toMap()
    }

    fun observedPolicy(name: String): Policy? = observedPolicies[name]
    @Synchronized fun policy(name: String): Policy { healthy(); return policies[packageName(name)] ?: Policy(name) }
    @Synchronized fun setPolicy(name: String, mode: String, expected: String, activation: String, authorizationGeneration: String = "0", authorize: () -> Unit = {}): Policy {
        healthy(); packageName(name); require(mode in MODES) { "invalid" }; uuid(activation)
        val previous = policy(name)
        check(previous.revision == decimal(expected)) { "stale_action" }
        check(previous.activationID != activation) { "stale_action" }
        check(policies.size < 1024 || name in policies) { "space" }
        authorize()
        val next = Policy(name, mode, increment(previous.revision), activation, mode == "macOnly", authorizationGeneration)
        val oldRevision = revision
        policies[name] = next; revision = increment(revision)
        try { persistMeta() } catch (e: Exception) { if (previous.revision == 0L) policies.remove(name) else policies[name] = previous; revision = oldRevision; throw e }
        observedPolicies = policies.toMap()
        return next
    }
    @Synchronized fun suspend(authorizationGeneration: String? = null, epochIsCurrent: () -> Boolean = { true }): Boolean {
        if (!epochIsCurrent()) return false
        healthy()
        fun selected(p: Policy) = p.armed && (authorizationGeneration == null || p.authorizationGeneration == authorizationGeneration)
        if (policies.values.none(::selected)) return false
        policies.replaceAll { _, p -> if (selected(p)) p.copy(armed = false, revision = increment(p.revision)) else p }
        observedPolicies = policies.toMap()
        revision = increment(revision); persistMeta()
        return true
    }
    @Synchronized fun retain(sourceEpoch: String, key: String, logicalRevision: String, payload: String): Row {
        healthy(); require(sourceEpoch.matches(EPOCH_FORMAT) && key.isNotEmpty()) { "invalid" }
        decimal(logicalRevision); require(payload.toByteArray().size <= MAX_PAYLOAD) { "size" }
        val fingerprint = sha("$key\u0000$logicalRevision")
        byFingerprint[fingerprint]?.let { return rows[it] ?: tombstones.getValue(it) }
        return insert(Row(UUID.randomUUID().toString(), 0, fingerprint, sourceEpoch, NotificationWireIdentity.encode(key), logicalRevision, payload, now()))
    }
    @Synchronized private fun waiting(): List<Row> { healthy(); return bySequence.values.map(rows::getValue).filter { it.acknowledgedHash == null } }
    @Synchronized private fun adopt(row: Row) { healthy(); if (row.fingerprint !in byFingerprint) insert(row) }
    fun moveWaiting(successor: NotificationRetentionStore) {
        waiting().forEach(successor::adopt)
        directory.deleteRecursively()
    }
    private fun insert(value: Row): Row {
        check(rows.size < maximumRecords) { "space" }
        val row = value.copy(sequence = increment(sequence))
        val nextRevision = increment(revision)
        val sealed = sealRow(row, nextRevision)
        check(liveBytes + sealed.size <= maximumBytes) { "space" }
        if (row.sequence > reservedThrough) {
            val end = sequence + minOf(SEQUENCE_BATCH, Long.MAX_VALUE - sequence)
            persistMeta(end)
            reservedThrough = end
        }
        write(row.id + ".row", sealed)
        sequence = row.sequence; revision = nextRevision
        rows[row.id] = row; lengths[row.id] = sealed.size.toLong()
        liveBytes += sealed.size
        bySequence[row.sequence] = row.id; byFingerprint[row.fingerprint] = row.id
        return row
    }
    @Synchronized fun row(id: String, recordRevision: String = "1"): Row {
        healthy(); uuid(id); check(recordRevision == "1") { "stale_action" }
        return rows[id] ?: tombstones[id] ?: error("not_found")
    }
    @Synchronized fun suppression(id: String, state: String) {
        require(state in SUPPRESSION) { "invalid" }; val old = row(id)
        if (!old.deleted && old.suppression != state) replace(old.copy(suppression = state))
    }
    @Synchronized fun acknowledge(id: String, expectedHash: String, projection: (String) -> String) {
        hashValue(expectedHash); val old = row(id); check(!old.deleted) { "not_found" }
        check(sha(projection(old.payload)) == expectedHash) { "stale_action" }
        if (old.acknowledgedHash != expectedHash) replace(old.copy(acknowledgedHash = expectedHash))
    }
    @Synchronized fun delete(id: String): Boolean {
        val old = row(id); if (old.deleted) return false
        tombstones[id] = old.copy(deleted = true, payload = "", sourceKey = "", sourceEpoch = "", acknowledgedHash = null)
        trimTombstones()
        revision = increment(revision)
        persistMeta()
        rows.remove(id); bySequence.remove(old.sequence); summaryHashes.remove(id)
        liveBytes -= lengths.remove(id)!!
        val file = File(directory, "$id.row")
        try {
            check(file.delete() || !file.exists()) { "unavailable" }
            syncDirectory(directory)
        } catch (error: Exception) { failed = true; retryAt = now() + 5000; throw error }
        return true
    }
    @Synchronized fun page(limit: Int, cursor: String?): Pair<List<Row>, String?> {
        healthy(); require(limit in 1..50) { "invalid" }
        val parts = cursor?.split(':')
        val cutoff: Long; val after: Long
        if (parts == null) { cutoff = sequence; after = 0 }
        else { require(parts.size == 3 && parts[0] == epoch) { "expired" }; cutoff = decimal(parts[1]); after = decimal(parts[2]); require(cutoff <= sequence && after <= cutoff) { "invalid" } }
        val selected = ArrayList<Row>(limit)
        var bytes = 0
        for (id in bySequence.subMap(after, false, cutoff, true).values) {
            val row = rows.getValue(id)
            val size = row.payload.toByteArray().size * 2 + 2048
            if (selected.size == limit || bytes + size > 450 * 1024) {
                check(selected.isNotEmpty()) { "size" }
                return selected to "$epoch:$cutoff:${selected.last().sequence}"
            }
            bytes += size
            selected.add(row)
        }
        return selected to null
    }
    @Synchronized fun summary(projection: (String) -> String = { it }, projectionKey: String? = null): Triple<Long, Int, Int> {
        healthy()
        if (projectionKey == null || projectionKey != summaryProjectionKey) {
            summaryHashes.clear(); summaryProjectionKey = projectionKey; lastSummary = null
        } else {
            lastSummary?.takeIf { it.first == revision }?.let { return it }
        }
        val unacknowledged = rows.values.count { row ->
            row.acknowledgedHash == null || row.acknowledgedHash !=
                summaryHashes.getOrPut(row.id) { sha(projection(row.payload)) }
        }
        return Triple(revision, rows.size, unacknowledged).also { lastSummary = it }
    }
    @Synchronized fun confirmWritable() { healthy(); persistMeta() }
    @Synchronized fun archiveRevision(): String { healthy(); return revision.toString() }
    @Synchronized fun sequence(): String { healthy(); return sequence.toString() }
    @Synchronized fun containsPending(key: String, logicalRevision: String): Boolean {
        val id = byFingerprint[sha("$key\u0000$logicalRevision")] ?: return false
        return rows[id]?.suppression == "pending"
    }
    private fun replace(row: Row) {
        val nextRevision = increment(revision)
        val bytes = sealRow(row, nextRevision)
        val total = liveBytes - lengths.getValue(row.id) + bytes.size
        check(total <= maximumBytes) { "space" }
        write(row.id + ".row", bytes)
        revision = nextRevision
        rows[row.id] = row; lengths[row.id] = bytes.size.toLong(); liveBytes = total
    }
    private fun sealRow(row: Row, updated: Long): ByteArray {
        val data = row.json().put("archiveRevision", updated.toString())
        return cipher.seal(row.id + ".row", data.toString().toByteArray()).also { check(it.size <= MAX_ROW_FILE) { "size" } }
    }
    private fun trimTombstones() {
        if (tombstones.size <= MAX_TOMBSTONES) return
        val active = currentRevisions()
        val expired = tombstones.values.sortedWith(compareByDescending<Row> { it.logicalRevision in active }
            .thenByDescending { it.sequence }).drop(MAX_TOMBSTONES)
        expired.forEach { tombstones.remove(it.id); byFingerprint.remove(it.fingerprint) }
    }
    private fun persistMeta(reservation: Long = reservedThrough) = write(META, cipher.seal(META, JSONObject().put("version", 1).put("epoch", epoch)
        .put("sequence", reservation.toString()).put("issued", sequence.toString()).put("revision", revision.toString())
        .put("deleted", JSONArray(tombstones.values.map {
            JSONArray(listOf(it.id, it.sequence.toString(), it.fingerprint, it.logicalRevision, it.at))
        })).put("policies", JSONArray(policies.values.map { it.json() })).toString().toByteArray()))
    private fun read(name: String, maximum: Int, length: Long = File(directory, name).length()): JSONObject {
        check(length in 1..maximum.toLong()) { "corrupt" }
        val bytes = ByteArray(length.toInt())
        File(directory, name).inputStream().use { stream ->
            java.io.DataInputStream(stream).readFully(bytes)
            check(stream.read() == -1) { "corrupt" }
        }
        return JSONObject(String(cipher.open(name, bytes), Charsets.UTF_8))
    }
    private fun write(name: String, bytes: ByteArray) {
        healthy(); val temp = File(directory, "$name.tmp")
        try {
            FileOutputStream(temp).use { it.write(bytes); it.fd.sync() }
            temp.setReadable(false, false); temp.setReadable(true, true); temp.setWritable(false, false); temp.setWritable(true, true)
            Files.move(temp.toPath(), File(directory, name).toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            syncDirectory(directory)
        } catch (e: Exception) { failed = true; retryAt = now() + 5000; throw IllegalStateException("unavailable", e) }
        finally { temp.delete() }
    }
    private fun healthy() {
        if (!failed) return
        check(now() >= retryAt) { "unavailable" }
        retryAt = now() + 5000
        check(File(directory, META).isFile) { "corrupt" }
        val reopened = NotificationRetentionStore(directory, cipher, syncDirectory, maximumBytes, maximumRecords, now, currentRevisions)
        check(reopened.epoch == epoch) { "corrupt" }
        syncDirectory(directory)
        policies.clear(); policies.putAll(reopened.policies)
        rows.clear(); rows.putAll(reopened.rows)
        tombstones.clear(); tombstones.putAll(reopened.tombstones)
        lengths.clear(); lengths.putAll(reopened.lengths); liveBytes = reopened.liveBytes
        bySequence.clear(); bySequence.putAll(reopened.bySequence)
        byFingerprint.clear(); byFingerprint.putAll(reopened.byFingerprint)
        summaryHashes.clear(); lastSummary = null
        sequence = reopened.sequence; reservedThrough = reopened.reservedThrough; revision = reopened.revision
        failed = false
    }
    companion object {
        private const val META = "meta.enc"
        private const val SEQUENCE_BATCH = 64L
        private val EPOCH_FORMAT = Regex("[0-9a-f]{32}")
        private const val MAX_TOMBSTONES = 10_000
        private const val MAX_ROW_FILE = 256 * 1024
        const val MAX_PAYLOAD = 32 * 1024
        val MODES = setOf("both", "phoneOnly", "macOnly")
        val SUPPRESSION = setOf("pending", "suppressed", "alreadyAbsent", "notClearable", "stale", "failed")
        fun folder(base: File, pairing: String, profile: String) = File(File(base, "notification-retention-v1"), sha("$pairing\u0000$profile"))
        fun sha(value: String): String = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(value.toByteArray()))
        fun uuid(value: String): String { require(UUID.fromString(value).toString() == value) { "invalid" }; return value }
        fun decimal(value: String): Long { require(value.length in 1..19 && (value.length == 1 || value[0] != '0') && value.all { it in '0'..'9' }) { "invalid" }; return value.toLongOrNull()?.takeIf { it >= 0 } ?: error("invalid") }
        fun packageName(value: String): String { require(value.toByteArray().size in 1..255 && (value == "android" || value.matches(Regex("[A-Za-z0-9_]+(?:\\.[A-Za-z0-9_]+)+")))) { "invalid" }; return value }
        private fun hashValue(value: String): String { require(value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }) { "invalid" }; return value }
        private fun increment(value: Long): Long { check(value < Long.MAX_VALUE) { "space" }; return value + 1 }
    }
}
