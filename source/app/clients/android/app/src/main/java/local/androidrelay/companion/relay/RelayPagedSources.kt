package local.androidrelay.companion.relay

import android.content.Context
import android.os.SystemClock
import local.androidrelay.companion.protocolv2.*
import java.util.Base64

typealias RelayProviderReadRegistration = (String, () -> Unit) -> (() -> Unit)

object RelayPagedSources {
    interface Reader {
        val domain: V2Domain
        fun domain(query: Map<String, Any?>): V2Domain = domain
        fun authorize(context: Context, query: Map<String, Any?>)
        fun freeze(context: Context, query: Map<String, Any?>, read: RelayPageRead): List<Map<String, Any?>>
    }
    private val readers = java.util.concurrent.ConcurrentHashMap<String, Reader>()
    private val pages = RelayPageStore(now = SystemClock::elapsedRealtime)
    val available get() = readers.isNotEmpty()
    fun register(action: String, reader: Reader) { check(readers.putIfAbsent(action, reader) == null) }
    fun page(context: Context, pairingID: String, action: String, request: V2PageRequest,
             registerRead: RelayProviderReadRegistration? = null,
             decorate: ((List<Map<String, Any?>>) -> List<Map<String, Any?>>)? = null): V2Page {
        val reader = readers[action] ?: error("unsupported_operation")
        require(reader.domain(request.query) == request.domain) { "invalid" }
        reader.authorize(context, request.query)
        return pages.page(pairingID, action, request) {
            val observation = RelayObservations.begin(reader.domain(request.query))
            RelayPageRead(request.requestID, registerRead).use { read ->
                try {
                    read.check()
                    val rows = reader.freeze(context, request.query, read)
                    observation to (decorate?.invoke(rows) ?: rows).also { read.check() }
                }
                catch (error: Exception) { read.check(); throw error }
            }
        }
    }
    fun retire(pairingID: String) { pages.retire(pairingID) }
    fun invalidate(action: String, domain: V2Domain? = null) { pages.invalidate(action, domain) }
    fun trimMemory() { pages.invalidate(null) }
}

internal abstract class RelayFrozenPageItems : AbstractList<Map<String, Any?>>() {
    abstract val retainedBytes: Int
    abstract fun minimumEncodedBytes(index: Int): Int
}

internal class RelayPageStore(
    private val encodePage: (V2Page, Int) -> ByteArray = V2Paging::encode,
    private val now: () -> Long
) {
    private data class Frozen(val pairing: String, val action: String, val query: ByteArray, var at: Long,
        val id: String, val observation: V2Observation, val items: List<Map<String, Any?>>, val bytes: Int,
        val itemBytes: IntArray, val catalogView: String?,
        var completed: Boolean = false,
        val cursors: MutableMap<Int, String> = linkedMapOf())
    private data class Cursor(val snapshot: Frozen, val position: Int)
    private val snapshots = mutableListOf<Frozen>()
    private val cursors = mutableMapOf<String, Cursor>()
    private var generation = 0L
    private val actionGenerations = mutableMapOf<Pair<String, V2Domain>, Long>()
    private val pairingGenerations = mutableMapOf<String, Long>()
    private fun epoch(pairing: String, action: String, domain: V2Domain) = Triple(generation,
        actionGenerations.getOrPut(action to domain) { 0L }, pairingGenerations[pairing] ?: 0L)
    private val pending = mutableMapOf<String, Int>()
    private val expiry = java.util.concurrent.ScheduledThreadPoolExecutor(1) { task ->
        Thread(task, "relay-page-retention").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }
    private var sweep: java.util.concurrent.ScheduledFuture<*>? = null
    @Synchronized fun retainedCount(): Int = snapshots.size
    @Synchronized private fun expire() {
        snapshots.removeAll { now() - it.at !in 0 until 120_000 }
        cursors.entries.removeAll { it.value.snapshot !in snapshots }
        scheduleExpiry()
    }
    private fun scheduleExpiry() {
        sweep?.cancel(false); sweep = null
        snapshots.minOfOrNull { it.at }?.let { first ->
            sweep = expiry.schedule({ expire() }, maxOf(1, first + 120_000 - now()), java.util.concurrent.TimeUnit.MILLISECONDS)
        }
    }
    private fun evictCompleted(pairingID: String? = null): Boolean {
        val completed = snapshots.firstOrNull { it.completed && (pairingID == null || it.pairing == pairingID) } ?: return false
        snapshots.remove(completed)
        cursors.entries.removeAll { it.value.snapshot === completed }
        scheduleExpiry()
        return true
    }
    @Synchronized fun invalidate(action: String?, domain: V2Domain? = null) {
        fun matches(source: String, kind: V2Domain) = action == null || action == source && (domain == null || domain == kind)
        if (action == null) { generation++; actionGenerations.clear() }
        else actionGenerations.replaceAll { (source, kind), value -> if (matches(source, kind)) value + 1 else value }
        snapshots.removeAll { matches(it.action, it.observation.domain) }
        cursors.entries.removeAll { it.value.snapshot !in snapshots }
        scheduleExpiry()
    }
    @Synchronized fun retire(pairingID: String) {
        if (pairingID in pending) pairingGenerations[pairingID] = (pairingGenerations[pairingID] ?: 0L) + 1
        snapshots.removeAll { it.pairing == pairingID }; cursors.entries.removeAll { it.value.snapshot.pairing == pairingID }
        scheduleExpiry()
    }
    fun page(pairingID: String, action: String, request: V2PageRequest,
        freeze: () -> Pair<V2Observation, List<Map<String, Any?>>>): V2Page {
        val query = V2JSON.encodeObject(request.query)
        val view = (request.query["catalogView"] as? String)?.takeIf { action == "recent" && it.isNotEmpty() }
        val (reservedGeneration, replaced) = synchronized(this) {
            snapshots.removeAll { now() - it.at !in 0 until 120_000 }
            cursors.entries.removeAll { it.value.snapshot !in snapshots }
            if (request.cursor != null) {
                val cursor = cursors[request.cursor] ?: error("cursor_expired")
                val snapshot = cursor.snapshot
                require(snapshot.pairing == pairingID && snapshot.action == action && snapshot.observation.domain == request.domain &&
                    snapshot.query.contentEquals(query)) { "invalid" }
                return assemble(snapshot, cursor.position, request).also {
                    snapshot.at = now(); scheduleExpiry()
                }
            }
            val previous = if (view == null) emptySet() else snapshots.filter {
                it.pairing == pairingID && it.action == action && it.observation.domain == request.domain &&
                    it.catalogView == view && it.id != request.query["retainedSnapshot"]
            }.mapTo(mutableSetOf()) { it.id }
            while (snapshots.count { it.pairing == pairingID && it.id !in previous } + (pending[pairingID] ?: 0) >= 8) {
                if (!evictCompleted(pairingID)) throw RelayRefusal(RelayRefusalReason.PAGE_COUNT)
            }
            pending[pairingID] = (pending[pairingID] ?: 0) + 1
            epoch(pairingID, action, request.domain) to previous
        }
        try {
            val (observation, original) = freeze()
            require(observation.domain == request.domain)
            var size = 0
            val itemBytes = IntArray(original.size)
            val items = if (original is RelayFrozenPageItems) {
                size = original.retainedBytes
                original.indices.forEach { itemBytes[it] = original.minimumEncodedBytes(it) }
                original
            } else original.mapIndexed { index, item ->
                    val encoded = V2JSON.encodeObject(item)
                    itemBytes[index] = encoded.size
                    size += encoded.size
                    if (size > 32 * 1024 * 1024) throw RelayRefusal(RelayRefusalReason.PAGE_MEMORY, V2ErrorCode.SIZE)
                    V2JSON.parse(encoded)
                }
            return synchronized(this) {
                check(reservedGeneration == epoch(pairingID, action, request.domain)) { "source_changed" }
                fun retainedBytes(pairing: String? = null) = snapshots.sumOf {
                    if (it.id !in replaced && (pairing == null || it.pairing == pairing)) it.bytes else 0
                }
                while (retainedBytes(pairingID) + size > 32 * 1024 * 1024) {
                    if (!evictCompleted(pairingID)) throw RelayRefusal(RelayRefusalReason.PAGE_MEMORY)
                }
                while (retainedBytes() + size > 64 * 1024 * 1024) {
                    if (!evictCompleted()) throw RelayRefusal(RelayRefusalReason.PAGE_MEMORY)
                }
                val snapshot = Frozen(pairingID, action, query, now(), V2Bytes.hex(V2KeySchedule.freshNonce().copyOf(16)), observation, items, size, itemBytes, view)
                assemble(snapshot, 0, request).also {
                    if (replaced.isNotEmpty()) {
                        snapshots.removeAll { it.id in replaced }
                        cursors.entries.removeAll { it.value.snapshot.id in replaced }
                    }
                    if (snapshot.cursors.isNotEmpty()) snapshots.add(snapshot)
                    if (replaced.isNotEmpty() || snapshot.cursors.isNotEmpty()) scheduleExpiry()
                }
            }
        } finally {
            synchronized(this) {
                val left = pending.getValue(pairingID) - 1
                if (left == 0) {
                    pending.remove(pairingID)
                    pairingGenerations.remove(pairingID)
                } else pending[pairingID] = left
            }
        }
    }
    private fun assemble(snapshot: Frozen, position: Int, request: V2PageRequest): V2Page {
        val observation = snapshot.observation.copy(ageAtSendMs = (now() - snapshot.observation.observedElapsedMs).coerceAtLeast(0))
        fun cursor(at: Int): String = snapshot.cursors.getOrPut(at) {
            Base64.getUrlEncoder().withoutPadding().encodeToString(V2KeySchedule.freshNonce()).also { cursors[it] = Cursor(snapshot, at) }
        }
        fun candidate(end: Int) = V2Page(requestID = request.requestID, observation = observation,
            snapshotID = snapshot.id, items = snapshot.items.subList(position, end), complete = end == snapshot.items.size,
            nextCursor = if (end == snapshot.items.size) null else snapshot.cursors[end] ?: "A".repeat(43))
        var sizeFailure: Exception? = null
        fun fits(end: Int): Boolean {
            val fits = try {
                val next = candidate(end)
                require(encodePage(next, request.budgetBytes.toInt()).size <= request.budgetBytes - 32) { "size" }
                true
            }
            catch (error: Exception) {
                sizeFailure = error
                false
            }
            return fits
        }
        var maximum = position; var itemBytes = 0L
        while (maximum < snapshot.items.size && maximum - position < 1000) {
            val nextBytes = itemBytes + snapshot.itemBytes[maximum] + if (maximum == position) 0 else 1
            if (nextBytes > request.budgetBytes - 32) break
            itemBytes = nextBytes; maximum++
        }
        val end = if (position == snapshot.items.size) position else if (maximum == position) {
            throw IllegalArgumentException("size")
        } else if (fits(maximum)) maximum else {
            var low = position + 1; var high = maximum - 1; var best: Int? = null
            while (low <= high) {
                val middle = low + (high - low) / 2
                if (fits(middle)) { best = middle; low = middle + 1 }
                else high = middle - 1
            }
            best ?: throw IllegalArgumentException("size", sizeFailure)
        }
        return candidate(end).let { if (it.complete) it else it.copy(nextCursor = cursor(end)) }
            .also { if (it.complete) snapshot.completed = true }
    }
}

class RelayPageRead internal constructor(requestID: String? = null,
    registerRead: RelayProviderReadRegistration? = null) : AutoCloseable {
    val cancellation = android.os.CancellationSignal()
    private val cancelled = java.util.concurrent.atomic.AtomicBoolean()
    private val unregister = registerRead?.invoke(checkNotNull(requestID), ::cancel)
    fun cancel() { cancelled.set(true); cancellation.cancel() }
    fun check() {
        if (cancelled.get() || cancellation.isCanceled)
            throw RelayRefusal(RelayRefusalReason.PAGE_DEADLINE, V2ErrorCode.EXPIRED)
    }
    override fun close() { unregister?.invoke() }
}
