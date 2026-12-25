package local.androidrelay.companion.adb

internal object ScreenPreparationState {
    const val READY = "ready"
    const val RESTARTED = "restarted"
    const val UNTRUSTED = "untrusted"
    const val WAITING = "waiting"
    fun of(ready: Boolean, trustRefused: Boolean, preparedBoot: Int, boot: Int): String = when {
        ready -> READY
        trustRefused -> UNTRUSTED
        boot >= 0 && preparedBoot in 0 until boot -> RESTARTED
        else -> WAITING
    }
}

internal data class AdbScreenReadiness(val adbReady: Boolean, val approvedBrokerAlive: Boolean,
                                     val approvedHelperReady: Boolean = false) {
    val ready: Boolean get() = adbReady || approvedBrokerAlive || approvedHelperReady
    fun forGuide(input: AdbSetupGuide.Input): AdbSetupGuide.Input =
        if (approvedBrokerAlive && input.macApproved) input.copy(active = true, failure = input.failure
            .takeIf { it == AdbSetupGuide.CLIPBOARD_FAILURE || it == AdbSetupGuide.UNTRUSTED_FAILURE }.orEmpty()) else input
}
