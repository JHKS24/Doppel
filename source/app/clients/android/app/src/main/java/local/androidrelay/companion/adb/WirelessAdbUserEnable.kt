package local.androidrelay.companion.adb

internal object WirelessAdbUserEnable {
    const val ACTION = "adbUserEnable"
    const val CAPABILITY = "adbUserEnableV1"
    data class Result(val outcome: String, val wirelessEnabled: Boolean, val reason: String? = null) {
        fun wire(): Map<String, Any?> = mapOf("outcome" to outcome, "wirelessEnabled" to wirelessEnabled, "reason" to reason)
    }
    fun execute(requestID: String, read: () -> WirelessAdbBootRecovery.Environment,
                saved: () -> WirelessAdbBootRecovery.State, previousRequest: () -> String?,
                authorized: () -> Boolean, persist: (WirelessAdbBootRecovery.State, String) -> Boolean,
                enable: () -> Boolean): Result {
        val before = read()
        fun blocked(reason: String) = Result("blocked", before.wireless, reason)
        if (!authorized() || !before.paired || !before.approved) return blocked("phoneNotTrusted")
        if (!before.connectionEnabled || !before.connected) return blocked("phoneHeld")
        if (!before.featureEnabled) return blocked("featureDisabled")
        if (before.wireless) return Result("alreadyEnabled", true)
        if (previousRequest() == requestID) return Result("alreadyRequested", false, "wirelessDebuggingOff")
        if (!before.wifi || !before.wifiAddressReady) return blocked("wifiOff")
        if (!before.unlocked) return blocked("phoneLocked")
        if (!before.canWriteSettings || !before.developerEnabled) return blocked("settingsPermissionRequired")
        val decision = WirelessAdbBootRecovery.prepare(saved(), before, explicit = true)
        if (!decision.enableWireless) return blocked("unavailable")
        if (!persist(decision.state, requestID)) return blocked("unavailable")
        val current = read()
        if (!authorized() || !current.canRestore || current.boot != before.boot) return blocked("authorityChanged")
        if (current.wireless) return Result("alreadyEnabled", true)
        if (!enable()) return blocked("settingsPermissionRequired")
        val observed = read()
        return if (observed.wireless) Result("enabled", true) else Result("blocked", false, "unavailable")
    }
}
