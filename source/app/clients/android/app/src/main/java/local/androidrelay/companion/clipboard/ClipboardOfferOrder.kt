package local.androidrelay.companion.clipboard

internal class ClipboardOfferOrder(
    private val wallNow: () -> Long = System::currentTimeMillis,
    private val monotonicNow: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    data class Ticket internal constructor(val timestamp: Long, val sequence: Long, val automatic: Boolean = false)
    private var automaticPublished: Long? = null
    private var latest = Long.MIN_VALUE
    private var sequence = 0L
    private var wall = wallNow()
    private var monotonic = monotonicNow()

    @Synchronized fun checkpoint(): Ticket = Ticket(latest, sequence)

    private fun reconcileClock() {
        val currentWall = wallNow(); val currentMonotonic = monotonicNow()
        if (currentWall - wall - (currentMonotonic - monotonic) < -1_000) {
            latest = Long.MIN_VALUE; automaticPublished = null; sequence++
        }
        wall = currentWall; monotonic = currentMonotonic
    }

    @Synchronized fun observeAutomatic(timestamp: Long): Ticket? {
        reconcileClock()
        if (automaticPublished == timestamp) return null
        return observe(timestamp)?.copy(automatic = true)
    }

    @Synchronized fun observe(timestamp: Long): Ticket? {
        reconcileClock()
        if (timestamp < latest) return null
        latest = timestamp
        return Ticket(timestamp, ++sequence)
    }

    @Synchronized fun applyIncoming(timestamp: Long?, action: () -> Boolean): Boolean {
        reconcileClock()
        if (timestamp != null && timestamp < latest) return false
        if (!action()) return false
        latest = minOf(timestamp ?: Long.MAX_VALUE, wallNow())
        sequence++
        return true
    }

    @Synchronized fun <T> publishExplicit(published: (T) -> Boolean, action: () -> T): T {
        reconcileClock()
        val result = action()
        if (published(result)) {
            latest = wallNow()
            sequence++
        }
        return result
    }

    @Synchronized fun publish(ticket: Ticket, action: () -> Unit): Boolean {
        if (ticket.timestamp != latest || ticket.sequence != sequence) return false
        action()
        if (ticket.automatic) automaticPublished = ticket.timestamp else latest = minOf(latest, wallNow())
        return true
    }
}

internal val clipboardOfferOrder = ClipboardOfferOrder()
