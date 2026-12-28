package local.androidrelay.companion.bridge

internal object ClipboardArrivalPolicy {
    const val AUTOMATIC_COPY_LIFETIME_MILLISECONDS = 120_000L

    fun shouldApply(observedAt: Long?, latestPhoneCopyAt: Long, sdk: Int, now: Long, sensitive: Boolean = false): Boolean = when {
        observedAt == null -> true
        latestPhoneCopyAt > 0 -> latestPhoneCopyAt <= observedAt
        sensitive || sdk !in 29..30 -> true
        else -> now - observedAt < AUTOMATIC_COPY_LIFETIME_MILLISECONDS
    }
}
