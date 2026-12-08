package local.androidrelay.companion.maccontrol

internal object PhoneFeatureEnableGate {
    const val CAPABILITY = "phoneFeatureEnableV1"
    data class Lease(val pairingID: String, val session: String)

    fun capture(pairingID: String?, session: String, capabilities: Set<String>, authenticated: Boolean): Lease? =
        if (authenticated && !pairingID.isNullOrBlank() && session.isNotBlank() && CAPABILITY in capabilities)
            Lease(pairingID, session) else null

    fun command(lease: Lease, pairingID: String?, session: String, connected: Boolean): MacControlCommand? =
        if (connected && lease.pairingID == pairingID && lease.session == session)
            MacControlCommand(MacControlAction.ENABLE_ALL_FEATURES) else null
}
