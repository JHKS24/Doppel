package local.androidrelay.companion.relay

internal class CaptureRecovery {
    enum class Action { WAIT, RECREATE, STALLED }
    private var started = false
    private var createdAt = 0L
    private var baseline = 0L
    private var attempts = 0
    private var waiting = false
    private var previousDisplay: String? = null
    private var previousFrames = 0L
    var stalled = false
        private set
    fun connected(now: Long, frames: Long): Boolean {
        if (started) return false
        started = true
        created(now, frames, resetBudget = true)
        return true
    }
    fun created(now: Long, frames: Long, resetBudget: Boolean) {
        createdAt = now; baseline = frames; waiting = true; stalled = false
        if (resetBudget) attempts = 0
    }
    fun poll(now: Long, frames: Long, display: String): Action {
        if (previousDisplay != null && previousDisplay != "on" && display == "on") {
            created(now, maxOf(baseline, previousFrames), resetBudget = true)
        }
        previousDisplay = display
        previousFrames = frames
        if (frames > baseline) { waiting = false; stalled = false }
        if (!waiting) return Action.WAIT
        if (display != "on") { createdAt = now; return Action.WAIT }
        if (stalled) return Action.STALLED
        if (now - createdAt < 1500) return Action.WAIT
        if (attempts >= 3) { stalled = true; return Action.STALLED }
        attempts++; createdAt = now
        return Action.RECREATE
    }
}

internal class CaptureFrameCounter {
    data class Snapshot(val realFrames: Long, val lastRealFrameAt: Long, val generation: Long, val generationFrames: Long)
    @Volatile var realFrames = 0L
        private set
    @Volatile var lastRealFrameAt = 0L
        private set
    private var producerTimestamp = 0L
    @Volatile var generation = 0L
        private set
    @Volatile var generationFrames = 0L
        private set
    @Synchronized fun newSurface() {
        producerTimestamp = 0; generation++; generationFrames = 0; lastRealFrameAt = 0
    }
    @Synchronized fun snapshot() = Snapshot(realFrames, lastRealFrameAt, generation, generationFrames)
    @Synchronized fun frame(timestamp: Long, now: Long): Boolean {
        if (timestamp <= 0 || timestamp == producerTimestamp) return false
        producerTimestamp = timestamp; realFrames++; generationFrames++; lastRealFrameAt = now
        return true
    }
}
