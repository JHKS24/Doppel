package local.androidrelay.companion.relay

internal class CaptureGeometryMonitor(private val read: () -> IntArray, private val nowMs: () -> Long) {
    private var lastReadMs: Long? = null

    fun refresh(): IntArray = read().also { lastReadMs = nowMs() }

    fun poll(): IntArray? {
        val previous = lastReadMs
        return if (previous == null || nowMs() - previous >= 5_000L) refresh() else null
    }
}
