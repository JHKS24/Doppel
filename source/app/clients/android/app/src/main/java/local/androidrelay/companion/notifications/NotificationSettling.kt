package local.androidrelay.companion.notifications

class NotificationSettling(private val windowMilliseconds: Long = WINDOW_MILLISECONDS) {
    private class Hold(val until: Long, val token: Long)

    private val holds = HashMap<String, Hold>()
    private var nextToken = 0L

    @Synchronized
    fun hold(key: String, nowElapsedMilliseconds: Long): Long? {
        if (windowMilliseconds <= 0 || key in holds) return null
        val token = ++nextToken
        holds[key] = Hold(nowElapsedMilliseconds + windowMilliseconds, token)
        return token
    }

    @Synchronized
    fun withholds(key: String): Boolean = key in holds

    @Synchronized
    fun readyToVerify(key: String, token: Long, nowElapsedMilliseconds: Long): Boolean =
        holds[key]?.let { it.token == token && nowElapsedMilliseconds >= it.until } == true

    @Synchronized
    fun verifiableTokens(nowElapsedMilliseconds: Long): Map<String, Long> =
        holds.filterValues { nowElapsedMilliseconds >= it.until }.mapValues { it.value.token }

    @Synchronized
    fun release(key: String, token: Long): Boolean {
        if (holds[key]?.token != token) return false
        holds.remove(key)
        return true
    }

    @Synchronized
    fun forget(key: String) {
        holds.remove(key)
    }

    @Synchronized
    fun clear() = holds.clear()

    companion object {
        const val WINDOW_MILLISECONDS = 50L
    }
}
