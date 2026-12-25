package local.androidrelay.companion.maccontrol

data class MacTrackpadInput(val token: String, val operation: String, val dx: Double? = null, val dy: Double? = null,
    val button: String? = null, val down: Boolean? = null, val phase: String? = null) {
    fun valid(): Boolean {
        if (!token.matches(Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"))) return false
        return when (operation) {
            "move", "scroll" -> dx != null && dy != null && dx.isFinite() && dy.isFinite() && kotlin.math.abs(dx) <= 4096 && kotlin.math.abs(dy) <= 4096 &&
                button == null && down == null && (if (operation == "scroll") phase in setOf("begin", "change", "end") else phase == null) && (phase != "end" || dx == 0.0 && dy == 0.0)
            "button" -> button in setOf("left", "right") && down != null && dx == null && dy == null && phase == null
            "click" -> button in setOf("left", "right") && down == null && dx == null && dy == null && phase == null
            "begin", "heartbeat", "cancel", "end" -> dx == null && dy == null && button == null && down == null && phase == null
            else -> false
        }
    }
}

object MacTrackpadDeliveryPolicy {
    const val LIMIT = 64
    const val RESPONSE_MILLISECONDS = 1500L
    const val REQUEST_MILLISECONDS = 3000L
    fun mayEnqueue(input: MacTrackpadInput?, pendingCount: Int): Boolean = pendingCount < 64 ||
        pendingCount < 66 && input?.operation in setOf("cancel", "end")
}

class MacTrackpadAdmission(
    private val deadline: Long,
    private val now: () -> Long,
    private val admitted: () -> Unit,
    private val failed: () -> Unit,
) {
    private val started = java.util.concurrent.atomic.AtomicBoolean()
    private val finished = java.util.concurrent.atomic.AtomicBoolean()
    val live get() = !finished.get() && now() < deadline
    fun revoke() { finished.set(true) }
    fun commit(write: () -> Boolean): Boolean {
        if (!started.compareAndSet(false, true)) return true
        if (!live) { fail(); return true }
        return try {
            val accepted = write()
            if (finished.compareAndSet(false, true)) { if (accepted) admitted() else failed() }
            accepted
        } catch (error: Exception) { fail(); throw error }
    }
    internal fun tryCommit(write: () -> Int): Int {
        if (!started.compareAndSet(false, true)) return 0
        if (!live) { fail(); return 0 }
        return try {
            val result = write()
            if (result == -3) started.set(false)
            else if (finished.compareAndSet(false, true)) { if (result == 0) admitted() else failed() }
            result
        } catch (error: Exception) { fail(); throw error }
    }
    fun fail() { if (finished.compareAndSet(false, true)) failed() }
}

internal class MacTrackpadDelivery(
    private val now: () -> Long,
    private val wallNow: () -> Long,
    private val schedule: (Long, () -> Unit) -> (() -> Unit),
    private val dispatch: (() -> Unit) -> Unit,
    private val blocked: () -> Boolean = { false },
    private val changed: () -> Unit = {},
    private val send: (String, MacTrackpadInput, Long, MacTrackpadAdmission) -> Boolean,
) {
    private class Entry(var input: MacTrackpadInput, val at: Long, val expiry: Long,
        val replies: MutableList<(MacControlReply?) -> Unit>) {
        val id = java.util.UUID.randomUUID().toString()
        var cancelTimeout: (() -> Unit)? = null
        var admission: MacTrackpadAdmission? = null
        var admitted = false
    }
    private val queued = java.util.ArrayDeque<Entry>()
    private val flights = linkedMapOf<String, Entry>()
    private val owners = linkedSetOf<String>()
    private var waiting: Entry? = null
    private var draining = false
    private var retiring = false
    private var retired: (() -> Unit)? = null
    val pending get() = queued.size + flights.size
    private fun cancellableMotion(input: MacTrackpadInput) =
        input.operation == "move" || input.operation == "scroll" && input.phase == "change"

    fun offer(input: MacTrackpadInput, reply: (MacControlReply?) -> Unit) {
        if (retiring || !input.valid()) { reply(null); return }
        enqueue(input, reply)
        drain()
    }
    private fun enqueue(input: MacTrackpadInput, reply: (MacControlReply?) -> Unit) {
        if (input.operation in setOf("cancel", "end")) {
            val old = queued.filter { it.input.token == input.token && cancellableMotion(it.input) } +
                listOfNotNull(waiting?.takeIf { it.input.token == input.token && cancellableMotion(it.input) })
            old.forEach { remove(it); it.replies.forEach { callback -> callback(null) } }
        }
        val tail = queued.peekLast()
        if (tail != null && tail.input.token == input.token && tail.input.operation == input.operation &&
            (input.operation == "move" || input.operation == "scroll" && input.phase == "change" && tail.input.phase == "change") &&
            tail.replies.size < MacTrackpadDeliveryPolicy.LIMIT) {
            val merged = input.copy(dx = tail.input.dx!! + input.dx!!, dy = tail.input.dy!! + input.dy!!)
            if (merged.valid()) { tail.input = merged; tail.replies += reply; return }
        }
        if (!MacTrackpadDeliveryPolicy.mayEnqueue(input, queued.size)) { reply(null); return }
        val entry = Entry(input, now(), wallNow() + MacTrackpadDeliveryPolicy.REQUEST_MILLISECONDS, mutableListOf(reply))
        queued.addLast(entry)
        if (input.operation == "begin") owners += input.token
        entry.cancelTimeout = schedule(MacTrackpadDeliveryPolicy.RESPONSE_MILLISECONDS) { finish(entry, null) }
        changed()
    }
    fun receive(id: String, reply: MacControlReply?): Boolean {
        val entry = flights[id] ?: return false
        finish(entry, reply); return true
    }
    fun resume() = drain()
    private fun drain() {
        if (draining) return
        draining = true
        try {
            while (waiting == null && queued.isNotEmpty()) {
                val entry = queued.peekFirst()
                val release = entry.input.operation in setOf("cancel", "end")
                if (blocked() && !release || !MacTrackpadDeliveryPolicy.mayEnqueue(entry.input, flights.size)) break
                if (now() - entry.at >= MacTrackpadDeliveryPolicy.RESPONSE_MILLISECONDS) { finish(entry, null); continue }
                queued.removeFirst(); flights[entry.id] = entry; waiting = entry
                val admission = MacTrackpadAdmission(entry.at + MacTrackpadDeliveryPolicy.RESPONSE_MILLISECONDS, now,
                    admitted = { dispatch { entry.admitted = true; if (waiting === entry) { waiting = null; drain() } } },
                    failed = { dispatch { finish(entry, null) } })
                entry.admission = admission
                if (!send(entry.id, entry.input, entry.expiry, admission)) finish(entry, null)
            }
        } finally { draining = false }
    }
    private fun remove(entry: Entry): Boolean {
        val removed = queued.remove(entry) || flights.remove(entry.id) != null
        if (!removed) return false
        entry.cancelTimeout?.invoke(); entry.admission?.revoke()
        if (waiting === entry) waiting = null
        return true
    }
    private fun finish(entry: Entry, reply: MacControlReply?) {
        if (!remove(entry)) return
        val definiteRejection = reply?.ok == false && reply.error != MacControlRemoteError.LEASE_BUSY
        if (entry.input.operation == "end" && reply != null || definiteRejection ||
            entry.input.operation == "begin" && (!entry.admitted || reply?.ok == false)) owners -= entry.input.token
        entry.replies.forEach { it(reply) }
        changed(); drain()
        if (retiring && pending == 0) { val done = retired; retired = null; done?.invoke() }
    }
    fun retire(done: () -> Unit) {
        check(!retiring)
        retiring = true; retired = done
        val abandoned = queued.toList() + flights.values.toList()
        abandoned.forEach(::remove)
        owners.forEach { enqueue(MacTrackpadInput(it, "end")) {} }
        owners.clear()
        abandoned.forEach { entry -> entry.replies.forEach { it(null) } }
        drain()
        if (pending == 0) { val callback = retired; retired = null; callback?.invoke() }
    }
}
