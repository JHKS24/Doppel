package local.androidrelay.companion.notifications

internal class NotificationProgress(private val later: (Long, () -> Unit) -> Unit, private val publish: () -> Unit) {
    private var turn = 0
    private var waiting = false
    fun changed() {
        val turn = synchronized(this) {
            if (waiting) return
            waiting = true
            turn
        }
        later(INTERVAL_MILLISECONDS) {
            val current = synchronized(this) { (turn == this.turn && waiting).also { if (it) waiting = false } }
            if (current) publish()
        }
    }
    @Synchronized fun reset() { turn++; waiting = false }
    companion object { const val INTERVAL_MILLISECONDS = 5_000L }
}
