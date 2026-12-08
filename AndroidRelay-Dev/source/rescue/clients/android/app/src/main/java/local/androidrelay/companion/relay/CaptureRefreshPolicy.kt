package local.androidrelay.companion.relay

internal class CaptureRefreshPolicy {
    enum class Action { OBSERVE, REBIND, REPLACE }
    private var lastReplacement: Long? = null
    fun replaced(now: Long) { lastReplacement = now }
    fun <T> refresh(now: Long, geometryChanged: Boolean, generationFrames: Long, lastRealFrameAt: Long,
                    surface: T, width: Int, height: Int, start: (T, Int, Int) -> Unit, replace: () -> Unit): Action {
        val action = action(now, geometryChanged, generationFrames, lastRealFrameAt)
        when (action) {
            Action.REPLACE -> replace()
            Action.REBIND -> { start(surface, width, height); replaced(now) }
            Action.OBSERVE -> Unit
        }
        return action
    }
    private fun action(now: Long, geometryChanged: Boolean, generationFrames: Long, lastRealFrameAt: Long): Action {
        if (geometryChanged) return Action.REPLACE
        val last = lastReplacement
        if (last != null && now >= last && now - last in 0 until 1500) return Action.OBSERVE
        if (generationFrames > 0 && lastRealFrameAt > 0 && now >= lastRealFrameAt && now - lastRealFrameAt in 0 until 1500) return Action.OBSERVE
        return if (generationFrames == 0L) Action.REBIND else Action.REPLACE
    }
}
