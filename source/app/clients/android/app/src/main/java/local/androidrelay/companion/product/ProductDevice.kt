package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.bridge.NativeLANRuntime

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.os.UserManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.telephony.TelephonyManager
import android.util.Base64
import local.androidrelay.companion.device.DeviceStateCollector
import local.androidrelay.companion.notifications.NotificationPostingApp
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.relay.RelayDeviceIdentity
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import local.androidrelay.companion.relay.RelayConfigurationStore

object ProductDevice {
    private val passive = PresentationSnapshot<Pair<local.androidrelay.companion.device.DeviceStateSnapshot, JSONObject?>>()
    internal fun dataUsageCompleted(usage: JSONObject?) {
        passive.update { it.first to usage }
        ProductSignals.changed()
    }
    internal fun installationUserId(uid: Int = android.os.Process.myUid()): Int = uid / 100000
    fun status(context: Context, refreshPassive: Boolean = true, recipientAdb: Pair<Boolean, Boolean>? = null,
        includeBluetooth: Boolean = true, recipient: String? = null): JSONObject = ProductStatusTiming.trace(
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
        val caps = ProductStatusTiming.measure(ProductStatusTiming.Phase.NETWORK) { PhoneNetwork.active(context, cm) }
        val relayConfigured = ProductStatusTiming.measure(ProductStatusTiming.Phase.CONFIGURATION) { synchronized(RelayConfigurationStore) {
            val configuration = RelayConfigurationStore.load(context)
            if (RelayConfigurationStore.readFailure == null) configuration != null && !configuration.localOnly else null
        } }
        val networkKind = ProductNetworkKind.from(caps != null,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true,
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true)
        val network = when {
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true -> "Wi-Fi"
            caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true -> {
                val radio = if (granted(context, Manifest.permission.READ_PHONE_STATE))
                    runCatching { context.getSystemService(TelephonyManager::class.java).dataNetworkType }.getOrNull() else null
                when (radio) {
                    TelephonyManager.NETWORK_TYPE_NR -> "5G"
                    TelephonyManager.NETWORK_TYPE_LTE -> "LTE"
                    else -> UiText.text("모바일 데이터")
                }
            }
            else -> null
        }
        JSONObject().put("revision",ProductSignals.revision()).put("protocolVersion",2).put("deviceID",RelayDeviceIdentity.read(context))
            .put("actionReceiptsAvailable", true)
            .put("screenGuard", ProductScreenGuardStatus.read(context))
            .put("internetRelay", ProductInternetRelay.status(settings.mobileDataEnabled, relayConfigured,
                settings.connected, local.androidrelay.companion.relay.RelayRuntimeState.connection.phase))
            .put("notificationRevision", ProductSignals.notificationRevision())
            .put("notificationListEpoch", local.androidrelay.companion.relay.RelayObservations.publisher.sourceEpoch)
            .put("notificationListSequence", ProductSignals.notificationListSequence())
            .put("notificationPolicyRevision", local.androidrelay.companion.notifications.NotificationRetention.policyRevision())
            .put("presentationRevision", ProductSignals.presentationRevision())
            .put("applicationRevision", ProductSignals.applicationRevision())
            .put("mediaRevision", ProductSignals.mediaRevision())
            .put("outgoingRevision", ProductSignals.outgoingRevision())
            .put("photoLibraryRevision", if (settings.allows("photos")) ProductSignals.photoLibraryRevision() else JSONObject.NULL)
            .put("fileLibraryRevision", if (settings.allows("files")) ProductSignals.fileLibraryRevision() else JSONObject.NULL)
            .put("clipboardRevision", if (settings.allows("clipboard")) local.androidrelay.companion.bridge.ClipboardBridgeStore.revision(context) else JSONObject.NULL)
            .put("clipboardImageRevision", if (settings.allows("clipboard")) ProductSignals.clipboardImageRevision() else JSONObject.NULL)
            .put("eventDrivenUpdates", local.androidrelay.companion.relay.RelayObserverHealth.registrations.let {
                it.isNotEmpty() && it.values.all { registration -> registration.status == local.androidrelay.companion.relay.RelayObserverStatus.REGISTERED }
            })
            .put("messagesAnnounced", local.androidrelay.companion.relay.RelayObserverHealth.providerHealthy(
                local.androidrelay.companion.protocolv2.V2Domain.MESSAGES))
            .put("callsAnnounced", local.androidrelay.companion.relay.RelayObserverHealth.announcesCalls())
            .put("phoneFeatureEnableSupported", true).put("phoneFilePickerRequestsSupported", true).put("phoneSettingsRequestsSupported", true).put("requestNoticesReady", MacRequestNotice.allowed(context)).put("phoneFoldersSupported", true).put("filePreparationSupported", true).put("groupMMSRepliesSupported", true).put("appPackage", context.packageName)
            .put("appUserId", installationUserId())
            .put("appVersionCode", appInfo.longVersionCode)
            .put("appVersionName", appInfo.versionName)
            .put("messageRevision", if (settings.allows("messages")) ProductSignals.messageRevision() else JSONObject.NULL)
            .put("callRevision", if (settings.allows("calls")) ProductSignals.callRevision() else JSONObject.NULL)
            .put("name",android.os.Build.MODEL).put("batteryPercent",battery.batteryPercent ?: JSONObject.NULL)
            .put("isInteractive", context.getSystemService(android.os.PowerManager::class.java).isInteractive)
            .put("phoneLocked", context.getSystemService(android.app.KeyguardManager::class.java).let { it.isDeviceLocked || it.isKeyguardLocked })
            .put("isMetered", cm.isActiveNetworkMetered).put("networkKind", networkKind.wire)
            .put("cellularUsageToday", usage ?: JSONObject.NULL)
            .put("chargeCompletionEpochMilliseconds", battery.chargeCompletionEpochMilliseconds ?: JSONObject.NULL)
            .put("isCharging",battery.isCharging).put("network",network ?: JSONObject.NULL).put("policy",settings.policy(recipient))
            .put("phoneHotspotAddresses", NativeLANRuntime.hotspotAddresses?.let { JSONArray(it) } ?: JSONObject.NULL)
            .put("localAppEndpoints", JSONArray(NativeLANRuntime.reportedEndpoints))
            .put("localADBEndpoint", ProductStatusTiming.measure(ProductStatusTiming.Phase.LOCAL_ADB) { localADBEndpoint(context, readiness) } ?: JSONObject.NULL)
            .put("debuggingFollowsConnection", true)
            .put("usbDebuggingEnabled", local.androidrelay.companion.adb.ConnectionDebugging.usbEnabled(context))
            .put("wirelessDebuggingEnabled", android.provider.Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1)
            .put("debuggingBlocked", local.androidrelay.companion.adb.DebuggingPause.blocked(context) ?: JSONObject.NULL)
            .put("phoneAdbCanUserEnable", context.checkSelfPermission(android.Manifest.permission.WRITE_SECURE_SETTINGS) == android.content.pm.PackageManager.PERMISSION_GRANTED)
            .put("phoneAdbPaired", ProductStatusTiming.measure(ProductStatusTiming.Phase.ADB_PAIRED) { readiness.approved })
            .put("phoneAdbReady", ProductStatusTiming.measure(ProductStatusTiming.Phase.ADB_READY) { readiness.ready })
            .put("phoneOnWifi", local.androidrelay.companion.adb.phoneOnWifi(context))
            .put("developerOptionsEnabled", android.provider.Settings.Global.getInt(context.contentResolver,
                android.provider.Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1)
            .put("screenPreparation", local.androidrelay.companion.adb.OnDeviceAdb.screenPreparation(context, readiness.ready))
            .put("notificationsReady",RelayNotificationListenerService.isConnected())
            .put("photosReady", ProductPermissions.hasPhotoAccess(context))
            .put("photosLimited", ProductPermissions.hasPartialPhotoAccess(context))
            .put("featureAccess", local.androidrelay.companion.product.v4.V4FeatureAccess(context, settings).report(readiness.ready))
            .put("pauseNotificationsOnCellular", settings.pauseNotificationsOnCellular)
            .put("allowMacResume", settings.allowMacResume)
            .put("notificationUpdatesPaused", settings.notificationUpdatesPaused)
            .put("chats", if (settings.allows("messages")) local.androidrelay.companion.messages.ChatVisibility.read(context)?.wire ?: JSONObject.NULL else JSONObject.NULL)
            .put("messageReads", if (settings.allows("messages")) (if (local.androidrelay.companion.messages.MessageReadMark.allowed(context)) "allowed" else "off") else JSONObject.NULL)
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

    private fun localADBEndpoint(context: Context, readiness: ProductReadinessSnapshot): String? {
        val configuration = RelayConfigurationStore.load(context) ?: return null
        val address = NativeLANRuntime.clientIPv4 ?: run {
            local.androidrelay.companion.bridge.lanIPv4(PhoneNetwork.clientLinks(context, includeEthernet = true).flatMap { link ->
                link.linkAddresses.map { it.address }
            }) ?: return null
        }
        val wireless = android.provider.Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1
        val tlsPort = local.androidrelay.companion.relay.RelayAdbRoute.wirelessPort(context)
            .takeIf { it != 0 } ?: local.androidrelay.companion.adb.OnDeviceAdb.macListenerPort
        if (wireless && tlsPort in 1..65535 && tlsPort != 5555) return "$address:$tlsPort"
        if (readiness.approved) return null
        return "$address:${local.androidrelay.companion.relay.RelayAdbRoute.port(context, configuration)}"
    }
    private class AppIcon(val revision: Long, val image: () -> Drawable)

    @Suppress("DEPRECATION")
    private fun installedIcon(context: Context, source: ProductIconSource): AppIcon {
        val manager = context.packageManager
        val packageName = source.packageName
        val web = NotificationPostingApp.web(packageName)
        val updated = try { manager.getPackageInfo(packageName, 0).lastUpdateTime }
            catch (e: PackageManager.NameNotFoundException) { if (source.profile == null) throw e else 0L }
        return source.load(
            current = {
                val launcher = ProductApps.launchers(manager, packageName).firstOrNull()
                val resource = launcher?.iconResource ?: 0
                if (web && resource == 0 && manager.getApplicationInfo(packageName, 0).icon == 0) error("unavailable")
                val revision = ProductApps.iconRevision(updated, launcher?.activityInfo?.name.orEmpty(), resource)
                AppIcon(revision) { launcher?.loadIcon(manager) ?: manager.getApplicationIcon(packageName) }
            },
            origin = { profile ->
                val entry = RelayNotificationListenerService.iconOrigin(packageName, profile)
                val user = entry?.user ?: profile.removePrefix("serial:").toLongOrNull()?.let {
                    context.getSystemService(UserManager::class.java).getUserForSerialNumber(it)
                }
                (user ?: error("unavailable")) to entry?.application
            },
            launcher = { (user, _) ->
                context.getSystemService(LauncherApps::class.java).getActivityList(packageName, user).firstOrNull()?.let { info ->
                    val resource = if (android.os.Build.VERSION.SDK_INT >= 31) info.activityInfo.iconResource else info.applicationInfo.icon
                    if (web && resource == 0 && info.applicationInfo.icon == 0) return@let null
                    val revision = ProductApps.iconRevision(updated, info.applicationInfo.sourceDir + info.componentName.className, resource)
                    AppIcon(revision) { info.getBadgedIcon(0) }
                }
            },
            badge = { (user, info) ->
                val application = info ?: context.getSystemService(LauncherApps::class.java).getApplicationInfo(packageName, 0, user)
                if (application.icon == 0) error("unavailable")
                AppIcon(ProductApps.iconRevision(updated, application.sourceDir.orEmpty(), application.icon)) {
                    manager.getUserBadgedIcon(application.loadUnbadgedIcon(manager), user)
                }
            })
    }

    internal fun webIcon(context: Context, source: ProductIconSource): Pair<Long, Drawable>? =
        source.webImage(
            installed = { installedIcon(context, source).let { it.revision to it.image() } },
            posted = { RelayNotificationListenerService.webIcon(source.packageName, source.profile) })

    fun icon(context: Context, id: String, revisionOnly: Boolean = false): JSONObject {
        val source = ProductIconSource(id)
        val packageName = source.packageName
        val resolved = if (NotificationPostingApp.web(packageName)) {
            val (revision, image) = webIcon(context, source) ?: error("unavailable")
            AppIcon(revision) { image }
        } else installedIcon(context, source)
        val result = JSONObject().put("packageName", packageName).put("iconRevision", resolved.revision.toString())
        if (revisionOnly) return result
        var rendered: ByteArray? = null
        fun render(): ByteArray {
            rendered?.let { return it }
            val icon = resolved.image()
            val bitmap = Bitmap.createBitmap(64,64,Bitmap.Config.ARGB_8888)
            val buffer = ByteArrayOutputStream()
            try { icon.setBounds(0,0,64,64); icon.draw(Canvas(bitmap)); check(bitmap.compress(Bitmap.CompressFormat.PNG,100,buffer)) }
            finally { bitmap.recycle() }
            return buffer.toByteArray().also { rendered = it }
        }
        val bytes = runCatching { ProductStorage.icon(context, id, resolved.revision, ::render) }.getOrElse { render() }
        return result.put("png", Base64.encodeToString(bytes, Base64.NO_WRAP))
    }

    fun granted(context:Context,permission:String) = context.checkSelfPermission(permission)==PackageManager.PERMISSION_GRANTED
}

internal class ProductIconSource(id: String) {
    val packageName = id.substringBefore('@')
    val profile = id.substringAfter('@', "").takeIf { '@' in id }
    init {
        require(packageName.length <= 255 && packageName.matches(Regex("[A-Za-z0-9_]+(?:\\.[A-Za-z0-9_]+)*")))
        require(profile == null || profile.matches(Regex("(serial|user):[0-9]{1,19}")))
    }

    fun <Image> webImage(installed: () -> Image?, posted: () -> Image?): Image? =
        try { installed() } catch (_: PackageManager.NameNotFoundException) { null }
            catch (_: RuntimeException) { null } ?: posted()

    fun <Origin, Image> load(current: () -> Image, origin: (String) -> Origin,
                             launcher: (Origin) -> Image?, badge: (Origin) -> Image): Image {
        if (profile == null) return current()
        val source = origin(profile)
        val activity = try { launcher(source) } catch (_: SecurityException) { null }
        return activity ?: badge(source)
    }
}
