package local.androidrelay.companion.product.clips

import local.androidrelay.companion.maccontrol.ClipboardHistoryRow
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacControlReply

internal class ClipboardFeed(
    private val ask: (String?, (MacControlReply?) -> Unit) -> Unit,
    private val schedule: (Long, () -> Unit) -> (() -> Unit),
    private val changed: () -> Unit,
) {
    enum class State { CLOSED, LOADING, READY, OFF, FAILED, NO_REPLY }
    val failed get() = state == State.FAILED || state == State.NO_REPLY

    var state = State.CLOSED
        private set
    var rows: List<ClipboardHistoryRow> = emptyList()
        private set
    var onPhone: String? = null
        private set
    private var route: String? = null
    private var cursor: String? = null
    private var turn = 0
    private var asking = false
    private var cancel: () -> Unit = {}

    fun open(next: String?) {
        if (next == route && (next == null || state != State.CLOSED)) return
        close()
        if (next != route) {
            route = next
            cursor = null
            rows = emptyList()
            onPhone = null
        }
        if (next == null) {
            changed()
            return
        }
        state = if (cursor == null) State.LOADING else State.READY
        changed()
        read()
    }

    fun close() {
        turn++
        asking = false
        cancel()
        cancel = {}
        state = State.CLOSED
    }

    fun refresh() {
        if (state == State.CLOSED || route == null) return
        if (failed) {
            state = State.LOADING
            changed()
        }
        turn++
        asking = false
        cancel()
        read()
    }

    private fun read() {
        if (asking) return
        asking = true
        val now = turn
        ask(cursor) { reply ->
            if (now != turn) return@ask
            asking = false
            take(reply)
            cancel = schedule(if (state == State.READY) INTERVAL_MS else RETRY_MS) { if (now == turn) read() }
        }
    }

    private fun take(reply: MacControlReply?) {
        val page = reply?.clipboard
        val next = when {
            reply?.error == MacControlRemoteError.SHARING_OFF -> State.OFF
            reply?.ok == true && page != null -> State.READY
            state == State.READY && reply == null -> State.READY
            reply == null -> State.NO_REPLY
            reply.error == MacControlRemoteError.STALE -> state
            else -> State.FAILED
        }
        val fresh = page?.rows
        if (next != State.READY || reply?.error == MacControlRemoteError.STALE) cursor = null
        if (next == State.OFF) rows = emptyList()
        if (fresh != null) {
            cursor = page.cursor
            rows = fresh
            onPhone = page.onPhone
        }
        if (next == state && fresh == null) return
        state = next
        changed()
    }

    private companion object {
        const val INTERVAL_MS = 3_000L
        const val RETRY_MS = 5_000L
    }
}
