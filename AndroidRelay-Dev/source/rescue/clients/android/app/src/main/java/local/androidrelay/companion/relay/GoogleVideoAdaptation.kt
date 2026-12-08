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
    val currentSize: Int get() = when (level) {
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
    val currentFPS: Int get() = fps(level)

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
        val count = packets - oldPackets
        val queue = if (count > 0) (totalDelaySeconds - oldDelay) * 1_000 / count else 0.0
        intervalQueueMillis = queue
        val congested = queue >= 40
        val oldLevel = level
        if (congested) {
            healthySince = null
            if (pressureSince == null) pressureSince = nowMillis
            val hold = if (level < 3) 4_000 else 8_000
            if (nowMillis - pressureSince!! >= hold && nowMillis - changedAt >= hold &&
                level < 5) {
                level++; pressureSince = nowMillis
            }
        } else {
            pressureSince = null
            val canRestore = level > 0 && queue <= 15
            if (canRestore) {
                if (healthySince == null) healthySince = nowMillis
                if (nowMillis - healthySince!! >= 2_000 && nowMillis - changedAt >= 2_000) {
                    level--; healthySince = nowMillis
                }
            } else healthySince = null
        }
        if (level != oldLevel) changedAt = nowMillis
        return level != oldLevel
    }
}
