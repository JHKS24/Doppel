package local.androidrelay.companion.relay

internal class RelayDispatchTiming(private val intervalNs: Long = 5_000_000_000L) {
    enum class Kind { INBOUND, SCREEN_CONTROL, SCREEN_QUALITY, SCREEN_START }
    data class Sample(val kind: Kind, val count: Long, val windowMs: Long,
        val queueMeanUs: Long, val queueMaxUs: Long, val workMeanUs: Long, val workMaxUs: Long,
        val finalWindow: Boolean = false) {
        fun line() = "dispatch.window kind=${kind.name} count=$count windowMs=$windowMs " +
            "queueMeanUs=$queueMeanUs queueMaxUs=$queueMaxUs workMeanUs=$workMeanUs workMaxUs=$workMaxUs finalWindow=$finalWindow"
    }
    private class Window(val start: Long) {
        var count = 0L
        var queueTotal = 0L; var queueMax = 0L
        var workTotal = 0L; var workMax = 0L
    }
    private val windows = arrayOfNulls<Window>(Kind.entries.size)
    private var closed = false

    @Synchronized fun record(kind: Kind, queuedAt: Long, startedAt: Long, finishedAt: Long): Sample? {
        if (startedAt < queuedAt || finishedAt < startedAt) return null
        val window = windows[kind.ordinal] ?: Window(queuedAt).also { windows[kind.ordinal] = it }
        val queued = startedAt - queuedAt
        val work = finishedAt - startedAt
        window.count++
        window.queueTotal += queued; window.queueMax = maxOf(window.queueMax, queued)
        window.workTotal += work; window.workMax = maxOf(window.workMax, work)
        val duration = finishedAt - window.start
        if (!closed && duration < intervalNs && !(kind == Kind.SCREEN_START && queued + work >= 250_000_000L)) return null
        val sample = sample(kind, window, finishedAt, closed)
        windows[kind.ordinal] = null
        return sample
    }
    @Synchronized fun close(nowNs: Long): List<Sample> {
        closed = true
        return Kind.entries.mapNotNull { kind ->
            val window = windows[kind.ordinal] ?: return@mapNotNull null
            windows[kind.ordinal] = null
            sample(kind, window, nowNs, true)
        }
    }
    private fun sample(kind: Kind, window: Window, finishedAt: Long, final: Boolean) = Sample(kind, window.count,
        (finishedAt - window.start).coerceAtLeast(0) / 1_000_000L,
        window.queueTotal / window.count / 1_000L, window.queueMax / 1_000L,
        window.workTotal / window.count / 1_000L, window.workMax / 1_000L, final)
}
