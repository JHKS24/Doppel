package local.androidrelay.companion.adb

internal data class AdbScreenReadiness(val adbReady: Boolean, val approvedBrokerAlive: Boolean,
                                     val approvedHelperReady: Boolean = false) {
    val ready: Boolean get() = adbReady || approvedBrokerAlive || approvedHelperReady
    fun forGuide(input: AdbSetupGuide.Input): AdbSetupGuide.Input =
        if (approvedBrokerAlive && input.macApproved) input.copy(active = true, failure = input.failure
            .takeIf { it == AdbSetupGuide.CLIPBOARD_FAILURE || it == AdbSetupGuide.UNTRUSTED_FAILURE }.orEmpty()) else input
}
