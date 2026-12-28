package local.androidrelay.companion.relay

internal class GoogleVideoAdaptation(private val maximumSize: Int, nowMillis: Long,
    private val maximumFPS: Int = 60) {
    private var level = 0
    private var changedAt = nowMillis
    private var healthySince: Long? = null
    private var pressureSince: Long? = null
    private var previousPackets: Double? = null
    private var previousDelay: Double? = null
    var intervalQueueMillis: Double? = null
        private set
    private fun size(at: Int) = when (at) {
        4 -> maxOf(minOf(maximumSize, 1280), maximumSize * 3 / 4)
        5 -> maxOf(minOf(maximumSize, 1280), maximumSize * 2 / 3)
        else -> maximumSize
    }
    private fun fps(at: Int) = minOf(maximumFPS, when (at) {
        1 -> 45
        2 -> 30
        3, 4 -> 20
        5 -> 15
        else -> maximumFPS
    })
    val currentSize: Int get() = size(level)
    val currentFPS: Int get() = fps(level)

    private fun nextLevel(steps: IntProgression) =
        steps.firstOrNull { fps(it) != currentFPS || size(it) != currentSize }

    private fun breakWindow() {
        healthySince = null; pressureSince = null
    }

    fun update(nowMillis: Long, packets: Double?, totalDelaySeconds: Double?,
        targetBitrate: Double? = null, fullResolutionPixels: Int? = null): Boolean {
        if (packets == null || totalDelaySeconds == null || !packets.isFinite() ||
            !totalDelaySeconds.isFinite() || packets < 0 || totalDelaySeconds < 0) {
            intervalQueueMillis = null; breakWindow()
            previousPackets = null; previousDelay = null
            return false
        }
        val oldPackets = previousPackets
        val oldDelay = previousDelay
        previousPackets = packets; previousDelay = totalDelaySeconds
        if (oldPackets == null || oldDelay == null || packets < oldPackets || totalDelaySeconds < oldDelay) {
            intervalQueueMillis = null; breakWindow()
            return false
        }
        if (packets == oldPackets) {
            intervalQueueMillis = null
            pressureSince = null
            return false
        }
        val count = packets - oldPackets
        val queue = (totalDelaySeconds - oldDelay) * 1_000 / count
        intervalQueueMillis = queue
        val congested = queue >= 40
        if (congested) {
            healthySince = null
            val next = nextLevel(level + 1..5) ?: return false
            if (pressureSince == null) pressureSince = nowMillis
            val hold = if (next <= 3) 4_000 else 8_000
            if (nowMillis - pressureSince!! < hold || nowMillis - changedAt < hold) return false
            level = next
            pressureSince = nowMillis
        } else {
            pressureSince = null
            if (queue > 15) {
                healthySince = null
                return false
            }
            val next = nextLevel(level - 1 downTo 0) ?: return false
            if (healthySince == null) healthySince = nowMillis
            if (nowMillis - healthySince!! < 2_000 || nowMillis - changedAt < 2_000) return false
            level = next
            healthySince = nowMillis
        }
        changedAt = nowMillis
        return true
    }
}
