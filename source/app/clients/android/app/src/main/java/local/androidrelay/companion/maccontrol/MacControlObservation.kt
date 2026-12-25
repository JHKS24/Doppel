package local.androidrelay.companion.maccontrol

internal class MacControlObservation(
    private val schedule: (Long, Runnable) -> (() -> Unit),
    private val read: () -> Unit,
    private val intervalMs: Long = 4_000,
) {
    init { require(intervalMs in 3_000..5_000) }
    private var visible = false
    private var connected = false
    private var supported = false
    private var pending = emptySet<MacControlAction>()
    private val editing = mutableSetOf<MacControlAction>()
    private var generation = 0L
    private var cancellation: (() -> Unit)? = null
    val mayRead: Boolean get() = visible && connected && supported && editing.isEmpty() && pending.isEmpty()
    val mayApplySnapshot: Boolean get() = editing.isEmpty() && pending.none { it != MacControlAction.GET_STATE }
    fun blocksField(action: MacControlAction) = action in editing || action in pending
    fun publication(state: MacControlUiState, failed: MacControlAction?) =
        if (failed != null && failed in sliders && !blocksField(failed)) state.copy(adjustmentFailure = state.message) else state
    fun beginInteraction(action: MacControlAction) {
        require(action in sliders)
        editing.add(action)
    }
    fun endInteraction(action: MacControlAction) { editing.remove(action) }
    fun clearInteractions() { editing.clear() }
    fun update(visible: Boolean, connected: Boolean, supported: Boolean, pending: Set<MacControlAction>) {
        this.visible = visible; this.connected = connected; this.supported = supported; this.pending = pending.toSet()
        if (visible && connected && supported) scheduleNext() else stopTimer()
    }
    fun reset() {
        stopTimer(); editing.clear(); pending = emptySet(); visible = false; connected = false; supported = false
    }
    private fun stopTimer() { generation++; cancellation?.invoke(); cancellation = null }
    private fun scheduleNext() {
        if (cancellation != null || !visible || !connected || !supported) return
        val owner = generation
        cancellation = schedule(intervalMs, Runnable {
            if (owner != generation) return@Runnable
            cancellation = null
            if (mayRead) read()
            scheduleNext()
        })
    }
    companion object { private val sliders = setOf(MacControlAction.SET_BRIGHTNESS, MacControlAction.SET_VOLUME) }
}
