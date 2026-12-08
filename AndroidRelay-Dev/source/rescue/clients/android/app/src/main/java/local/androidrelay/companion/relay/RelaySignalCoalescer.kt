package local.androidrelay.companion.relay

internal class RelaySignalCoalescer(
    private val delayMilliseconds: Long,
    private val schedule: (Runnable, Long) -> Boolean,
    private val cancel: (Runnable) -> Unit,
    private val publish: () -> Unit,
) {
    private var pending = false
    private var closed = false
    private val delivery = Runnable {
        val ready = synchronized(this) {
            if (closed || !pending) false else { pending = false; true }
        }
        if (ready) publish()
    }

    @Synchronized fun signal() {
        if (closed || pending) return
        pending = true
        if (!schedule(delivery, delayMilliseconds)) pending = false
    }

    @Synchronized fun close() {
        closed = true
        pending = false
        cancel(delivery)
    }
}
