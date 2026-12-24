package local.androidrelay.companion.product

import android.os.SystemClock
import java.util.UUID

class PhoneFilePickerInbox(private val now: () -> Long, private val changed: () -> Unit = {}) {
    data class Request(val ticket: String, val pairingID: String, val expiresAtElapsedMillis: Long)
    private data class Entry(val request: Request, val live: () -> Boolean, var consumed: Boolean = false)
    private val entries = linkedMapOf<String, Entry>()
    fun receive(ticket: String, pairingID: String, live: () -> Boolean): Request {
        require(UUID.fromString(ticket).toString() == ticket) { "invalid" }
        check(live()) { "permission" }
        prune()
        var inserted = false
        val request = synchronized(this) {
            entries[ticket]?.let { check(it.request.pairingID == pairingID) { "permission" }; return@synchronized it.request }
            check(entries.size < 32) { "busy" }
            Request(ticket, pairingID, now() + 60_000).also { entries[ticket] = Entry(it, live); inserted = true }
        }
        if (inserted) changed()
        return request
    }
    fun pending(): List<Request> {
        prune(); return synchronized(this) { entries.values.filter { !it.consumed }.map { it.request } }
    }
    fun approve(ticket: String, open: (Request) -> Unit): Boolean {
        prune()
        val entry = synchronized(this) { entries[ticket]?.takeIf { !it.consumed } } ?: return false
        if (!entry.live()) return false
        val claimed = synchronized(this) {
            if (entries[ticket] !== entry || entry.consumed) false else { entry.consumed = true; true }
        }
        if (!claimed) return false
        changed()
        if (!entry.live()) return false
        open(entry.request); return true
    }
    fun deny(ticket: String) {
        val denied = synchronized(this) { entries[ticket]?.let { it.consumed = true; true } ?: false }
        if (denied) changed()
    }
    private fun prune() {
        val snapshot = synchronized(this) { entries.values.toList() }
        val stale = snapshot.filter { !it.live() || now() >= it.request.expiresAtElapsedMillis }
        val removed = synchronized(this) {
            stale.count { entries.remove(it.request.ticket, it) } > 0
        }
        if (removed) changed()
    }
}

object PhoneFilePickerRequests {
    private val inbox = PhoneFilePickerInbox(SystemClock::elapsedRealtime, ProductSignals::changed)
    internal fun receive(ticket: String, pairingID: String, live: () -> Boolean) = inbox.receive(ticket, pairingID, live)
    fun pending() = inbox.pending()
    fun approve(ticket: String, open: (PhoneFilePickerInbox.Request) -> Unit) = inbox.approve(ticket, open)
    fun deny(ticket: String) = inbox.deny(ticket)
}
