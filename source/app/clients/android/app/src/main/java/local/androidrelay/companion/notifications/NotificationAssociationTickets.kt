package local.androidrelay.companion.notifications

import java.util.UUID

internal class NotificationAssociationTickets {
    data class Ticket(val id: UUID = UUID.randomUUID(), val pairing: String)
    private var pending: Ticket? = null
    @Synchronized fun begin(pairing: String): Ticket? {
        if (pending != null) return null
        return Ticket(pairing = pairing).also { pending = it }
    }
    @Synchronized fun matches(ticket: Ticket, currentPairing: String?) = pending == ticket && ticket.pairing == currentPairing
    @Synchronized fun commit(ticket: Ticket, currentPairing: String?, action: () -> Unit): Boolean {
        if (!matches(ticket, currentPairing)) return false
        action()
        pending = null
        return true
    }
    @Synchronized fun requesting(pairing: String) = pending?.pairing == pairing
    @Synchronized fun finish(ticket: Ticket): Boolean {
        if (pending != ticket) return false
        pending = null; return true
    }
    @Synchronized fun retireFor(currentPairing: String?) { if (pending?.pairing != currentPairing) pending = null }
    companion object {
        fun ownsStoredID(id: Int, selfManagedIDs: Set<Int>) = id >= 0 && id in selfManagedIDs
    }
}
