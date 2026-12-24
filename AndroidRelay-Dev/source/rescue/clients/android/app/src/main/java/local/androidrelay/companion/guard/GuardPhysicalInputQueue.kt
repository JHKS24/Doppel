package local.androidrelay.companion.guard

internal class GuardPhysicalInputQueue {
    data class Sample(val action: Int, val time: Long, val x: Int, val y: Int, val count: Int)
    private val pending = ArrayDeque<Sample>()
    fun offer(sample: Sample): Boolean {
        val previous = pending.lastOrNull()
        if (sample.action == 2 && sample.count == 1 && previous?.action == 2 && previous.count == 1)
            pending.removeLast()
        if (pending.size >= 64) return false
        pending.addLast(sample)
        return true
    }
    fun poll(): Sample? = pending.removeFirstOrNull()
    fun clear() = pending.clear()
}
