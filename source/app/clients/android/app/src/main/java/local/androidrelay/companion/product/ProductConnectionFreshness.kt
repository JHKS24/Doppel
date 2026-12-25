package local.androidrelay.companion.product

object ProductConnectionFreshness {
    private const val LOCAL_FRESH_MILLISECONDS = 45_000L
    fun localExpiryDelayMillis(lastMacSeen: Long, now: Long): Long? {
        val age = now - lastMacSeen
        return if (lastMacSeen > 0 && age in 0 until LOCAL_FRESH_MILLISECONDS)
            LOCAL_FRESH_MILLISECONDS - age else null
    }

    fun isConnected(
        connectionEnabled: Boolean,
        directConnected: Boolean,
        lastMacSeen: Long,
        now: Long,
    ): Boolean = connectionEnabled && (
        directConnected || lastMacSeen > 0L && now - lastMacSeen in 0 until LOCAL_FRESH_MILLISECONDS
    )
}
