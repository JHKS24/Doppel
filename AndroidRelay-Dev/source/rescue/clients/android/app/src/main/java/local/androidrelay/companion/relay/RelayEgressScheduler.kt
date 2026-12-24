package local.androidrelay.companion.relay

internal class RelayEgressScheduler(private val schedule: (Long, () -> Unit) -> (() -> Unit),
    private val drain: () -> Boolean) {
    private class Ticket(val delayed: Boolean) { var cancel: () -> Unit = {} }
    private var queued: Ticket? = null
    private var closed = false
    @Synchronized fun wake() {
        if (closed || queued?.delayed == false) return
        queued?.cancel?.invoke()
        enqueue(0)
    }
    private fun enqueue(delay: Long) {
        val ticket = Ticket(delay > 0)
        queued = ticket
        ticket.cancel = schedule(delay) { run(ticket) }
    }
    private fun run(ticket: Ticket) {
        synchronized(this) {
            if (closed || queued !== ticket) return
            queued = null
        }
        val pending = drain()
        synchronized(this) { if (!closed && pending && queued == null) enqueue(50) }
    }
    @Synchronized fun close() { closed = true; queued?.cancel?.invoke(); queued = null }
}
