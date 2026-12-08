package local.androidrelay.companion.product

internal fun scheduleTrackpadTask(delay: Long, task: () -> Unit): () -> Unit {
    val handler = android.os.Handler(android.os.Looper.getMainLooper())
    val runnable = Runnable(task)
    handler.postDelayed(runnable, delay)
    return { handler.removeCallbacks(runnable) }
}

internal enum class TrackpadButton { LEFT, RIGHT }

internal enum class TrackpadScrollPhase { BEGIN, CHANGE, END }

internal data class TrackpadPortState(
    val connected: Boolean,
    val supported: Boolean,
    val active: Boolean,
    val generation: Long,
    val targetName: String,
    val reasonKey: String?,
)

internal interface ProductTrackpadPort {
    fun observe(listener: (TrackpadPortState) -> Unit): () -> Unit
    fun begin()
    fun cancelGesture()
    fun move(dx: Double, dy: Double)
    fun scroll(dx: Double, dy: Double, phase: TrackpadScrollPhase)
    fun button(button: TrackpadButton, down: Boolean)
    fun click(button: TrackpadButton)
    fun close()
}

internal object ProductTrackpadPorts {
    @Volatile var create: (() -> ProductTrackpadPort)? = null
    val available get() = create != null
}
