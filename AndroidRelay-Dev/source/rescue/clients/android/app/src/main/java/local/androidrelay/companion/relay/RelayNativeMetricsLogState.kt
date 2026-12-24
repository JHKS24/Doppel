package local.androidrelay.companion.relay

internal class RelayNativeMetricsLogState {
    private var process = LongArray(3)
    private val lanes = mutableMapOf<Int, LongArray>()

    fun processChanged(sample: LongArray): Boolean {
        val counters = sample.copyOfRange(1, 4)
        return (!process.contentEquals(counters)).also { process = counters }
    }

    fun laneChanged(lane: Int, send: LongArray, receive: LongArray): Boolean {
        val counters = LongArray(7) { index -> if (index < 5) send[index + 1] else receive[index - 4] }
        val previous = lanes[lane] ?: LongArray(7)
        return (!previous.contentEquals(counters)).also { lanes[lane] = counters }
    }
}
