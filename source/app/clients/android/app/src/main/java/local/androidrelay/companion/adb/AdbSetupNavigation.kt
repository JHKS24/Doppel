package local.androidrelay.companion.adb

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.service.quicksettings.TileService

internal object AdbSetupNavigation {
    fun intent(context: Context, state: AdbSetupGuide.Input): Intent {
        if (!state.wifi) return Intent(Settings.ACTION_WIFI_SETTINGS)
        if (!state.developer) return Intent(Settings.ACTION_DEVICE_INFO_SETTINGS)
            .putExtra(":settings:fragment_args_key", "software_info")
        val wireless = Intent(TileService.ACTION_QS_TILE_PREFERENCES).setPackage("com.android.settings")
            .putExtra(Intent.EXTRA_COMPONENT_NAME, ComponentName("com.android.settings",
                "com.android.settings.development.qstile.DevelopmentTiles\$WirelessDebugging"))
            .putExtra(":settings:fragment_args_key", "toggle_adb_wireless")
        if (wireless.resolveActivity(context.packageManager) != null) return wireless
        return Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)
            .putExtra(":settings:fragment_args_key", "toggle_adb_wireless")
    }
}
