package local.androidrelay.companion.clipboard

internal class ClipboardCaptureHealth {
    enum class State { WAITING, HEALTHY, SENSITIVE, CAPTURE_FAILED, IMAGE_FAILED, PUBLISH_FAILED, DISABLED }
    @Volatile var state = State.WAITING
        private set
    @Volatile var lastSuccessRevision = 0L
        private set
    @Volatile var lastSuccessAt = 0L
        private set
    @Synchronized fun succeeded(revision: Long, now: Long) {
        lastSuccessRevision = revision; lastSuccessAt = now; state = State.HEALTHY
    }
    @Synchronized fun failed(value: State) { state = value }
    @Synchronized fun recovering() { if (state == State.DISABLED) state = State.WAITING }
    val failed: Boolean get() = state in setOf(State.CAPTURE_FAILED, State.IMAGE_FAILED, State.PUBLISH_FAILED)
}
