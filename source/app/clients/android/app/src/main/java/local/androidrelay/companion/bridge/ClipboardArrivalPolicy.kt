package local.androidrelay.companion.bridge

internal object ClipboardArrivalPolicy {
    fun shouldApply(observedAt: Long?, latestPhoneCopyAt: Long): Boolean =
        observedAt == null || latestPhoneCopyAt <= observedAt
}
