package local.androidrelay.companion.product

import android.content.Context
import android.content.SharedPreferences
import local.androidrelay.companion.relay.RelayConfiguration
import local.androidrelay.companion.relay.RelayConfigurationStore

internal object PhoneMacResume {
    const val KEY = "allowMacResume"
    private val lock = Any()
    fun allowed(prefs: SharedPreferences): Boolean = synchronized(lock) { prefs.getBoolean(KEY, true) }
    fun setAllowed(prefs: SharedPreferences, value: Boolean) {
        synchronized(lock) {
            val before = allowed(prefs)
            if (!prefs.edit().putBoolean(KEY, value).commit()) {
                prefs.edit().putBoolean(KEY, before).apply()
                error("unavailable")
            }
        }
        ProductSignals.sharingStateChanged()
    }
    internal fun authorized(allow: Boolean, authenticated: RelayConfiguration, enabled: List<RelayConfiguration>): Boolean =
        allow && enabled.any { it.pairingID == authenticated.pairingID && it.encryptionKey == authenticated.encryptionKey }
    fun request(context: Context, authenticated: RelayConfiguration): Boolean = synchronized(lock) {
        val settings = ProductSettings(context)
        var accepted = false
        RelayConfigurationStore.withCommittedPairings(context) { profiles, _ ->
            if (authorized(settings.allowMacResume, authenticated, profiles)) {
                settings.resume()
                accepted = true
            }
        }
        accepted
    }
}
