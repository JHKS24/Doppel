package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.bridge.NativeLANRuntime

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.util.Base64
import local.androidrelay.companion.device.DeviceStateCollector
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.relay.RelayDeviceIdentity
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import local.androidrelay.companion.relay.RelayConfigurationStore

object ProductDevice {
    private val passive = PresentationSnapshot<Pair<local.androidrelay.companion.device.DeviceStateSnapshot, JSONObject?>>()
    internal fun dataUsageCompleted(usage: JSONObject?) {
        passive.update { it.first to usage }
        ProductSignals.changed()
    }
    internal fun installationUserId(uid: Int = android.os.Process.myUid()): Int = uid / 100000
    fun status(context: Context, refreshPassive: Boolean = true, recipientAdb: Pair<Boolean, Boolean>? = null,
        includeBluetooth: Boolean = true): JSONObject = ProductStatusTiming.trace(
        ProductStatusTiming.Action.STATUS, ProductStatusTiming.Scope.DEVICE) {
        ProductStatusTiming.measure(ProductStatusTiming.Phase.STARTUP) { ProductStorage.startup(context) }
        ProductReadMetrics.statusReads.incrementAndGet()
        if (refreshPassive) ProductStatusTiming.measure(ProductStatusTiming.Phase.NOTIFICATIONS) { ProductSignals.captureNotifications() }
        val settings = ProductSettings(context)
        val readiness = ProductReadinessSnapshot(
            { recipientAdb?.first ?: local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(context) },
            { recipientAdb?.second ?: local.androidrelay.companion.adb.OnDeviceAdb.isScreenReady(context) })
        val (battery, usage) = ProductStatusTiming.measure(ProductStatusTiming.Phase.PASSIVE_READ) {
            passive.read(ProductSignals.presentationRevision(), refreshPassive) {
            ProductReadMetrics.passiveStatusReads.incrementAndGet()
            ProductStatusTiming.measure(ProductStatusTiming.Phase.BATTERY) { DeviceStateCollector.read(context) } to
                ProductStatusTiming.measure(ProductStatusTiming.Phase.DATA_USAGE) { ProductDataUsage.read(context) }
            }
        }
        val appInfo = ProductStatusTiming.measure(ProductStatusTiming.Phase.PACKAGE) { context.packageManager.getPackageInfo(context.packageName, 0) }
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val caps = ProductStatusTiming.measure(ProductStatusTiming.Phase.NETWORK) { cm.getNetworkCapabilities(cm.activeNetwork) }
        val relayConfigured = ProductStatusTiming.measure(ProductStatusTiming.Phase.CONFIGURATION) { synchronized(RelayConfigurationStore) {
            val configuration = RelayConfigurationStore.load(context)
            if (RelayConfigurationStore.readFailure == null) configuration != null && !configuration.localOnly else null
        } }
        val networkKind = ProductNetworkKind.from(caps != null,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true)
        val network = when { caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true -> "Wi-Fi"
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true -> UiText.text("모바일 데이터"); else -> null }
        JSONObject().put("revision",ProductSignals.revision()).put("protocolVersion",2).put("deviceID",RelayDeviceIdentity.read(context))
            .put("observerHealth", local.androidrelay.companion.relay.RelayObserverHealth.json())
            .put("actionReceiptsAvailable", true)
            .put("screenGuard", ProductScreenGuardStatus.read(context))
            .put("publicationFailures", local.androidrelay.companion.relay.RelayPublicationHealth.json())
            .put("internetRelay", ProductInternetRelay.status(settings.mobileDataEnabled, relayConfigured,
                settings.connected, local.androidrelay.companion.relay.RelayRuntimeState.connection.phase))
            .put("notificationRevision", ProductSignals.notificationRevision())
            .put("presentationRevision", ProductSignals.presentationRevision())
            .put("mediaRevision", ProductSignals.mediaRevision())
            .put("outgoingRevision", ProductSignals.outgoingRevision())
            .put("clipboardRevision", if (settings.allows("clipboard")) local.androidrelay.companion.bridge.ClipboardBridgeStore.revision(context) else JSONObject.NULL)
            .put("clipboardImageRevision", if (settings.allows("clipboard")) ProductSignals.clipboardImageRevision() else JSONObject.NULL)
            .put("eventDrivenUpdates", local.androidrelay.companion.relay.RelayObserverHealth.registrations.let {
                it.isNotEmpty() && it.values.all { registration -> registration.status == local.androidrelay.companion.relay.RelayObserverStatus.REGISTERED }
            })
            .put("phoneFeatureEnableSupported", true).put("phoneFilePickerRequestsSupported", true).put("phoneFoldersSupported", true).put("groupMMSRepliesSupported", true).put("appPackage", context.packageName)
            .put("appUserId", installationUserId())
            .put("appVersionCode", appInfo.longVersionCode)
            .put("appVersionName", appInfo.versionName)
            .put("messageRevision", if (settings.allows("messages")) ProductSignals.messageRevision() else JSONObject.NULL)
            .put("callRevision", if (settings.allows("calls")) ProductSignals.callRevision() else JSONObject.NULL)
            .put("name",android.os.Build.MODEL).put("batteryPercent",battery.batteryPercent ?: JSONObject.NULL)
            .put("isInteractive", context.getSystemService(android.os.PowerManager::class.java).isInteractive)
            .put("isMetered", cm.isActiveNetworkMetered).put("networkKind", networkKind.wire)
            .put("cellularUsageToday", usage ?: JSONObject.NULL)
            .put("chargeCompletionEpochMilliseconds", battery.chargeCompletionEpochMilliseconds ?: JSONObject.NULL)
            .put("isCharging",battery.isCharging).put("network",network ?: JSONObject.NULL).put("policy",settings.policy())
            .put("phoneHotspotAddresses", NativeLANRuntime.hotspotAddresses?.let { JSONArray(it) } ?: JSONObject.NULL)
            .put("localAppEndpoints", JSONArray(NativeLANRuntime.reportedEndpoints))
            .put("localADBEndpoint", ProductStatusTiming.measure(ProductStatusTiming.Phase.LOCAL_ADB) { localADBEndpoint(context, cm, readiness) } ?: JSONObject.NULL)
            .put("usbDebuggingEnabled", local.androidrelay.companion.adb.ConnectionDebugging.usbEnabled(context))
            .put("wirelessDebuggingEnabled", android.provider.Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1)
            .put("phoneAdbCanUserEnable", context.checkSelfPermission(android.Manifest.permission.WRITE_SECURE_SETTINGS) == android.content.pm.PackageManager.PERMISSION_GRANTED)
            .put("phoneAdbPaired", ProductStatusTiming.measure(ProductStatusTiming.Phase.ADB_PAIRED) { readiness.approved })
            .put("phoneAdbReady", ProductStatusTiming.measure(ProductStatusTiming.Phase.ADB_READY) { readiness.ready })
            .put("notificationsReady",RelayNotificationListenerService.isConnected())
            .put("photosReady", ProductPermissions.hasPhotoAccess(context))
            .put("pauseNotificationsOnCellular", settings.pauseNotificationsOnCellular)
            .put("allowMacResume", settings.allowMacResume)
            .put("notificationUpdatesPaused", settings.notificationUpdatesPaused)
            .put("messagesReady",ProductStatusTiming.measure(ProductStatusTiming.Phase.MESSAGE_PERMISSIONS) { granted(context,Manifest.permission.READ_SMS) }).put("sendReady",ProductStatusTiming.measure(ProductStatusTiming.Phase.MESSAGE_PERMISSIONS) { granted(context,Manifest.permission.SEND_SMS) })
            .put("bluetoothAudio", if (includeBluetooth && settings.allows("calls")) ProductStatusTiming.measure(ProductStatusTiming.Phase.BLUETOOTH) { ProductBluetoothAudio.status(context) }
                else JSONObject().put("available", false).put("devices", JSONArray()))
            .put("callsReady",ProductStatusTiming.measure(ProductStatusTiming.Phase.CALL_PERMISSIONS) { granted(context,Manifest.permission.READ_CALL_LOG) }).put("contactsReady",ProductStatusTiming.measure(ProductStatusTiming.Phase.CALL_PERMISSIONS) { granted(context,Manifest.permission.READ_CONTACTS) })
            .put("pausedUntil",settings.pausedUntil).put("connected",settings.connected)
            .put("dnd", ProductStatusTiming.measure(ProductStatusTiming.Phase.DND) { when(context.getSystemService(NotificationManager::class.java).currentInterruptionFilter) {
                NotificationManager.INTERRUPTION_FILTER_ALL -> "off"
                NotificationManager.INTERRUPTION_FILTER_PRIORITY -> "priority"
                NotificationManager.INTERRUPTION_FILTER_ALARMS -> "alarms"
                NotificationManager.INTERRUPTION_FILTER_NONE -> "none"
                else -> "unknown"
            } })
            .put("dndControl", ProductStatusTiming.measure(ProductStatusTiming.Phase.DND_CONTROL) { ProductDnd.status(context) })
            .put("findPhone", ProductStatusTiming.measure(ProductStatusTiming.Phase.FIND_PHONE) { ProductFindPhone.status() })
            .put("clipboardBackground", ProductStatusTiming.measure(ProductStatusTiming.Phase.CLIPBOARD) { local.androidrelay.companion.clipboard.BackgroundClipboard.diagnostics() })
    }

    private fun localADBEndpoint(context: Context, cm: ConnectivityManager, readiness: ProductReadinessSnapshot): String? {
        val configuration = RelayConfigurationStore.load(context) ?: return null
        val address = NativeLANRuntime.clientIPv4 ?: run {
            val network = cm.activeNetwork ?: return null
            val capabilities = cm.getNetworkCapabilities(network) ?: return null
            if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
                !(capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                  capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))) return null
            cm.getLinkProperties(network)?.linkAddresses?.firstOrNull {
                it.address is Inet4Address && it.address.isSiteLocalAddress
            }?.address?.hostAddress ?: return null
        }
        val wireless = android.provider.Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1
        val tlsPort = local.androidrelay.companion.relay.RelayAdbRoute.wirelessPort(context)
            .takeIf { it != 0 } ?: local.androidrelay.companion.adb.OnDeviceAdb.macListenerPort
        if (wireless && tlsPort in 1..65535 && tlsPort != 5555) return "$address:$tlsPort"
        if (readiness.approved) return null
        return "$address:${local.androidrelay.companion.relay.RelayAdbRoute.port(context, configuration)}"
    }
    @Suppress("DEPRECATION") fun icon(context: Context, packageName: String): JSONObject {
        require(packageName.length <=255 && packageName.matches(Regex("[A-Za-z0-9_]+(?:\\.[A-Za-z0-9_]+)+")))
        val revision = context.packageManager.getPackageInfo(packageName, 0).lastUpdateTime
        var rendered: ByteArray? = null
        fun render(): ByteArray {
            rendered?.let { return it }
            val icon = context.packageManager.getApplicationIcon(packageName)
            val bitmap = Bitmap.createBitmap(64,64,Bitmap.Config.ARGB_8888)
            val buffer = ByteArrayOutputStream()
            try { icon.setBounds(0,0,64,64); icon.draw(Canvas(bitmap)); check(bitmap.compress(Bitmap.CompressFormat.PNG,100,buffer)) }
            finally { bitmap.recycle() }
            return buffer.toByteArray().also { rendered = it }
        }
        val bytes = runCatching { ProductStorage.icon(context, packageName, revision, ::render) }.getOrElse { render() }
        return JSONObject().put("packageName", packageName).put("png", Base64.encodeToString(bytes, Base64.NO_WRAP))
    }

    fun granted(context:Context,permission:String) = context.checkSelfPermission(permission)==PackageManager.PERMISSION_GRANTED
}
