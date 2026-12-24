package local.androidrelay.companion.bridge

internal object ClipboardObservationTime {
    fun forPublication(observedAt: Long, now: Long): Long =
        observedAt.takeIf { it > 0 && it <= now + 5_000 } ?: now

    fun forCapture(copiedAt: Long, automatic: Boolean, now: Long): Long =
        if (automatic) copiedAt.takeIf { it > 0 } ?: now else now
}
