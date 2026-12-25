package local.androidrelay.companion.adb

internal class LocalAdbRecoveryGate {
    private var attempts = 0
    private var lastAttempt: Long? = null
    @Synchronized fun renew() { attempts = 0; lastAttempt = null }
    @Synchronized fun begin(now: Long, freshEvent: Boolean = false): Boolean {
        if (freshEvent) renew()
        if (lastAttempt?.let { now - it < (nextDelay() ?: 20_000) } == true) return false
        attempts = (attempts + 1).coerceAtMost(5); lastAttempt = now
        return true
    }
    @Synchronized fun nextDelay(): Long? = when (attempts) { 0 -> null; 1 -> 30_000L; 2 -> 60_000L; 3 -> 120_000L; 4 -> 300_000L; else -> 600_000L }
}
