package local.androidrelay.companion.relay

import java.util.concurrent.atomic.AtomicLong

internal class GatewayPressureReceipt {
    private val peak = AtomicLong()

    fun record(milliseconds: Long) {
        peak.accumulateAndGet(milliseconds.coerceIn(0, 60000), ::maxOf)
    }

    fun <T> afterApplied(requestKeyFrame: Boolean, apply: () -> T): Pair<T, Long> {
        val value = apply()
        val sample = if (requestKeyFrame) peak.get() else peak.getAndSet(0)
        return value to sample
    }
}
