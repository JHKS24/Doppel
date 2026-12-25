package local.androidrelay.companion.helper

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext

internal class HelperInferenceWorkers {
    private val lock = Any()
    private var generation = 0L
    private var suspensions = 0
    private val active = mutableSetOf<Work>()

    internal class Work(private val valid: () -> Boolean, private val remove: (Work) -> Unit) : AbstractCoroutineContextElement(Key) {
        companion object Key : CoroutineContext.Key<Work>
        private val lock = Any()
        private var revoked = false
        private var finished = false
        private val cancellations = mutableListOf<() -> Unit>()
        val cancelled: Boolean get() = synchronized(lock) { revoked } || !valid()
        suspend fun check() {
            currentCoroutineContext().ensureActive()
            if (cancelled) throw CancellationException("helper_credentials_changed")
        }
        fun attach(cancel: () -> Unit) {
            val stale = cancelled
            val invoke = synchronized(lock) {
                if (stale || revoked) true else {
                    if (!finished) cancellations += cancel
                    false
                }
            }
            if (invoke) cancel()
        }
        internal fun cancel() {
            val callbacks = synchronized(lock) { revoked = true; cancellations.toList().also { cancellations.clear() } }
            callbacks.forEach { it() }
        }
        fun finish() {
            synchronized(lock) { finished = true; cancellations.clear() }
            remove(this)
        }
    }

    fun register(): Work = synchronized(lock) {
        if (suspensions != 0) throw HelperFailure(HelperError.CANCELLED)
        val epoch = generation
        Work({ synchronized(lock) { generation == epoch } }, { synchronized(lock) { active.remove(it) } }).also { active += it }
    }
    fun beginCredentialChange() {
        val work = synchronized(lock) { suspensions++; generation++; active.toList() }
        work.forEach { it.cancel() }
    }
    fun endCredentialChange() = synchronized(lock) { check(suspensions > 0); suspensions-- }
}
