package local.androidrelay.companion.product.v4

import android.content.SharedPreferences
import local.androidrelay.companion.product.PhoneMacResume

internal object V4Capabilities {
    const val KEY_ALLOW_MAC_RESUME = PhoneMacResume.KEY
    @Volatile var remoteResumeOverride: Boolean? = null
    val remoteResume: Boolean get() = remoteResumeOverride ?: true
    fun allowMacResume(prefs: SharedPreferences) = PhoneMacResume.allowed(prefs)
    fun setAllowMacResume(prefs: SharedPreferences, value: Boolean) = PhoneMacResume.setAllowed(prefs, value)
}
