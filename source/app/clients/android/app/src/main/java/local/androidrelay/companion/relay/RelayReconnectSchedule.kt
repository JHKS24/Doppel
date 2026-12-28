package local.androidrelay.companion.relay

internal class RelayReconnectSchedule(
    private val now: () -> Long,
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val connect: () -> Unit,
    private val alarm: (Long) -> Unit = {},
    private val cancelAlarm: () -> Unit = {},
) {
    companion object {
        const val ALARM_THRESHOLD_MS = 20_000L
        private const val ALARM_ONLY_MS = 60_000L
        const val WAKE_INTERVAL_MS = 10_000L
    }
    private var pending: Runnable? = null
    val isPending get() = pending != null
    val waitsForServer get() = pending != null && now() < serverDeadline
    private var alarmAt: Long? = null
    val usesAlarm get() = alarmAt != null
    private var standby = false
    private var serverDeadline = 0L
    private var lastWakeAt: Long? = null

    fun clear() {
        pending?.let(cancel)
        if (usesAlarm) cancelAlarm()
        pending = null
        alarmAt = null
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
            clear()
            connect()
        }
        pending = task
        if (delay >= ALARM_THRESHOLD_MS && !standby) {
            val at = now() + delay
            alarmAt = at
            alarm(at)
        }
        if (!usesAlarm || delay < ALARM_ONLY_MS) schedule(task, delay)
    }

    fun alarmFired(): Boolean {
        val at = alarmAt ?: return false
        if (now() < at) return false
        pending?.run()
        return true
    }

    fun wake(): Boolean {
        if (pending == null) return false
        val at = now()
        lastWakeAt?.let { if (at - it < WAKE_INTERVAL_MS) return false }
        lastWakeAt = at
        val keepStandby = standby
        val remainingServerWait = (serverDeadline - at).coerceAtLeast(0)
        clear()
        standby = keepStandby
        enqueue(remainingServerWait)
        return true
    }

    fun carrierChanged(activeCarrier: Boolean) {
        if (activeCarrier || !standby || pending == null) return
        val remainingServerWait = (serverDeadline - now()).coerceAtLeast(0)
        clear()
        enqueue(remainingServerWait)
    }
}
