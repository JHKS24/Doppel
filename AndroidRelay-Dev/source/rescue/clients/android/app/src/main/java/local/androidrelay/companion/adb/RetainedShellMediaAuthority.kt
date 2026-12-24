package local.androidrelay.companion.adb

internal class RetainedShellMediaAuthority {
    private val children = RetainedShellChildEpoch()
    fun scope(approved: Boolean, binding: () -> RetainedShellBinding): RetainedShellBinding? =
        if (approved) binding() else null
    fun brokerCurrent(owned: RetainedShellBinding, current: RetainedShellBinding?, alive: Boolean) =
        owned == current && alive
    fun snapshot() = children.snapshot()
    fun suspend() = children.invalidate()
    fun current(captured: Long) = children.permits(captured, true)
    fun permits(captured: Long, enabled: Boolean, connected: Boolean, admitted: Boolean) =
        children.permits(captured, enabled && connected && admitted)
}

internal class RetainedShellBootstrapBackoff {
    private var binding: RetainedShellBinding? = null
    private var failure: Exception? = null
    private var retryAt = 0L
    private var failedSource: Any? = null
    fun failed(scope: RetainedShellBinding, error: Exception, now: Long, source: Any? = null) {
        binding = scope; failure = error; retryAt = now + 20_000; failedSource = source
    }
    fun reset() { binding = null; failure = null; retryAt = 0; failedSource = null }
    fun connected(scope: RetainedShellBinding) { if (scope == binding) reset() }
    fun requireStart(scope: RetainedShellBinding, now: Long, busy: Boolean, source: Any? = null) {
        if (busy) throw ShellBootstrapBusy()
        if (scope != binding) reset()
        if (now < retryAt && (source == null || source === failedSource))
            throw (failure ?: IllegalStateException("unavailable"))
    }
}

internal fun retainedShellStartExpiry(joinDeadline: Long, now: Long): Long = maxOf(joinDeadline, now + 8_000)

internal class ShellBootstrapBusy : IllegalStateException("shell_bootstrap_busy")

internal class RetainedShellBootstrapJoin(
    private val now: () -> Long,
    private val pause: (Long) -> Unit = Thread::sleep,
    private val diagnostic: (String) -> Unit = {},
    private val lifetimeMs: Long = 8_000,
) {
    fun <T : Any> await(admitted: () -> Boolean, poll: (Long) -> T?): T {
        val deadline = now() + lifetimeMs
        var waiting = false
        while (true) {
            check(admitted()) { "permission" }
            val remaining = deadline - now()
            if (remaining <= 0) {
                diagnostic("shell_bootstrap_busy decision=retry")
                throw ShellBootstrapBusy()
            }
            poll(deadline)?.let {
                if (waiting) diagnostic("shell_bootstrap_joined decision=ready")
                return it
            }
            if (!waiting) { waiting = true; diagnostic("shell_bootstrap_join decision=wait") }
            pause(minOf(25, remaining))
        }
    }
}
