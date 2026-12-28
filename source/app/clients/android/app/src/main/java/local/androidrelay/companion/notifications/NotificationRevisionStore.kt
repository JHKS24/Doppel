package local.androidrelay.companion.notifications

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileDescriptor
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import local.androidrelay.companion.protocolv2.V2Bytes
import java.security.MessageDigest

internal class NotificationRevisionStore(private val file: File,
    private val sync: (FileDescriptor) -> Unit = { it.sync() },
    private val didWrite: (Int) -> Unit = {},
    first: Long = 0,
) {
    private data class Entry(val hash: String, val revision: Long, val incoming: String? = null, val since: Long = revision)
    private var sequence = first
    private val entries = linkedMapOf<String, Entry>()
    private var journal = false
    private var snapshotBytes = 0
    private var healthy = true

    init {
        if (file.exists()) {
            check(file.length() <= MAX_BYTES) { "size" }
            val bytes = file.readBytes()
            val text = bytes.toString(Charsets.UTF_8)
            val first = text.substringBefore('\n')
            val root = JSONObject(first)
            val version = root.getInt("version")
            check(version in 1..2) { "invalid" }
            sequence = root.getLong("sequence")
            check(sequence >= 0) { "invalid" }
            readEntries(root.getJSONObject("entries"))
            journal = version == 2
            if (journal) {
                check(text.contains('\n')) { "invalid" }
                snapshotBytes = first.toByteArray(Charsets.UTF_8).size + 1
                val completeLength = bytes.indexOfLast { it == 10.toByte() } + 1
                text.substring(0, text.lastIndexOf('\n')).split('\n').drop(1).forEach { line ->
                    val change = JSONObject(line)
                    val next = change.getLong("sequence")
                    val put = change.getJSONObject("put")
                    val removed = change.getJSONArray("remove")
                    check(next == sequence || (sequence < Long.MAX_VALUE && next == sequence + 1)) { "invalid" }
                    check((put.length() == 0 && next == sequence) || (put.length() == 1 && next == sequence + 1 && removed.length() == 0)) { "invalid" }
                    sequence = next
                    for (index in 0 until removed.length()) {
                        val id = removed.getString(index); check(isHash(id)) { "invalid" }; entries.remove(id)
                    }
                    readEntries(put)
                }
                if (completeLength < bytes.size) RandomAccessFile(file, "rw").use { it.setLength(completeLength.toLong()); it.fd.sync() }
            }
        }
    }
    private fun readEntries(rows: JSONObject) {
        check(rows.length() <= MAX_ENTRIES) { "size" }
        rows.keys().forEach { key ->
            val row = rows.getJSONObject(key)
            val hash = row.getString("hash"); val revision = row.getLong("revision")
            val incoming = row.optString("incoming").takeIf { it.isNotEmpty() }; val since = row.optLong("since", revision)
            check(isHash(key) && isHash(hash) && revision in 1..sequence && since in 1..revision && (incoming == null || isHash(incoming))) { "invalid" }
            entries[key] = Entry(hash, revision, incoming, since)
        }
        check(entries.size <= MAX_ENTRIES) { "size" }
    }
    @Synchronized fun revision(key: String, contentHash: String, incomingHash: String? = null, replied: Boolean = false): String {
        check(healthy) { "storage" }; check(isHash(contentHash)) { "invalid" }
        val id = hash(key)
        val previous = entries[id]
        previous?.takeIf { it.hash == contentHash }?.let { return it.revision.toString() }
        check(entries.size < MAX_ENTRIES || entries.containsKey(id)) { "size" }
        check(sequence < Long.MAX_VALUE) { "size" }
        val since = previous?.since?.takeIf { incomingHash != null && previous.incoming == incomingHash && (replied || it != previous.revision) }
        commit(sequence + 1, mapOf(id to Entry(contentHash, sequence + 1, incomingHash, since ?: (sequence + 1))), emptySet())
        return sequence.toString()
    }
    @Synchronized fun incoming(key: String, revision: String): String? = entries[hash(key)]
        ?.takeIf { it.revision.toString() == revision && it.since != it.revision }?.since?.toString()
    @Synchronized fun forget(key: String) {
        val id = hash(key)
        if (entries.containsKey(id)) commit(sequence, emptyMap(), setOf(id))
    }
    @Synchronized fun retain(keys: Set<String>) {
        val live = keys.map(::hash).toSet()
        val removed = entries.keys.filterNot { it in live }.toSet()
        if (removed.isNotEmpty()) commit(sequence, emptyMap(), removed)
    }
    @Synchronized fun currentRevisions(): Set<String> {
        check(healthy) { "storage" }
        return entries.values.map { it.revision.toString() }.toSet()
    }
    private fun rows(values: Map<String, Entry>) = JSONObject().also { rows ->
        values.forEach { (key, entry) -> rows.put(key, JSONObject().put("hash", entry.hash).put("revision", entry.revision).apply {
            entry.incoming?.let { put("incoming", it) }
            if (entry.since != entry.revision) put("since", entry.since)
        }) }
    }
    private fun commit(nextSequence: Long, put: Map<String, Entry>, removed: Set<String>) {
        check(healthy) { "storage" }
        val delta = (JSONObject().put("sequence", nextSequence).put("put", rows(put))
            .put("remove", JSONArray(removed.toList())).toString() + "\n").toByteArray(Charsets.UTF_8)
        val length = file.length()
        if (journal && length + delta.size <= MAX_BYTES && length - snapshotBytes < maxOf(65_536, snapshotBytes)) {
            RandomAccessFile(file, "rw").use { output ->
                try { output.seek(length); output.write(delta); sync(output.fd) }
                catch (error: Exception) {
                    try { output.setLength(length); output.fd.sync() } catch (_: Exception) { healthy = false }
                    throw error
                }
            }
            didWrite(delta.size)
        } else {
            val next = LinkedHashMap(entries).apply { removed.forEach(::remove); putAll(put) }
            val bytes = (JSONObject().put("version", 2).put("sequence", nextSequence).put("entries", rows(next))
                .toString() + "\n").toByteArray(Charsets.UTF_8)
            check(bytes.size <= MAX_BYTES) { "size" }
            check(file.parentFile?.let { it.isDirectory || it.mkdirs() } == true) { "storage" }
            val temporary = File(file.parentFile, file.name + ".tmp")
            try {
                FileOutputStream(temporary).use { output -> output.write(bytes); sync(output.fd) }
                Files.move(temporary.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            } finally { temporary.delete() }
            journal = true; snapshotBytes = bytes.size
            didWrite(bytes.size)
        }
        removed.forEach(entries::remove); entries.putAll(put); sequence = nextSequence
    }
    companion object {
        private const val MAX_ENTRIES = 10_000
        private const val MAX_BYTES = 4 * 1024 * 1024
        fun open(file: File): NotificationRevisionStore = try { NotificationRevisionStore(file) } catch (error: Exception) {
            if (error is java.io.IOException || !file.renameTo(File(file.path + ".corrupt"))) throw error
            NotificationRevisionStore(file, first = System.currentTimeMillis())
        }
        fun hash(value: String): String = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8)))
        private fun isHash(value: String) = value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }
    }
}
