package local.androidrelay.companion.relay

internal enum class ReverseScreenInputDisposition { APPLIED, STALE, BUSY, CLOSED, REJECTED }

internal data class ReverseScreenInputDraft(val generation: Long, val action: String, val fields: Map<String, Any> = emptyMap())

internal class ReverseScreenInputPort(private val send: (ReverseScreenInputDraft, Long, (ReverseScreenInputDisposition) -> Unit) -> Boolean,
    private val schedule: (() -> Unit) -> Unit, private val after: (Long, () -> Unit) -> (() -> Unit), private val failed: () -> Unit,
    private val cancelled: () -> Unit = {}) {
    private class Entry(val draft: ReverseScreenInputDraft, var completion: ((ReverseScreenInputDisposition) -> Unit)?) {
        fun complete(value: ReverseScreenInputDisposition) { val done = completion; completion = null; done?.invoke(value) }
    }
    private var generation = 0L; private var sequence = 0L; private var epoch = 0L
    private var closed = false; private var active = false; private var enabled = true
    private val flight = linkedMapOf<Long, Entry>()
    private var draining = false
    private var heartbeat: (() -> Unit)? = null
    private val queued = java.util.ArrayDeque<Entry>()
    val ready get() = !closed && enabled && generation > 0
    fun configure(value: Long) { if (!closed && value >= 0 && value != generation) { cancel(); generation = value } }
    fun enable(value: Boolean) { if (enabled != value) { cancel(); enabled = value } }
    fun begin(): Boolean {
        if (!ready) return false
        if (!active) { active = true; offer("begin"); if (!closed && active) startHeartbeat() }
        return !closed && active
    }
    fun pointer(action: String, x: Long, y: Long, button: Int? = null) {
        if (!begin() || x !in 0..1_000_000 || y !in 0..1_000_000) return
        val fields = mutableMapOf<String, Any>("x" to x, "y" to y); button?.let { fields["button"] = it }
        offer(action, fields)
    }
    fun scroll(x: Long, y: Long, dx: Int, dy: Int) { if (begin()) offer("scroll", mapOf("x" to x, "y" to y, "dx" to dx.coerceIn(-4096, 4096), "dy" to dy.coerceIn(-4096, 4096))) }
    fun key(code: Int, down: Boolean, modifiers: Int, completion: ((ReverseScreenInputDisposition) -> Unit)? = null) {
        if (!begin()) { completion?.invoke(ReverseScreenInputDisposition.CLOSED); return }
        offer("key", mapOf("keyCode" to code, "down" to down, "modifiers" to modifiers), completion)
    }
    fun commitText(text: String, completion: (ReverseScreenInputDisposition) -> Unit) {
        if (!ReverseScreenText.valid(text)) { completion(ReverseScreenInputDisposition.REJECTED); return }
        if (!begin()) { completion(ReverseScreenInputDisposition.CLOSED); return }
        offer("text", mapOf("text" to text), completion)
    }
    fun finish() { if (active) offer("cancel"); active = false; heartbeat?.invoke(); heartbeat = null }
    fun cancel() = retire(false)
    fun close() { if (!closed) retire(true) }
    private fun retire(closing: Boolean) {
        val sendCancel = ready
        if (closing) closed = true
        heartbeat?.invoke(); heartbeat = null; epoch++
        val abandoned = flight.values.toList() + queued.toList()
        flight.clear(); queued.clear(); active = false
        val refused = sendCancel && !send(ReverseScreenInputDraft(generation, "cancel"), sequence++) {} && !closed
        if (refused) closed = true
        cancelled()
        abandoned.forEach { it.complete(ReverseScreenInputDisposition.CLOSED) }
        if (refused) failed()
    }
    private fun offer(action: String, fields: Map<String, Any> = emptyMap(), completion: ((ReverseScreenInputDisposition) -> Unit)? = null) {
        if (closed) { completion?.invoke(ReverseScreenInputDisposition.CLOSED); return }
        var entry = Entry(ReverseScreenInputDraft(generation, action, fields), completion)
        if (action == "move" && queued.peekLast()?.draft?.action == "move") queued.removeLast()
        val previous = queued.peekLast()
        if (action == "scroll" && previous?.draft?.action == "scroll" && previous.draft.generation == generation &&
            previous.draft.fields["x"] == fields["x"] && previous.draft.fields["y"] == fields["y"]) {
            val dx = (previous.draft.fields["dx"] as Int) + (fields["dx"] as Int)
            val dy = (previous.draft.fields["dy"] as Int) + (fields["dy"] as Int)
            if (dx in -4096..4096 && dy in -4096..4096) {
                queued.removeLast()
                entry = Entry(ReverseScreenInputDraft(generation, action, fields + mapOf("dx" to dx, "dy" to dy)), completion)
            }
        }
        if (queued.size >= 32) { cancel(); entry.complete(ReverseScreenInputDisposition.BUSY); return }
        queued.addLast(entry); drain()
    }
    private fun drain() {
        if (closed || draining) return
        draining = true
        try {
            while (!closed && flight.size < 8 && queued.isNotEmpty()) {
                if (flight.values.any { it.completion != null } ||
                    queued.peekFirst().completion != null && flight.isNotEmpty()) break
                val entry = queued.removeFirst(); val ticket = epoch; val number = sequence++
                flight[number] = entry
                if (!send(entry.draft, number) { disposition -> schedule {
                    if (!closed && epoch == ticket && flight[number] === entry) {
                        flight.remove(number)
                        when (disposition) {
                            ReverseScreenInputDisposition.APPLIED, ReverseScreenInputDisposition.REJECTED -> {}
                            ReverseScreenInputDisposition.STALE -> configure(0)
                            ReverseScreenInputDisposition.BUSY -> cancel()
                            ReverseScreenInputDisposition.CLOSED -> close()
                        }
                        entry.complete(disposition)
                        if (disposition == ReverseScreenInputDisposition.CLOSED) failed()
                        drain()
                    }
                } }) {
                    if (flight.remove(number) === entry) {
                        close(); entry.complete(ReverseScreenInputDisposition.CLOSED); failed()
                    }
                }
            }
        } finally { draining = false }
    }
    private fun startHeartbeat() {
        if (heartbeat != null) return
        val ticket = epoch
        heartbeat = after(1000) {
            if (epoch != ticket || !active || closed) return@after
            heartbeat = null
            if (active && !closed) { if (queued.none { it.draft.action == "heartbeat" }) offer("heartbeat"); startHeartbeat() }
        }
    }
}
