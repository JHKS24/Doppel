package local.androidrelay.companion.relay

import android.os.SystemClock
import android.util.Log

internal class RelayStatusDispatchTiming(
    private val clock: () -> Long = SystemClock::elapsedRealtimeNanos,
    private val emit: (Sample) -> Unit = { Log.i("RelayStatusDispatch", it.line()) },
) {
    enum class Kind { ENTRY, FINISH }
    enum class Phase { LEASE, EXECUTE, PREFLIGHT, REPLY }
    enum class Outcome { IN_PROGRESS, REPLY_RETURNED, RETIRED_BEFORE_WORK, RETIRED_BEFORE_REPLY, WORK_ABORTED }
    data class Sample(val kind: Kind, val outcome: Outcome, val queueMs: Long, val totalMs: Long, val workMs: Long,
        val leaseMs: Long, val executeMs: Long, val preflightMs: Long, val replyMs: Long, val failedPhase: Int) {
        fun line() = "status.dispatch kind=${kind.name} outcome=${outcome.name} queueMs=$queueMs totalMs=$totalMs workMs=$workMs " +
            "leaseMs=$leaseMs executeMs=$executeMs preflightMs=$preflightMs replyMs=$replyMs failedPhase=$failedPhase"
    }
    fun queued() = Trace(clock())
    inner class Trace internal constructor(private val queuedAt: Long) {
        private var startedAt: Long? = null
        private val phases = LongArray(Phase.entries.size) { -1 }
        private var failedPhase = 0
        private var finished = false
        private var outcome = Outcome.IN_PROGRESS
        fun start() {
            if (startedAt != null) return
            val now = clock()
            startedAt = now
            if (elapsed(queuedAt, now) >= SLOW_NS) publish(sample(Kind.ENTRY, now))
        }
        fun <T> measure(phase: Phase, block: () -> T): T {
            val began = clock()
            try { return block() }
            catch (error: Throwable) { if (failedPhase == 0) failedPhase = phase.ordinal + 1; throw error }
            finally { phases[phase.ordinal] = elapsed(began, clock()) }
        }
        fun replyReturned() { outcome = Outcome.REPLY_RETURNED }
        fun retiredBeforeReply() { outcome = Outcome.RETIRED_BEFORE_REPLY }
        fun retiredBeforeWork() { outcome = Outcome.RETIRED_BEFORE_WORK; finish() }
        fun finish() {
            if (finished) return
            finished = true
            if (outcome == Outcome.IN_PROGRESS) outcome = Outcome.WORK_ABORTED
            val now = clock()
            val retired = outcome == Outcome.RETIRED_BEFORE_WORK || outcome == Outcome.RETIRED_BEFORE_REPLY
            if (retired || elapsed(queuedAt, now) >= SLOW_NS) publish(sample(Kind.FINISH, now))
        }
        private fun sample(kind: Kind, now: Long): Sample {
            val start = startedAt ?: now
            fun phaseMs(phase: Phase) = phases[phase.ordinal].let { if (it < 0) -1 else it / 1_000_000 }
            return Sample(kind, outcome, elapsed(queuedAt, start) / 1_000_000, elapsed(queuedAt, now) / 1_000_000,
                if (startedAt == null) -1 else elapsed(start, now) / 1_000_000, phaseMs(Phase.LEASE), phaseMs(Phase.EXECUTE),
                phaseMs(Phase.PREFLIGHT), phaseMs(Phase.REPLY), failedPhase)
        }
    }
    private fun publish(sample: Sample) { runCatching { emit(sample) } }
    private fun elapsed(start: Long, end: Long): Long =
        if (end < start) 0 else (end - start).let { if (it < 0) MAX_NS else minOf(it, MAX_NS) }
    companion object {
        private const val SLOW_NS = 250_000_000L
        private const val MAX_NS = 60_000_000_000L
        fun <T> measure(trace: RelayStatusDispatchTiming.Trace?, phase: Phase, block: () -> T): T =
            if (trace == null) block() else trace.measure(phase, block)
    }
}
