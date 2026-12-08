package local.androidrelay.companion.relay

internal class RelayReconnectSchedule(
    private val now: () -> Long,
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val connect: () -> Unit,
) {
    private var pending: Runnable? = null
    val isPending get() = pending != null
    private var standby = false
    private var serverDeadline = 0L

    fun clear() {
        pending?.let(cancel)
        pending = null
        standby = false
    }

    fun retry(delay: Long, activeCarrier: Boolean, retryAfter: Long = 0) {
        clear()
        standby = activeCarrier
        serverDeadline = now() + retryAfter
        enqueue(delay)
    }

    private fun enqueue(delay: Long) {
        lateinit var task: Runnable
        task = Runnable {
            if (pending !== task) return@Runnable
            pending = null; standby = false
            connect()
        }
        pending = task
        schedule(task, delay)
    }

    fun carrierChanged(activeCarrier: Boolean) {
        if (activeCarrier || !standby || pending == null) return
        val remainingServerWait = (serverDeadline - now()).coerceAtLeast(0)
        clear()
        enqueue(remainingServerWait)
    }
}
