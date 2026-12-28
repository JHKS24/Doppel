package local.androidrelay.companion.maccontrol

import java.util.UUID
import local.androidrelay.companion.UiText

internal class MacLockWait(
    private val now: () -> Long,
    private val schedule: (Long, () -> Unit) -> (() -> Unit),
    private val send: (String, Long) -> Boolean,
    private val offer: () -> Unit,
    private val ended: (String) -> Unit,
) {
    private var mac: String? = null
    private var request = ""
    private var until = 0L
    private var liveUntil = 0L
    private var retimed = false
    private var sent = false
    private var inFlight = false
    private var expiry: (() -> Unit)? = null
    private var retry: (() -> Unit)? = null

    val waiting: Boolean get() = mac != null

    fun begin(pairing: String) {
        settled()
        mac = pairing
        request = UUID.randomUUID().toString().lowercase()
        until = now() + WAIT_MS
        expiry = schedule(WAIT_MS, ::expired)
    }

    fun ready(pairing: String?) {
        val target = mac ?: return
        if (inFlight || pairing != null && pairing != target) return
        val left = until - now()
        if (left <= 0) return expired()
        retry?.invoke(); retry = null
        inFlight = true
        val lifetime = minOf(left, MacControlPolicy.REQUEST_LIFETIME_MILLISECONDS)
        if (send(request, lifetime)) {
            sent = true
            liveUntil = now() + lifetime
        } else missed()
    }

    fun stale(): Boolean {
        if (retimed && now() < liveUntil) finish() else {
            retimed = true
            missed()
        }
        return waiting
    }

    fun disconnected() {
        retimed = false
        missed()
    }

    fun connected(pairing: String) {
        if (waiting && pairing != mac) finish("Mac을 바꿔서 앞의 Mac은 잠그지 않았어요")
    }

    fun missed() {
        inFlight = false
        if (!waiting || retry != null) return
        retry = schedule(RETRY_MS) {
            retry = null
            if (now() >= until) expired() else offer()
        }
    }

    fun settled() {
        expiry?.invoke(); expiry = null
        retry?.invoke(); retry = null
        mac = null; sent = false; inFlight = false; retimed = false
    }

    private fun expired() {
        if (waiting && !inFlight) finish()
    }

    private fun finish(unsent: String = "Mac에 연결되지 않아 잠그지 못했어요") {
        val asked = sent
        settled()
        ended(UiText.text(if (asked) "Mac이 잠겼는지 확인하지 못했어요" else unsent))
    }

    companion object {
        const val WAIT_MS = 60_000L
        const val RETRY_MS = 1_000L
    }
}
