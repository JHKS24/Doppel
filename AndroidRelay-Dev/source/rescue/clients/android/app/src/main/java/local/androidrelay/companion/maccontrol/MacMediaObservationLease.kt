package local.androidrelay.companion.maccontrol

class MacMediaObservationLease {
    var epoch = 0L
        private set
    var active = false
        private set
    private var connection = ""
    var failure: String? = null
    var reading = false
    var busy = false
    private var commandFailed = false
    var seeking = false
        private set
    fun resume() { active = true; invalidateInteraction() }
    fun pause() { active = false; invalidateInteraction() }
    fun beginMutation() { invalidateInteraction(); commandFailed = false; failure = null }
    fun beginSeek(captured: Long): Boolean {
        if (!accepts(captured) || busy || seeking) return false
        invalidateInteraction(); seeking = true
        return true
    }
    fun finishSeek(captured: Long): Boolean {
        if (!accepts(captured) || !seeking) return false
        seeking = false
        return true
    }
    fun cancelSeek(captured: Long): Boolean {
        if (!accepts(captured) || !seeking) return false
        invalidateInteraction()
        return true
    }
    fun route(token: String): Boolean {
        if (token == connection) return false
        connection = token; invalidateInteraction(); commandFailed = false; failure = null; return true
    }
    private fun invalidateInteraction() {
        epoch += 1; reading = false; busy = false; seeking = false
    }
    fun accepts(captured: Long) = active && captured == epoch
    fun observed(captured: Long, success: Boolean, error: String?): Boolean {
        if (!accepts(captured)) return false
        if (busy) {
            commandFailed = !success
            failure = if (success) null else error
        } else if (!commandFailed) {
            failure = if (success) null else error
        }
        return true
    }
}
