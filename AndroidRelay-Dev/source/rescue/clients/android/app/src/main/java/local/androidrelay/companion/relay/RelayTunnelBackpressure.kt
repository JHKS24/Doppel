package local.androidrelay.companion.relay

internal class RelayNativeCapacity {
    private val revisions = LongArray(4)
    private var closed = false
    @Synchronized fun revision(lane: Int) = revisions[lane]
    @Synchronized fun signal(lane: Int) {
        if (lane !in revisions.indices) return
        revisions[lane]++
        notifyWaiters()
    }
    @Synchronized fun signalAll() { revisions.indices.forEach { revisions[it]++ }; notifyWaiters() }
    @Synchronized fun close() { closed = true; notifyWaiters() }
    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    @Synchronized fun awaitChange(lane: Int, after: Long, remainingNs: Long): Boolean {
        val started = System.nanoTime()
        var remaining = remainingNs
        while (!closed && revisions[lane] == after && remaining > 0) {
            (this as java.lang.Object).wait(remaining / 1_000_000, (remaining % 1_000_000).toInt())
            remaining = remainingNs - (System.nanoTime() - started)
        }
        return !closed
    }
    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    private fun notifyWaiters() { (this as java.lang.Object).notifyAll() }
}
