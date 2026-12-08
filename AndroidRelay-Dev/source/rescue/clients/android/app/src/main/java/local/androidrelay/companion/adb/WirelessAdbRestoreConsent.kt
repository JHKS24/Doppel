package local.androidrelay.companion.adb

internal object WirelessAdbRestoreConsent {
    const val CAPABILITY = "wirelessAdbRestoreConsentV1"
    const val STATE = "wirelessAdbRestoreState"
    const val SET = "wirelessAdbRestoreConsent"
    val actions = setOf(STATE, SET)

    fun requested(action: String, parameters: Map<String, Any?>): Boolean? {
        if (action == STATE) { require(parameters.isEmpty()) { "invalid" }; return null }
        require(action == SET && parameters.keys == setOf("allowed", "userInitiated") &&
            parameters["userInitiated"] == "true" && parameters["allowed"] in setOf("true", "false")) { "invalid" }
        return parameters.getValue("allowed") == "true"
    }

    fun checkpoint(saved: WirelessAdbBootRecovery.State, env: WirelessAdbBootRecovery.Environment): WirelessAdbBootRecovery.State {
        val observed = WirelessAdbBootRecovery.observe(saved, env)
        return observed.copy(pending = false, blockedThisBoot = observed.blockedThisBoot || !env.wireless)
    }

    fun state(pairingID: String, allowed: Boolean, saved: WirelessAdbBootRecovery.State,
              env: WirelessAdbBootRecovery.Environment): Map<String, Any?> = mapOf(
        "pairingID" to pairingID, "allowed" to allowed, "wirelessEnabled" to env.wireless,
        "status" to when {
            !allowed -> "disabled"
            !env.authorized || !env.developerEnabled || env.boot < 0 -> "unavailable"
            env.wireless -> "wirelessEnabled"
            saved.blockedThisBoot -> "blockedThisBoot"
            saved.pending -> "pending"
            else -> "nextBoot"
        })
}
