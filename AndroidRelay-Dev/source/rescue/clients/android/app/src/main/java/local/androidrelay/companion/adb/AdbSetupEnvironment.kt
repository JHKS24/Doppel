package local.androidrelay.companion.adb

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.provider.Settings
import local.androidrelay.companion.clipboard.NativeClipboardBridge

internal fun phoneOnWifi(context: Context): Boolean {
    val cm = context.getSystemService(ConnectivityManager::class.java)
    return cm.allNetworks.any { cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true }
}

internal fun adbSetupState(context: Context): AdbSetupGuide.Input {
    val readiness = OnDeviceAdb.screenReadiness(context)
    val configuration = local.androidrelay.companion.relay.RelayConfigurationStore.load(context)
    val macApproved = configuration == null || OnDeviceAdb.gatewayApproved(context, configuration)
    return readiness.forGuide(AdbSetupGuide.Input(
        supported = Build.VERSION.SDK_INT >= 31,
        wifi = phoneOnWifi(context),
        developer = Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1,
        wireless = Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1,
        paired = OnDeviceAdb.isPaired(context), active = readiness.adbReady && macApproved, macApproved = macApproved,
        configured = OnDeviceAdb.isConfigured(context),
        canStartWireless = OnDeviceAdb.gatewayApproved(context, configuration) &&
            context.checkSelfPermission(android.Manifest.permission.WRITE_SECURE_SETTINGS) == android.content.pm.PackageManager.PERMISSION_GRANTED,
        portReady = AdbPairingService.pairingPort > 0, phase = OnDeviceAdb.phase, failure = OnDeviceAdb.failure))
}
