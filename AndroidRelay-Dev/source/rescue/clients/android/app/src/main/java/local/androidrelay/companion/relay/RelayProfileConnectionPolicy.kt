package local.androidrelay.companion.relay

internal object RelayProfileConnectionPolicy {
    fun relayConfigurations(configurations: List<RelayConfiguration>, connected: Boolean, mobileDataEnabled: Boolean): List<RelayConfiguration> =
        if (connected && mobileDataEnabled) configurations.filterNot { it.localOnly } else emptyList()

    fun keepsRelayForeground(configurations: List<RelayConfiguration>, connected: Boolean, mobileDataEnabled: Boolean): Boolean =
        relayConfigurations(configurations, connected, mobileDataEnabled).isNotEmpty()
}
