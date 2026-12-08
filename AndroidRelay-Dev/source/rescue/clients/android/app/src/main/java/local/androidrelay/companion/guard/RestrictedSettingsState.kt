package local.androidrelay.companion.guard

import android.app.AppOpsManager
import android.content.Context
import android.os.Build
import android.os.Process

internal enum class RestrictedSettingsState {
    ALLOWED, RESTRICTED, UNKNOWN;

    companion object {
        private const val OP = "android:access_restricted_settings"

        fun read(context: Context): RestrictedSettingsState {
            if (Build.VERSION.SDK_INT < 33) return ALLOWED
            return try {
                of(context.getSystemService(AppOpsManager::class.java)
                    .unsafeCheckOpNoThrow(OP, Process.myUid(), context.packageName))
            } catch (_: Exception) { UNKNOWN }
        }

        fun of(mode: Int): RestrictedSettingsState = when (mode) {
            AppOpsManager.MODE_ALLOWED -> ALLOWED
            AppOpsManager.MODE_ERRORED, AppOpsManager.MODE_IGNORED -> RESTRICTED
            else -> UNKNOWN
        }
    }
}
