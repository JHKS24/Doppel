package local.androidrelay.companion

object RelayIdentity {
    val displayName: String get() = if (BuildConfig.RELAY_AUTHORITY_PREFIX == "local.androidrelay.clone") "Doppel" else "Android Relay"
    const val packageName = BuildConfig.APPLICATION_ID
    const val authorityPrefix = BuildConfig.RELAY_AUTHORITY_PREFIX
    const val bridgeAuthority = "$authorityPrefix.bridge"
    const val guardAuthority = "$authorityPrefix.guard"
    const val clipboardAuthority = "$authorityPrefix.clipboard.received"
    const val mmsAuthority = "$authorityPrefix.mms.outgoing"
    const val discoveryType = BuildConfig.RELAY_DISCOVERY_TYPE
    const val classNamespace = "local.androidrelay.companion"

    fun component(classSuffix: String): String = "$packageName/$classNamespace.$classSuffix"
}
