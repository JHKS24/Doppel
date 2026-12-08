package local.androidrelay.companion.product

internal object PhoneConnectionResume {
    data class State(val enabled: Boolean, val pausedUntil: Long)
    fun perform(read: () -> State, write: (State) -> Unit, start: () -> Unit) {
        val previous = read()
        try {
            write(State(true, 0))
            start()
        } catch (error: Exception) {
            try { write(previous) } catch (rollback: Exception) { error.addSuppressed(rollback) }
            throw error
        }
    }
}
