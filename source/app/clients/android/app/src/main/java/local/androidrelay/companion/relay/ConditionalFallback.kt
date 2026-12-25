package local.androidrelay.companion.relay

internal class ConditionalFallback(
    private val delayMs: Long,
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val probe: () -> Unit,
) {
    private var pending = false
    private val task = Runnable { pending = false; probe() }
    fun update(required: Boolean) {
        if (!required && pending) { cancel(task); pending = false }
        if (required && !pending) { pending = true; schedule(task, delayMs) }
    }
}
