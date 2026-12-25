package local.androidrelay.companion.sharing

import java.util.UUID

internal interface PhoneMediaSource : AutoCloseable {
    val size: Long
    val mime: String
    val revision: String
    fun verifyRead(): Boolean = current()
    fun current(): Boolean
    fun read(offset: Long, length: Int): ByteArray
}

internal class PhoneMediaLeaseStore(private val onActivity: () -> Unit = {}, private val now: () -> Long = { System.nanoTime() / 1_000_000 }) {
    data class Lease(val id: String, val size: Long, val mime: String, val revision: String)
    private data class Entry(val lease: Lease, val owner: String, val source: PhoneMediaSource,
        val authorized: () -> Boolean, @Volatile var expires: Long, var unregister: (() -> Unit)? = null)
    private val lock = Any()
    private val entries = LinkedHashMap<String, Entry>()
    private val canceled = LinkedHashMap<Pair<String, String>, Long>()
    private var closed = false
    val hasLive: Boolean get() = synchronized(lock) { entries.isNotEmpty() }
    fun open(owner: String, source: PhoneMediaSource, id: String = UUID.randomUUID().toString(), authorized: () -> Boolean): Lease {
        sweep()
        try {
            require(UUID.fromString(id).toString() == id.lowercase() && owner.isNotEmpty() && source.size in 1..MAXIMUM_SIZE && source.mime.matches(Regex("(audio|video)/[a-zA-Z0-9.+-]{1,64}")) &&
                source.revision.matches(Regex("[0-9a-f]{64}"))) { "unsupported" }
            check(authorized() && source.current()) { "permission" }
            val lease = Lease(id, source.size, source.mime, source.revision)
            synchronized(lock) {
                check(!closed) { "permission" }
                check(owner to id !in canceled) { "permission" }
                check(id !in entries && entries.size < 2) { "busy" }
                entries[id] = Entry(lease, owner, source, authorized, Math.addExact(now(), 120_000))
            }
            onActivity(); return lease
        } catch (error: Exception) { runCatching { source.close() }; throw error }
    }
    fun attach(id: String, owner: String, unregister: () -> Unit) {
        val attached = synchronized(lock) {
            val entry = entries[id]?.takeIf { it.owner == owner }
            if (entry == null) false else { entry.unregister = unregister; true }
        }
        if (!attached) unregister()
    }
    fun read(id: String, owner: String, revision: String, offset: Long, length: Int): ByteArray {
        require(offset >= 0 && length in 1..MAXIMUM_READ) { "invalid" }
        val entry = synchronized(lock) { entries[id]?.takeIf { it.owner == owner && it.lease.revision == revision } } ?: error("permission")
        try {
            check(now() < entry.expires && entry.authorized()) { "permission" }
            check(entry.source.current()) { "content_changed" }
            require(offset <= entry.lease.size) { "invalid" }
            val count = minOf(length.toLong(), entry.lease.size - offset).toInt()
            val bytes = if (count == 0) byteArrayOf() else entry.source.read(offset, count)
            check(bytes.size == count && entry.source.verifyRead()) { "content_changed" }
            check(entry.authorized()) { "permission" }
            synchronized(lock) {
                check(entries[id] === entry) { "permission" }
                entry.expires = Math.addExact(now(), 120_000)
            }
            return bytes
        } catch (error: Exception) { close(id, owner); throw error }
    }
    fun close(id: String, owner: String) {
        val old = synchronized(lock) {
            canceled[owner to id] = Math.addExact(now(), 180_000)
            while (canceled.size > 128) canceled.remove(canceled.keys.first())
            entries[id]?.takeIf { it.owner == owner }?.also { entries.remove(id) }
        }
        old?.let(::dispose)
        onActivity()
    }
    fun retire(owner: String) {
        val old = synchronized(lock) { entries.values.filter { it.owner == owner }.also { values -> values.forEach { entries.remove(it.lease.id) } } }
        old.forEach(::dispose)
        onActivity()
    }
    fun closeAll() {
        val old = synchronized(lock) { entries.values.toList().also { closed = true; entries.clear(); canceled.clear() } }
        old.forEach(::dispose)
        onActivity()
    }
    fun sweep() {
        val candidates = synchronized(lock) { entries.values.toList() }
        val expired = candidates.map { it to !runCatching(it.authorized).getOrDefault(false) }
        val old = synchronized(lock) {
            canceled.entries.removeAll { now() >= it.value }
            expired.filter { (entry, revoked) -> entries[entry.lease.id] === entry && (revoked || now() >= entry.expires) }.map { it.first }
                .also { values -> values.forEach { entries.remove(it.lease.id) } }
        }
        old.forEach(::dispose)
        onActivity()
    }
    private fun dispose(entry: Entry) { runCatching { entry.source.close() }; runCatching { entry.unregister?.invoke() } }
    companion object { const val MAXIMUM_READ = 32_768; const val MAXIMUM_SIZE = 8_589_934_592L }
}
