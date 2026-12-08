package local.androidrelay.companion.product

internal object ProductNotice {
    const val FIRST_RUN_MESSAGE = "Mac에서 이 폰을 USB나 같은 Wi-Fi로 페어링해 주세요."
    const val FIRST_RUN_ACTION = "권한 확인"

    fun firstRunNeeded(onboarded: Boolean, connected: Boolean, paired: Boolean, requiredMissing: Boolean): Boolean =
        !onboarded && !connected && (!paired || requiredMissing)

    fun countsAsOnboarded(paired: Boolean, requiredMissing: Boolean): Boolean = paired && !requiredMissing
}
