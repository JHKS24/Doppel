package local.androidrelay.companion.sharing

import java.util.concurrent.*
import java.util.concurrent.atomic.AtomicReference

internal class ShareCommitGate(timeoutMilliseconds: Long, private val clock: () -> Long = System::nanoTime) {
    private enum class State { PREPARING, COMMITTING, FINISHED, CANCELLED }
    private val state = AtomicReference(State.PREPARING)
    private val idleNanoseconds = timeoutMilliseconds * 1_000_000
    private var end = clock() + idleNanoseconds
    operator fun invoke() = checkPreparing()
    @Synchronized fun checkPreparing() {
        val now = clock()
        check(state.get() == State.PREPARING && now < end) { "share_expired" }
        end = now + idleNanoseconds
    }
    @Synchronized fun remainingMilliseconds(): Long? =
        if (state.get() == State.PREPARING) ((end - clock()).coerceAtLeast(0) + 999_999) / 1_000_000 else null
    @Synchronized fun expireIfIdle(): Boolean =
        clock() >= end && state.compareAndSet(State.PREPARING, State.CANCELLED)
    fun <T> commit(publication: () -> T): T {
        checkPreparing()
        check(state.compareAndSet(State.PREPARING, State.COMMITTING)) { "share_expired" }
        return publication()
    }
    fun checkResult() { if (state.get() != State.COMMITTING) checkPreparing() }
    fun cancel(): Boolean = state.compareAndSet(State.PREPARING, State.CANCELLED)
    fun finish(): Boolean {
        while (true) {
            val current = state.get()
            if (current == State.CANCELLED || current == State.FINISHED) return false
            if (state.compareAndSet(current, State.FINISHED)) return true
        }
    }
}

internal object ShareConfirmedWork {
    private val worker = ThreadPoolExecutor(2, 2, 30, TimeUnit.SECONDS, SynchronousQueue<Runnable>()) { r ->
        Thread(r, "relay-confirmed-share").apply { isDaemon = true }
    }.apply { allowCoreThreadTimeOut(true) }
    fun <T> start(timeoutMilliseconds: Long, schedule: (Long, () -> Unit) -> (() -> Unit),
        action: (ShareCommitGate) -> T, clock: () -> Long = System::nanoTime, result: (Result<T>) -> Unit): () -> Unit {
        val gate = ShareCommitGate(timeoutMilliseconds, clock)
        val cancelTimer = AtomicReference<() -> Unit>({})
        fun armTimer(delay: Long) {
            cancelTimer.set(schedule(delay) {
                if (gate.expireIfIdle()) result(Result.failure(TimeoutException("share_expired")))
                else gate.remainingMilliseconds()?.let(::armTimer)
            })
        }
        armTimer(timeoutMilliseconds)
        try { worker.execute {
            val answer = runCatching { gate.checkPreparing(); action(gate).also { gate.checkResult() } }
            if (gate.finish()) { cancelTimer.get().invoke(); result(answer) }
        } } catch (_: RejectedExecutionException) {
            if (gate.finish()) { cancelTimer.get().invoke(); result(Result.failure(IllegalStateException("share_busy"))) }
        }
        return { gate.cancel(); cancelTimer.get().invoke() }
    }
}
