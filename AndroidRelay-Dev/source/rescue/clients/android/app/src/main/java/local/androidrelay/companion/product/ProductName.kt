package local.androidrelay.companion.product

import local.androidrelay.companion.RelayIdentity

object ProductName {
    fun app(packageName: String): String = if (packageName.endsWith(".clone")) "Doppel" else "Android Relay"
    val app: String get() = RelayIdentity.displayName
}
