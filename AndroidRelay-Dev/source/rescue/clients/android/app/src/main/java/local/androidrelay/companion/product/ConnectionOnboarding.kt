package local.androidrelay.companion.product

import android.content.SharedPreferences

internal object ConnectionOnboarding {
    fun authenticated(preferences: SharedPreferences) {
        if (!preferences.getBoolean("onboarded", false))
            preferences.edit().putBoolean("onboarded", true).apply()
    }
}
