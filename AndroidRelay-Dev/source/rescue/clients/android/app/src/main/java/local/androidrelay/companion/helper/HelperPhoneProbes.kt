package local.androidrelay.companion.helper

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.StatFs
import android.provider.Settings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import local.androidrelay.companion.adb.OnDeviceAdb
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayPhoneSessions
import org.json.JSONArray
import org.json.JSONObject
import java.net.Inet4Address
import java.net.Inet6Address

internal class PhoneHelperProbeSource(context: Context, private val target: HelperTarget) : HelperProbeSource {
    private val app = context.applicationContext
    private val settings = ProductSettings(app)
    private val endpoints = HelperPhoneReachability(
        relayEndpoint = { RelayConfigurationStore.helperProbeRelayEndpoint(target.peerBinding)?.let { HelperProbeEndpoint(it.first, it.second) } },
        peerState = {
            val session = RelayPhoneSessions.current(target.peerBinding)
            val route = session?.paths?.kind?.name?.takeIf { it in RelayPhoneSessions.helperLiveKinds(target.peerBinding) }
            HelperProbePeerState(route, session != null && route != null)
        },
        tcp = HelperPhoneTCPProbe({ AndroidHelperTCPPlatform(app) }),
    )

    override suspend fun collect(id: String, arguments: JSONObject): HelperProbeSnapshot = withContext(Dispatchers.IO) {
        if (id == "endpoint.reachability") return@withContext endpoints.collect(arguments)
        if (arguments.length() != 0) throw HelperFailure(HelperError.INVALID)
        when (id) {
            "phone.network" -> network()
            "phone.wifi" -> wifi()
            "phone.power" -> power()
            "phone.doppel" -> doppel()
            "phone.notifications" -> notifications()
            else -> throw HelperFailure(HelperError.UNSUPPORTED)
        }
    }

    private fun network(): HelperProbeSnapshot {
        val fields = linkedMapOf<String, HelperProbeField>()
        val names = listOf("activeNetwork", "transports", "validated", "captivePortal", "metered", "vpn", "interfaceName", "defaultRoute", "ipv4AddressPresent", "ipv6AddressPresent")
        return phoneProbeSnapshot(names) {
            val cm = app.getSystemService(ConnectivityManager::class.java) ?: throw PhoneProbeUnreadable("serviceUnavailable")
            val network = cm.activeNetwork
            fields["activeNetwork"] = HelperProbeField.read(network != null)
            if (network == null) {
                names.drop(1).forEach { fields[it] = HelperProbeField.unreadable("noActiveNetwork") }
            } else {
                fields["metered"] = phoneProbeRead { cm.isActiveNetworkMetered }
                val caps = cm.getNetworkCapabilities(network)
                if (caps == null) listOf("transports", "validated", "captivePortal", "vpn").forEach { fields[it] = HelperProbeField.unreadable("capabilitiesUnavailable") }
                else {
                    val transports = mutableListOf(NetworkCapabilities.TRANSPORT_WIFI to "wifi", NetworkCapabilities.TRANSPORT_CELLULAR to "cellular",
                        NetworkCapabilities.TRANSPORT_ETHERNET to "ethernet", NetworkCapabilities.TRANSPORT_VPN to "vpn",
                        NetworkCapabilities.TRANSPORT_BLUETOOTH to "bluetooth", NetworkCapabilities.TRANSPORT_WIFI_AWARE to "wifiAware",
                        NetworkCapabilities.TRANSPORT_LOWPAN to "lowpan")
                    if (Build.VERSION.SDK_INT >= 31) transports += NetworkCapabilities.TRANSPORT_USB to "usb"
                    if (Build.VERSION.SDK_INT >= 34) transports += NetworkCapabilities.TRANSPORT_THREAD to "thread"
                    if (Build.VERSION.SDK_INT >= 35) transports += NetworkCapabilities.TRANSPORT_SATELLITE to "satellite"
                    val observed = transports.filter { caps.hasTransport(it.first) }.map { it.second }
                    fields["transports"] = if (observed.isEmpty()) HelperProbeField.unreadable("transportUnavailable") else HelperProbeField.read(JSONArray(observed))
                    fields["validated"] = HelperProbeField.read(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))
                    fields["captivePortal"] = HelperProbeField.read(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL))
                    fields["vpn"] = HelperProbeField.read(caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN))
                }
                val link = cm.getLinkProperties(network)
                if (link == null) listOf("interfaceName", "defaultRoute", "ipv4AddressPresent", "ipv6AddressPresent").forEach { fields[it] = HelperProbeField.unreadable("linkPropertiesUnavailable") }
                else {
                    fields["interfaceName"] = phoneProbeRead { link.interfaceName }
                    fields["defaultRoute"] = HelperProbeField.read(link.routes.any { it.isDefaultRoute })
                    fields["ipv4AddressPresent"] = HelperProbeField.read(link.linkAddresses.any { it.address is Inet4Address })
                    fields["ipv6AddressPresent"] = HelperProbeField.read(link.linkAddresses.any { it.address is Inet6Address })
                }
            }
            fields
        }
    }

    @Suppress("DEPRECATION")
    private fun wifi(): HelperProbeSnapshot {
        val names = listOf("enabled", "connected", "rssiDbm", "signalLevel", "linkSpeedMbps")
        return phoneProbeSnapshot(names) {
            val wifi = app.getSystemService(WifiManager::class.java) ?: throw PhoneProbeUnreadable("serviceUnavailable")
            val enabled = phoneProbeRead { wifi.isWifiEnabled }
            val details = try {
                val info = wifi.connectionInfo ?: throw PhoneProbeUnreadable("wifiInfoUnavailable")
                phoneWifiFields(info.supplicantState?.name, info.rssi, info.linkSpeed) { WifiManager.calculateSignalLevel(it, 5) }
            } catch (error: Exception) {
                phoneProbeMissing(names.drop(1), error)
            }
            mapOf("enabled" to enabled) + details
        }
    }

    private fun power(): HelperProbeSnapshot {
        val battery = try {
            val intent = app.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            fun extra(name: String): Int? = intent?.takeIf { it.hasExtra(name) }?.getIntExtra(name, -1)
            phoneBatteryFields(extra(BatteryManager.EXTRA_LEVEL), extra(BatteryManager.EXTRA_SCALE), extra(BatteryManager.EXTRA_STATUS))
        } catch (error: Exception) { phoneProbeMissing(listOf("batteryPercent", "charging"), error) }
        val powerNames = listOf("interactive", "powerSave", "deviceIdle", "batteryOptimizationExempt")
        val power = phoneProbeSnapshot(powerNames) {
            val pm = app.getSystemService(PowerManager::class.java) ?: throw PhoneProbeUnreadable("serviceUnavailable")
            mapOf("interactive" to phoneProbeRead { pm.isInteractive }, "powerSave" to phoneProbeRead { pm.isPowerSaveMode },
                "deviceIdle" to phoneProbeRead { pm.isDeviceIdleMode }, "batteryOptimizationExempt" to phoneProbeRead { pm.isIgnoringBatteryOptimizations(app.packageName) })
        }
        return HelperProbeSnapshot(battery + power.fields)
    }

    private fun doppel(): HelperProbeSnapshot {
        fun permission(name: String) = phoneProbeRead { app.checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED }
        fun global(name: String) = try { phoneBooleanSetting(Settings.Global.getString(app.contentResolver, name)) }
            catch (error: Exception) { phoneProbeFailure(error) }
        return HelperProbeSnapshot(linkedMapOf(
            "appVersion" to phoneProbeRead { app.packageManager.getPackageInfo(app.packageName, 0).versionName },
            "appBuild" to phoneProbeRead { app.packageManager.getPackageInfo(app.packageName, 0).longVersionCode },
            "usbDebugging" to global("adb_enabled"), "wirelessDebugging" to global("adb_wifi_enabled"),
            "developerMode" to global(Settings.Global.DEVELOPMENT_SETTINGS_ENABLED),
            "debugWriteGranted" to permission(Manifest.permission.WRITE_SECURE_SETTINGS),
            "networkStateGranted" to permission(Manifest.permission.ACCESS_NETWORK_STATE),
            "wifiStateGranted" to permission(Manifest.permission.ACCESS_WIFI_STATE),
            "readSMSGranted" to permission(Manifest.permission.READ_SMS),
            "readContactsGranted" to permission(Manifest.permission.READ_CONTACTS),
            "readCallLogGranted" to permission(Manifest.permission.READ_CALL_LOG),
            "phoneStateGranted" to permission(Manifest.permission.READ_PHONE_STATE),
            "shellReady" to phoneProbeRead { OnDeviceAdb.isReady(app) },
            "connectionIntended" to phoneProbeRead { settings.connected },
            "activeRoutes" to phoneProbeRead { JSONArray(RelayPhoneSessions.helperLiveKinds(target.peerBinding)) },
            "appStorageAvailableBytes" to phoneProbeRead { StatFs(app.filesDir.absolutePath).availableBytes },
        ))
    }

    private fun notifications(): HelperProbeSnapshot {
        val manager = app.getSystemService(NotificationManager::class.java)
        return HelperProbeSnapshot(linkedMapOf(
            "featureEnabled" to phoneProbeRead { settings.enabled("notifications") },
            "accessGranted" to phoneProbeRead { manager?.isNotificationListenerAccessGranted(ComponentName(app, RelayNotificationListenerService::class.java)) },
            "listenerConnected" to phoneProbeRead { RelayNotificationListenerService.isConnected() },
            "policyPaused" to phoneProbeRead { settings.notificationUpdatesPaused },
            "appNotificationsEnabled" to phoneProbeRead { manager?.areNotificationsEnabled() },
        ))
    }
}

internal class PhoneProbeUnreadable(val reason: String) : Exception(reason)
internal fun phoneProbeFailure(error: Exception): HelperProbeField {
    if (error is CancellationException) throw error
    return HelperProbeField.unreadable(when (error) {
        is PhoneProbeUnreadable -> error.reason
        is SecurityException -> "permissionDenied"
        is UnsupportedOperationException -> "unsupported"
        else -> "readFailed"
    })
}
internal fun phoneProbeRead(read: () -> Any?): HelperProbeField = try {
    read()?.let(HelperProbeField::read) ?: HelperProbeField.unreadable("unavailable")
} catch (error: Exception) { phoneProbeFailure(error) }
private fun phoneProbeMissing(names: List<String>, error: Exception) = names.associateWith { phoneProbeFailure(error) }
private fun phoneProbeSnapshot(names: List<String>, read: () -> Map<String, HelperProbeField>): HelperProbeSnapshot =
    HelperProbeSnapshot(try { read() } catch (error: Exception) { phoneProbeMissing(names, error) })

internal fun phoneBooleanSetting(value: String?): HelperProbeField = when (value) {
    "0" -> HelperProbeField.read(false)
    "1" -> HelperProbeField.read(true)
    null -> HelperProbeField.unreadable("unavailable")
    else -> HelperProbeField.unreadable("unsupportedValue")
}

internal fun phoneBatteryFields(level: Int?, scale: Int?, status: Int?): Map<String, HelperProbeField> = mapOf(
    "batteryPercent" to if (level != null && scale != null && scale > 0 && level in 0..scale)
        HelperProbeField.cached((level.toLong() * 100 / scale).toInt()) else HelperProbeField.unreadable("batteryLevelUnavailable"),
    "charging" to when (status) {
        BatteryManager.BATTERY_STATUS_CHARGING, BatteryManager.BATTERY_STATUS_FULL -> HelperProbeField.cached(true)
        BatteryManager.BATTERY_STATUS_DISCHARGING, BatteryManager.BATTERY_STATUS_NOT_CHARGING -> HelperProbeField.cached(false)
        else -> HelperProbeField.unreadable("batteryStatusUnavailable")
    },
)

internal fun phoneWifiFields(state: String?, rssi: Int?, speed: Int?, signal: (Int) -> Int): Map<String, HelperProbeField> {
    val connected = when (state) {
        "COMPLETED" -> true
        "DISCONNECTED", "INACTIVE", "SCANNING", "AUTHENTICATING", "ASSOCIATING", "ASSOCIATED", "FOUR_WAY_HANDSHAKE", "GROUP_HANDSHAKE", "DORMANT" -> false
        else -> null
    }
    val fields = linkedMapOf("connected" to (connected?.let(HelperProbeField::read) ?: HelperProbeField.unreadable("supplicantStateUnavailable")))
    val signalAvailable = connected == true && rssi != null && rssi in -126..-1
    fields["rssiDbm"] = if (signalAvailable) HelperProbeField.read(rssi!!) else HelperProbeField.unreadable("signalUnavailable")
    fields["signalLevel"] = if (signalAvailable) phoneProbeRead { signal(rssi!!).takeIf { it in 0..4 } } else HelperProbeField.unreadable("signalUnavailable")
    fields["linkSpeedMbps"] = if (connected == true && speed != null && speed > 0) HelperProbeField.read(speed) else HelperProbeField.unreadable("linkSpeedUnavailable")
    return fields
}
