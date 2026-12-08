package local.androidrelay.companion.product

import local.androidrelay.companion.protocolv2.*
import java.util.UUID

internal class CallStateAuthority(val sourceEpoch: String = UUID.randomUUID().toString().replace("-", "")) {
    enum class State { IDLE, RINGING, OFFHOOK, UNAVAILABLE }
    data class Observation(val generation: Long, val state: State, val incoming: String?, val waiting: Boolean,
                           val disposition: V2CallDisposition, val observed: Long)
    private var generation = 0L
    private var state = State.UNAVAILABLE
    private var incoming: String? = null
    private var waiting = false
    private var ambiguous = false
    private var observed = 0L
    @Synchronized fun observe(next: State, number: String?, now: Long, identityCallback: Boolean = true,
                              identityChanged: Boolean = false, multipleCalls: Boolean = false): Observation {
        check(generation < Long.MAX_VALUE) { "unavailable" }
        val previousGeneration = generation
        val clean = number?.trim()?.take(300)?.takeIf { it.isNotEmpty() }
        if (next != state) {
            if (next == State.RINGING) {
                waiting = state == State.OFFHOOK
                if (waiting) ambiguous = true
                incoming = if (identityCallback) clean else null
                generation++
            } else if (next == State.IDLE || next == State.UNAVAILABLE) {
                generation++; incoming = null; waiting = false; ambiguous = false
            } else if (state == State.IDLE || state == State.UNAVAILABLE) {
                generation++; incoming = null
            } else if (waiting) {
                generation++; incoming = null; waiting = false
            }
        } else if (next == State.RINGING && identityCallback && incoming != clean) {
            if (incoming != null) generation++
            incoming = clean
        }
        if ((identityChanged || (multipleCalls && !ambiguous)) && generation == previousGeneration) generation++
        if (multipleCalls) { ambiguous = true; waiting = next == State.RINGING }
        state = next; observed = now
        return snapshot()
    }
    @Synchronized fun snapshot() = Observation(generation, state, incoming, waiting,
        when (state) { State.RINGING -> V2CallDisposition.RINGING; State.IDLE -> V2CallDisposition.ENDED; else -> V2CallDisposition.UNKNOWN }, observed)
    @Synchronized fun controlIsUnambiguous() = !ambiguous && state != State.UNAVAILABLE
    @Synchronized fun <T> execute(expectedEpoch: String, expectedGeneration: String, action: V2CallAction, mutation: () -> T): T {
        check(expectedEpoch == sourceEpoch && expectedGeneration == generation.toString() && !ambiguous) { "stale_call" }
        check(when (action) {
            V2CallAction.DIAL -> state == State.IDLE
            V2CallAction.ANSWER, V2CallAction.REJECT -> state == State.RINGING && !waiting
            V2CallAction.END -> state == State.OFFHOOK
        }) { "stale_call" }
        return mutation()
    }
}

internal interface CallCommandJournal {
    fun find(id: String): V2CallActionResult?
    fun save(result: V2CallActionResult)
}

internal class CallCommandExecutor(
    private val authority: CallStateAuthority,
    private val journal: CallCommandJournal,
    private val now: () -> Long,
    private val refresh: () -> Unit,
    private val mutate: (action: V2CallAction, number: String?, beforeDispatch: () -> Unit) -> Unit,
    private val wait: (Long) -> Unit = Thread::sleep,
) {
    private var running = false
    fun execute(request: V2CallActionRequest, validateLease: () -> Unit): V2CallActionResult =
        execute(request, validateLease, refresh)
    fun execute(request: V2CallActionRequest, validateLease: () -> Unit, refresh: () -> Unit): V2CallActionResult {
        request.validate()
        synchronized(this) {
            journal.find(request.requestID)?.let { return it }
            check(!running) { "busy" }; running = true
        }
        try {
            validateLease()
            refresh()
            val start = now()
            val initial = authority.snapshot()
            val uncertain = V2CallActionResult(requestID = request.requestID, generation = request.expectedGeneration,
                disposition = V2CallDisposition.UNKNOWN, confirmed = false)
            authority.execute(request.sourceEpoch, request.expectedGeneration, request.action) {
                mutate(request.action, request.number) {
                    validateLease()
                    journal.save(uncertain)
                }
            }
            while (now() - start < 5_000) {
                refresh()
                val current = authority.snapshot()
                val confirmed = when (request.action) {
                    V2CallAction.ANSWER -> current.state == CallStateAuthority.State.OFFHOOK && current.generation == initial.generation
                    V2CallAction.REJECT, V2CallAction.END -> current.state == CallStateAuthority.State.IDLE && current.generation == initial.generation + 1
                    V2CallAction.DIAL -> current.state == CallStateAuthority.State.OFFHOOK && current.generation == initial.generation + 1
                }
                if (confirmed) {
                    val disposition = when (request.action) {
                        V2CallAction.DIAL -> V2CallDisposition.DIALING
                        V2CallAction.REJECT -> V2CallDisposition.REJECTED
                        V2CallAction.END -> V2CallDisposition.ENDED
                        V2CallAction.ANSWER -> V2CallDisposition.UNKNOWN
                    }
                    return V2CallActionResult(requestID = request.requestID, generation = current.generation.toString(),
                        disposition = disposition, confirmed = true).also(journal::save)
                }
                if (current.generation != initial.generation || current.state == CallStateAuthority.State.UNAVAILABLE) break
                wait(minOf(100, 5_000 - (now() - start)))
            }
            return uncertain
        } finally { synchronized(this) { running = false } }
    }
}
