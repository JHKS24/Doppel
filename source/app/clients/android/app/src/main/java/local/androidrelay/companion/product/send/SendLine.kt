package local.androidrelay.companion.product.send

import android.os.CancellationSignal
import java.io.IOException
import local.androidrelay.companion.product.TransferFailure
import local.androidrelay.companion.product.isStorageFull
import local.androidrelay.companion.sharing.PhotoNumber
import local.androidrelay.companion.sharing.SendEnd
import local.androidrelay.companion.sharing.SendOrder
import local.androidrelay.companion.sharing.SendOrderFiles
import local.androidrelay.companion.sharing.SharingDisabledException

internal data class SendProgress(val kinds: Set<Boolean>, val total: Int, val received: Int, val prepared: Int, val failed: Int,
    val preparing: Boolean, val share: Float) {
    fun message(linked: Boolean) = SendWords.going(kinds, total - failed, received, linked)
}

internal class SendLine(private val files: SendOrderFiles, private val phone: Phone, private val execute: (() -> Unit) -> Unit,
    private val limits: Limits = Limits(), private val listener: Listener, private val cleanup: (() -> Unit) -> Unit = execute) {
    data class Limits(val listed: Int = 200, val copies: Int = 40, val bytes: Long = 300_000_000, val spare: Long = 16L * 1024 * 1024)
    enum class Gate { OPEN, CLOSED, GONE }
    data class Target(val mac: String, val gate: Gate)

    interface Phone {
        fun target(order: SendOrder): Target
        fun copies(): Map<String, Long>
        fun room(): Long
        fun stage(order: SendOrder, index: Int, id: String, to: String, cancellation: CancellationSignal, proceed: () -> Unit, room: (Long) -> Unit, progress: (Float) -> Unit): Long
        fun withdraw(id: String)
        fun release(held: List<String>)
    }

    interface Listener {
        fun ready(news: Ready)
        fun done(order: SendOrder, received: Int, failed: Int, error: Throwable?)
        fun changed()
    }

    class Ready(val order: SendOrder, val sent: List<String>, val waiting: Int, val failed: List<String>, val error: Throwable?)
    data class Batch(val order: String, val photos: Boolean, val mac: String, val ids: List<String>, val received: Int, val preparing: Boolean)
    data class Stopped(val cancelled: Int, val taken: Int, val failed: Int, val photos: Boolean)

    private enum class State { LEFT, READY, RECEIVED, FAILED, DROPPED }
    private class NoRoom : IOException("space")
    private class Cancelled : IOException("cancelled")
    private class Wait(val taken: Int, val disk: Boolean)
    private class Past(var received: Int = 0, var failed: Int = 0, val kinds: MutableSet<Boolean> = HashSet())

    private class Entry(val order: SendOrder) {
        val cancellation = CancellationSignal()
        val states = Array(order.items.size) { State.LEFT }
        val ids = Array(order.items.size) { order.copy(it) }
        val copies = HashMap<Int, Long>()
        var mac = order.destination
        var told = false
        var toldFailed = 0
        var leaving = false
        var error: Throwable? = null
        private val counts = IntArray(State.entries.size).also { it[State.LEFT.ordinal] = order.items.size }
        private val turns = IntArray(order.items.size)
        private val cut = HashSet<Int>()
        private var next = 0
        private val photos by lazy { order.items.withIndex().mapNotNull { (index, item) -> PhotoNumber.idOf(item)?.let { it to index } }.toMap() }

        val live get() = order.items.size - count(State.DROPPED)
        val done get() = count(State.LEFT) + count(State.READY) == 0

        fun count(state: State) = counts[state.ordinal]

        fun set(index: Int, state: State) {
            counts[states[index].ordinal]--
            counts[state.ordinal]++
            states[index] = state
            if (state != State.READY) copies.remove(index)
            if (state == State.LEFT) next = minOf(next, index)
        }

        fun mark(index: Int, end: SendEnd) = when (end) {
            SendEnd.RECEIVED -> set(index, State.RECEIVED)
            SendEnd.FAILED -> set(index, State.FAILED)
            SendEnd.WITHDRAWN -> set(index, State.DROPPED)
            SendEnd.STALE -> again(index)
            SendEnd.CUT -> if (cut.add(index)) again(index) else set(index, State.FAILED)
        }

        private fun again(index: Int) {
            set(index, State.LEFT)
            ids[index] = order.copy(index, ++turns[index])
        }

        fun earlier(index: Int) = (0 until turns[index]).map { order.copy(index, it) }

        fun next(): Int {
            while (states[next] != State.LEFT) next++
            return next
        }

        fun all(state: State) = states.indices.filter { states[it] == state }

        fun drop() = all(State.LEFT).forEach { set(it, State.DROPPED) }

        fun carries(photo: Long) = photos[photo]?.let { states[it] == State.LEFT || states[it] == State.READY } == true
    }

    private val lock = Any()
    private val entries = LinkedHashMap<String, Entry>()
    private val past = HashMap<String, Past>()
    private val full = HashSet<String>()
    private val waits = HashMap<String, Wait>()
    private var taken = 0
    private var loaded = false
    private var filling = false
    private var busy: Entry? = null
    @Volatile private var part = 0f
    @Volatile private var closed = false

    fun restore() = execute {
        synchronized(lock) { load() }
        listener.changed()
        wake()
    }

    fun add(order: SendOrder): Boolean {
        val saved = synchronized(lock) {
            load()
            runCatching { files.add(order) }.isSuccess.also { if (it) entries[order.id] = Entry(order) else free(order.held) }
        }
        listener.changed()
        wake()
        return saved
    }

    fun heldBy(uris: Collection<String>): Set<String> = synchronized(lock) {
        load()
        entries.values.flatMap { it.order.held }.toSet().intersect(uris.toSet())
    }

    fun wake() {
        synchronized(lock) {
            if (filling || entries.values.none { it.count(State.LEFT) > 0 }) return
            filling = true
        }
        execute(::fill)
    }

    fun reopened() { if (closed) wake() }

    fun settled(order: String, index: Int, id: String, end: SendEnd) {
        synchronized(lock) {
            load()
            val entry = entries[order] ?: return
            val state = entry.states.getOrNull(index)
            if (state != State.LEFT && state != State.READY || entry.ids[index] != id) return
            files.note(order, index, end)
            if (index in entry.copies) taken++
            entry.mark(index, end)
            if (entry.leaving) entry.drop()
            review(entry)
        }
        listener.changed()
        wake()
    }

    fun cancel(orders: Collection<String>, finished: (Stopped) -> Unit = {}) {
        val picked = synchronized(lock) {
            load()
            if (orders.none { it in entries }) cleanup { finished(Stopped(0, orders.size, 0, true)) }
            entries.values.filter { !it.leaving && it.order.id in orders }.onEach {
                it.leaving = true
                runCatching { files.stop(it.order.id) }
                it.drop()
            }
        }
        if (picked.isEmpty()) return
        listener.changed()
        cleanup {
            picked.forEach { it.cancellation.cancel() }
            finished(clear(picked))
            listener.changed()
            wake()
        }
    }

    fun batches(): List<Batch> = synchronized(lock) {
        entries.values.filter { !it.leaving && it.live > 0 }.map { entry ->
            val ids = entry.states.indices.filter { entry.states[it] != State.DROPPED && entry.states[it] != State.FAILED }.map(entry.ids::get)
            Batch(entry.order.id, entry.order.feature == PHOTOS, entry.mac, ids, entry.count(State.RECEIVED), !entry.told)
        }
    }

    fun orders(mac: String?): Pair<List<String>, Int> = synchronized(lock) {
        load()
        val now = entries.values.filter { it.mac == mac && !it.leaving }
        now.map { it.order.id } to now.sumOf { it.count(State.LEFT) }
    }

    fun left(order: String): Int = synchronized(lock) {
        load()
        entries[order]?.takeIf { !it.leaving }?.count(State.LEFT) ?: 0
    }

    fun progress(mac: String?): SendProgress? = synchronized(lock) {
        val now = entries.values.filter { it.mac == mac && !it.leaving && it.live > 0 }
        if (now.isEmpty()) return null
        val before = past[mac] ?: Past()
        val received = now.sumOf { it.count(State.RECEIVED) } + before.received
        val prepared = now.sumOf { it.count(State.READY) } + received
        val failed = now.sumOf { it.count(State.FAILED) } + before.failed
        val total = now.sumOf { it.live } + before.received + before.failed
        val moving = if (busy in now) part else 0f
        SendProgress(now.map { it.order.feature == PHOTOS }.toSet() + before.kinds, total, received, prepared, failed, now.any { !it.told },
            ((prepared + received + moving) / (2f * (total - failed).coerceAtLeast(1))).coerceIn(0f, 1f))
    }

    fun carries(mac: String?, photo: Long): Boolean = synchronized(lock) { entries.values.any { it.mac == mac && !it.leaving && it.carries(photo) } }

    fun leaving(id: String): Boolean = synchronized(lock) {
        load()
        entries.values.any { it.leaving && id in it.ids }
    }

    private fun load() {
        if (loaded) return
        loaded = true
        val copies = runCatching(phone::copies).getOrDefault(emptyMap())
        val extra = ArrayList<String>()
        val leaving = ArrayList<Entry>()
        for (saved in runCatching(files::all).getOrDefault(emptyList())) {
            if (saved.order.id in entries) continue
            val entry = Entry(saved.order)
            entry.told = true
            saved.marks.forEach { (index, end) -> entry.mark(index, end) }
            for (index in entry.states.indices) {
                extra += entry.earlier(index).filter(copies::containsKey)
                val bytes = copies[entry.ids[index]] ?: continue
                if (entry.states[index] == State.LEFT) {
                    entry.set(index, State.READY)
                    if (bytes > 0) entry.copies[index] = bytes
                } else extra += entry.ids[index]
            }
            if (saved.stopped) { entry.drop(); entry.leaving = true; leaving += entry }
            entries[saved.order.id] = entry
            if (!entry.leaving && entry.done) remove(entry)
        }
        if (extra.isNotEmpty() || leaving.isNotEmpty()) execute {
            extra.forEach { runCatching { phone.withdraw(it) } }
            clear(leaving)
        }
    }

    private fun clear(picked: List<Entry>): Stopped {
        picked.forEach { entry ->
            synchronized(lock) { entry.all(State.READY) }.forEach { index -> runCatching { phone.withdraw(entry.ids[index]) } }
        }
        return synchronized(lock) {
            val result = Stopped(picked.sumOf { it.count(State.DROPPED) }, picked.sumOf { it.count(State.RECEIVED) }, picked.sumOf { it.count(State.READY) },
                picked.all { it.order.feature == PHOTOS })
            picked.forEach { entry ->
                if (entry.count(State.READY) > 0) { entry.leaving = false; entry.told = true } else remove(entry)
            }
            result
        }
    }

    private fun fill() = try { fillAll() } catch (error: Exception) { synchronized(lock) { filling = false } }

    private fun fillAll() {
        var targets = emptyMap<String, Target>()
        while (true) {
            val orders = synchronized(lock) { load(); entries.values.filter { !it.leaving }.map { it.order } }
            if (orders.any { it.id !in targets }) targets = orders.associate { it.id to phone.target(it) }
            val gone = targets.filterValues { it.gate == Gate.GONE }.keys
            if (gone.isNotEmpty()) cancel(gone)
            val next = synchronized(lock) {
                entries.values.forEach { entry -> targets[entry.order.id]?.let { entry.mac = it.mac } }
                pick(targets) ?: run { filling = false; entries.values.filter { !it.told && !it.leaving }.forEach(::tell); null }
            }
            if (next == null) break
            if (!stage(next.first, next.second)) targets = emptyMap()
            listener.changed()
        }
        listener.changed()
    }

    private fun pick(targets: Map<String, Target>): Pair<Entry, Int>? {
        val stopped = HashSet<String>()
        closed = false
        for (entry in entries.values) {
            if (entry.leaving || entry.count(State.LEFT) == 0) continue
            val target = targets[entry.order.id] ?: continue
            if (target.gate != Gate.OPEN) { closed = true; continue }
            if (target.mac in stopped) continue
            if (hasRoom(target.mac)) return entry to entry.next()
            stopped += target.mac
        }
        return null
    }

    private fun hasRoom(mac: String): Boolean {
        val own = entries.values.filter { it.mac == mac }
        val listed = own.sumOf { it.count(State.READY) }
        if (listed >= limits.listed) full += mac else if (listed <= limits.listed / 2) full -= mac
        if (mac in full) return false
        val wait = waits[mac] ?: return true
        val all = entries.values.flatMap { it.copies.values }
        val eased = taken > wait.taken && (wait.disk || all.size <= limits.copies / 2 && all.sum() <= limits.bytes / 2)
        if (!eased && own.any { it.copies.isNotEmpty() }) return false
        waits -= mac
        return true
    }

    private fun admit(mac: String, size: Long) = synchronized(lock) {
        if (entries.values.none { it.mac == mac && it.copies.isNotEmpty() }) return@synchronized
        val all = entries.values.flatMap { it.copies.values }
        val disk = size + limits.spare > phone.room()
        if (!disk && size > 0 && all.size < limits.copies && all.sum() + size <= limits.bytes) return@synchronized
        waits[mac] = Wait(taken, disk)
        throw NoRoom()
    }

    private fun stage(entry: Entry, index: Int): Boolean {
        val (mac, id) = synchronized(lock) { busy = entry; part = 0f; entry.mac to entry.ids[index] }
        val result = runCatching {
            phone.stage(entry.order, index, id, mac, entry.cancellation, { synchronized(lock) { if (entry.states[index] != State.LEFT) throw Cancelled() } }, { admit(mac, it) }) { part = it }
        }
        val error = result.exceptionOrNull()
        val open = error !is SharingDisabledException || phone.target(entry.order).gate == Gate.OPEN
        val orphan = synchronized(lock) {
            busy = null
            part = 0f
            val state = entry.states[index]
            if (state == State.LEFT && entry.ids[index] == id) when {
                error == null -> {
                    entry.set(index, State.READY)
                    if (result.getOrThrow() > 0) entry.copies[index] = result.getOrThrow()
                    review(entry)
                }
                error is NoRoom || !open -> Unit
                error.isStorageFull() && entries.values.any { it.mac == mac && it.copies.isNotEmpty() } -> waits[mac] = Wait(taken, true)
                else -> {
                    val end = if (error is TransferFailure && error.reason == "source_changed") SendEnd.CUT else SendEnd.FAILED
                    runCatching { files.note(entry.order.id, index, end) }
                    entry.mark(index, end)
                    if (entry.states[index] == State.FAILED && entry.error == null) entry.error = error
                    review(entry)
                }
            }
            error == null && state == State.DROPPED
        }
        if (orphan) runCatching { phone.withdraw(id) }
        return open
    }

    private fun review(entry: Entry) {
        if (entry.leaving) return
        if (!entry.told && entry.count(State.LEFT) == 0) tell(entry)
        if (!entry.done) return
        val failed = entry.count(State.FAILED)
        past.getOrPut(entry.mac, ::Past).run {
            received += entry.count(State.RECEIVED)
            this.failed += failed
            if (entry.live > failed) kinds += entry.order.feature == PHOTOS
        }
        remove(entry)
        listener.done(entry.order, entry.count(State.RECEIVED), failed - entry.toldFailed, entry.error)
    }

    private fun tell(entry: Entry) {
        entry.told = true
        entry.toldFailed = entry.count(State.FAILED)
        val sent = entry.states.indices.filter { it in entry.copies || entry.states[it] == State.RECEIVED }.map(entry.ids::get)
        val waiting = entry.live - entry.toldFailed - sent.size
        listener.ready(Ready(entry.order, sent, waiting, entry.all(State.FAILED).map(entry.order.items::get), entry.error))
        entry.error = null
    }

    private fun remove(entry: Entry) {
        entries -= entry.order.id
        files.remove(entry.order.id)
        if (entries.values.none { it.mac == entry.mac && !it.leaving }) past -= entry.mac
        free(entry.order.held)
    }

    private fun free(held: List<String>) {
        val free = held - entries.values.flatMap { it.order.held }.toSet()
        if (free.isNotEmpty()) execute { phone.release(free) }
    }

    companion object { const val PHOTOS = "photos" }
}
