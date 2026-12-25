package local.androidrelay.companion.notifications

internal object NotificationRetentionRevocation {
    fun enqueue(revoke: () -> Unit, schedule: (Runnable) -> Unit, cleanup: () -> Unit, failed: () -> Unit) {
        revoke()
        try { schedule(Runnable { cleanup() }) }
        catch (_: java.util.concurrent.RejectedExecutionException) { failed() }
    }
}
