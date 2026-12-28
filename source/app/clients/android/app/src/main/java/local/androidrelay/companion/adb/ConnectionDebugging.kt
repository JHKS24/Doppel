package local.androidrelay.companion.adb

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayConfigurationStore
import java.util.concurrent.Executors

internal object ConnectionDebuggingPolicy {
    fun desired(requested: Boolean, sharingAllowed: Boolean, paired: Boolean, developerEnabled: Boolean): Boolean =
        requested && sharingAllowed && paired && developerEnabled
    fun reconciled(requested: Boolean, actual: Boolean, allowed: Boolean, explicit: Boolean, wireless: Boolean): Boolean = when {
        explicit && requested && !allowed -> actual
        explicit -> requested
        wireless -> actual && allowed
        else -> actual
    }
    fun blocked(macConnectionOn: Boolean, developerEnabled: Boolean): String? = when {
        !macConnectionOn -> NO_MAC_CONNECTION
        !developerEnabled -> DEVELOPER_OPTIONS_OFF
        else -> null
    }
    fun failureWords(result: Map<String, Any?>): String = when {
        result["blocked"] == NO_MAC_CONNECTION -> "켜 둔 Mac 연결이 없어서 디버깅을 켤 수 없어요. 앱의 연결에서 Mac 연결을 켜 주세요."
        result["settingsPermission"] == false -> PERMISSION_WORDS
        else -> "디버깅 설정을 바꾸지 못했어요. 개발자 옵션이 켜져 있는지 확인해 주세요."
    }
    const val NO_MAC_CONNECTION = "noMacConnection"
    const val DEVELOPER_OPTIONS_OFF = "developerOptionsOff"
    const val NO_MAC_CONNECTION_SHORT = "켜 둔 Mac 연결이 없어서 디버깅을 켤 수 없어요."
    const val PERMISSION_WORDS = "디버깅 설정을 바꾸지 못했어요. 앱에서 설정 권한을 확인해 주세요."
    fun apply(enabled: Boolean, read: (String) -> Boolean, write: (String, Boolean) -> Boolean): Map<String, Boolean> =
        apply(mapOf("adb_enabled" to enabled, "adb_wifi_enabled" to enabled), read, write)
    fun apply(desired: Map<String, Boolean>, read: (String) -> Boolean, write: (String, Boolean) -> Boolean): Map<String, Boolean> =
        desired.mapValues { (key, enabled) ->
            runCatching { if (read(key) != enabled) write(key, enabled) }
            read(key)
        }
    const val CONNECTION_SCOPE = "connection"
    fun connectionIntent(parameters: Map<String, Any?>): Boolean? {
        if (parameters["scope"] != CONNECTION_SCOPE) return null
        return parameters(parameters - "scope").first
    }
    fun recordedBeforeStop(earlier: String?, usb: Boolean, wireless: Boolean): String {
        val saved = earlier?.split("/")?.takeIf { it.size == 2 }?.map { it == "true" } ?: listOf(false, false)
        return "${saved[0] || usb}/${saved[1] || wireless}"
    }
    fun beforeStopWithout(before: String?, scope: ConnectionDebugging.Scope): String? {
        val (usb, wifi) = before?.split("/")?.takeIf { it.size == 2 } ?: return null
        return when {
            scope == ConnectionDebugging.Scope.USB && wifi == "true" -> "false/true"
            scope == ConnectionDebugging.Scope.WIRELESS && usb == "true" -> "true/false"
            else -> null
        }
    }
    fun parameters(parameters: Map<String, Any?>): Pair<Boolean, ConnectionDebugging.Scope> {
        val enabled = parameters["enabled"]
        val scope = when (parameters["scope"] ?: "all") {
            "all" -> ConnectionDebugging.Scope.ALL
            "wireless" -> ConnectionDebugging.Scope.WIRELESS
            "usb" -> ConnectionDebugging.Scope.USB
            else -> null
        }
        require(enabled in setOf("true", "false") && scope != null &&
            parameters["userInitiated"] == "true" && parameters.keys.all { it in setOf("enabled", "scope", "userInitiated") }) { "invalid" }
        return (enabled == "true") to checkNotNull(scope)
    }
    fun adopted(saved: Boolean, applied: Boolean?, actual: Boolean, comparable: Boolean): Boolean = when {
        applied == null -> actual
        comparable && applied != actual -> actual
        else -> saved
    }
    fun resumeScope(before: String?): ConnectionDebugging.Scope? {
        val (usb, wifi) = before?.split("/")?.takeIf { it.size == 2 }?.map { it == "true" } ?: return null
        return when {
            usb && wifi -> ConnectionDebugging.Scope.ALL
            usb -> ConnectionDebugging.Scope.USB
            wifi -> ConnectionDebugging.Scope.WIRELESS
            else -> null
        }
    }
}

internal object ConnectionDebugging {
    const val ACTION = "connectionDebugging"
    const val STATE_ACTION = "connectionDebuggingState"
    const val CAPABILITY = "connectionDebuggingV1"
    const val USB_ALONE = "usbAlone"
    private const val KEY = "connectionDebuggingRequested.v1"
    private const val USB = "connectionDebuggingUSB.v1"
    private const val WIFI = "connectionDebuggingWiFi.v1"
    private const val SEQUENCE = "connectionDebuggingSequence.v1"
    private const val APPLIED_USB = "connectionDebuggingAppliedUSB.v1"
    private const val APPLIED_WIFI = "connectionDebuggingAppliedWiFi.v1"
    private const val APPLIED_BOOT = "connectionDebuggingAppliedBoot.v1"
    private const val BEFORE_STOP = "connectionDebuggingBeforeStop.v1"
    private const val USB_SETTING = "adb_enabled"
    private const val WIRELESS_SETTING = "adb_wifi_enabled"
    enum class Scope(val settings: Set<String>) {
        ALL(setOf(USB_SETTING, WIRELESS_SETTING)), WIRELESS(setOf(WIRELESS_SETTING)), USB(setOf(USB_SETTING))
    }
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "connection-debugging").apply { isDaemon = true } }
    private var observing = false
    private fun prefs(context: Context) = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
    fun usbEnabled(context: Context) = Settings.Global.getInt(context.contentResolver, "adb_enabled", 0) == 1
    fun wirelessEnabled(context: Context) = Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1
    fun anyEnabled(context: Context) = usbEnabled(context) || wirelessEnabled(context)
    fun fingerprint(context: Context) = "${usbEnabled(context)}/${wirelessEnabled(context)}"
    fun state(context: Context): Map<String, Any?> = mapOf("usbEnabled" to usbEnabled(context),
        "wirelessEnabled" to wirelessEnabled(context), "settingsPermission" to canWrite(context), USB_ALONE to true) +
        (blocked(context) ?: DebuggingPause.blocked(context))?.let { mapOf("blocked" to it) }.orEmpty()
    private fun blocked(context: Context) = ConnectionDebuggingPolicy.blocked(
        RelayConfigurationStore.enabledConfigurations(context).isNotEmpty(),
        Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1)
    private fun write(context: Context, key: String, value: Boolean, byHand: Boolean): Boolean {
        val put = { Settings.Global.putInt(context.contentResolver, key, if (value) 1 else 0) }
        return if (value && !byHand) DebuggingPause.automatic(context, key, put) else put()
    }
    private fun canWrite(context: Context) = context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED

    @Synchronized fun initialize(context: Context) {
        if (observing) return
        observing = true
        val app = context.applicationContext
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                DebuggingPause.observed(app)
                ProductSignals.changed(); ProductSignals.localChanged()
                local.androidrelay.companion.QuickShareNotificationActions.refreshStandalone(app)
            }
        }
        listOf("adb_enabled", "adb_wifi_enabled").forEach {
            app.contentResolver.registerContentObserver(Settings.Global.getUriFor(it), false, observer)
        }
    }

    fun request(context: Context, enabled: Boolean, scope: Scope = Scope.ALL, keepStopRecord: Boolean = false,
                expectedPairingID: String? = null, byHand: Boolean = true, completed: ((Map<String, Any?>) -> Unit)? = null): Boolean {
        val app = context.applicationContext
        initialize(app)
        var sequence = 0L
        val committed = runCatching { synchronized(RelayConfigurationStore) {
            if (expectedPairingID != null && RelayConfigurationStore.primaryPairingID(app) != expectedPairingID) return@synchronized false
            sequence = prefs(app).getLong(SEQUENCE, 0) + 1
            prefs(app).edit().putLong(SEQUENCE, sequence).putBoolean(KEY, true)
                .putBoolean(USB, if (USB_SETTING in scope.settings) enabled else usbEnabled(app))
                .putBoolean(WIFI, if (WIRELESS_SETTING in scope.settings) enabled else wirelessEnabled(app))
                .also { if (!keepStopRecord) it.putString(BEFORE_STOP, ConnectionDebuggingPolicy.beforeStopWithout(prefs(app).getString(BEFORE_STOP, null), scope)) }.commit()
        } }.getOrDefault(false)
        if (committed) worker.execute {
            val result = synchronized(RelayConfigurationStore) {
                if (expectedPairingID != null && RelayConfigurationStore.primaryPairingID(app) != expectedPairingID) state(app) + ("superseded" to true)
                else reconcile(app, scope, enabled, byHand) + ("superseded" to (prefs(app).getLong(SEQUENCE, 0) != sequence))
            }
            completed?.invoke(result)
        }
        return committed
    }
    internal data class HelperSnapshot(val usb: Boolean, val wireless: Boolean, val managed: Boolean,
        val managedValue: Boolean, val requestedUSB: Boolean, val requestedWireless: Boolean, val beforeStop: String?)
    fun helperSnapshot(context: Context): HelperSnapshot = synchronized(RelayConfigurationStore) {
        val p = prefs(context); val legacy = p.getBoolean(KEY, false)
        HelperSnapshot(usbEnabled(context), wirelessEnabled(context), p.contains(KEY), legacy,
            p.getBoolean(USB, legacy), p.getBoolean(WIFI, legacy), p.getString(BEFORE_STOP, null))
    }
    fun helperApply(context: Context, expected: HelperSnapshot, enabled: Boolean, scope: Scope, pairingID: String,
                    completed: (HelperSnapshot, Boolean) -> Unit): Boolean = synchronized(RelayConfigurationStore) {
        check(helperSnapshot(context) == expected) { "conflict" }
        check(canWrite(context) && Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1 &&
            RelayConfigurationStore.enabledConfigurations(context).isNotEmpty()) { "unavailable" }
        request(context, enabled, scope, expectedPairingID = pairingID, byHand = !enabled, completed = { result -> completed(helperSnapshot(context), result["superseded"] == true) })
    }
    fun helperRestore(context: Context, desired: HelperSnapshot, expected: HelperSnapshot, pairingID: String,
                      completed: (HelperSnapshot, Boolean) -> Unit) {
        val app = context.applicationContext
        worker.execute {
            var superseded = false
            synchronized(RelayConfigurationStore) {
                if (RelayConfigurationStore.primaryPairingID(app) != pairingID || helperSnapshot(app) != expected || !canWrite(app) ||
                    ((desired.usb || desired.wireless) && (Settings.Global.getInt(app.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) != 1 || RelayConfigurationStore.enabledConfigurations(app).isEmpty()))) superseded = true
                else {
                    val p = prefs(app)
                    val sequence = p.getLong(SEQUENCE, 0) + 1
                    val edit = p.edit().putLong(SEQUENCE, sequence)
                        .putBoolean(USB, desired.requestedUSB).putBoolean(WIFI, desired.requestedWireless)
                    if (desired.managed) edit.putBoolean(KEY, desired.managedValue) else edit.remove(KEY)
                    if (desired.beforeStop == null) edit.remove(BEFORE_STOP) else edit.putString(BEFORE_STOP, desired.beforeStop)
                    if (!edit.commit()) superseded = true
                    else {
                        ConnectionDebuggingPolicy.apply(mapOf(USB_SETTING to desired.usb, WIRELESS_SETTING to desired.wireless),
                            { Settings.Global.getInt(app.contentResolver, it, 0) == 1 },
                            { key, value -> write(app, key, value, byHand = false) })
                        p.edit().putInt(APPLIED_BOOT, Settings.Global.getInt(app.contentResolver, Settings.Global.BOOT_COUNT, -1))
                            .putInt(APPLIED_USB, if (usbEnabled(app)) 1 else 0).putInt(APPLIED_WIFI, if (wirelessEnabled(app)) 1 else 0).commit()
                    }
                }
            }
            ProductSignals.changed(); ProductSignals.localChanged()
            completed(helperSnapshot(app), superseded)
        }
    }
    fun stop(context: Context): Boolean {
        val app = context.applicationContext
        keepBeforeStop(app, usb = false)
        return request(app, false, scope = Scope.WIRELESS, keepStopRecord = true)
    }
    fun disconnected(context: Context): Boolean {
        val app = context.applicationContext
        keepBeforeStop(app, usb = usbEnabled(app) || DebuggingPause.holds(app, USB_SETTING))
        return request(app, false, keepStopRecord = true)
    }
    private fun keepBeforeStop(app: Context, usb: Boolean) {
        val earlier = prefs(app).getString(BEFORE_STOP, null)
        prefs(app).edit().putString(BEFORE_STOP, ConnectionDebuggingPolicy.recordedBeforeStop(earlier, usb,
            wirelessEnabled(app) || DebuggingPause.holds(app, WIRELESS_SETTING))).commit()
    }
    fun resume(context: Context, completed: ((Map<String, Any?>) -> Unit)? = null) {
        val app = context.applicationContext
        val before = prefs(app).getString(BEFORE_STOP, null) ?: run { completed?.invoke(state(app)); return }
        prefs(app).edit().remove(BEFORE_STOP).commit()
        val scope = ConnectionDebuggingPolicy.resumeScope(before)
        if (scope == null) completed?.invoke(state(app))
        else if (!request(app, true, scope, byHand = false, completed = completed)) completed?.invoke(mapOf("reason" to "unavailable"))
    }
    fun reconcileAsync(context: Context) {
        val app = context.applicationContext
        initialize(app)
        worker.execute { reconcile(app) }
    }
    fun reconcile(context: Context, scope: Scope = Scope.ALL, requested: Boolean? = null, byHand: Boolean = false): Map<String, Any?> = runCatching { synchronized(RelayConfigurationStore) {
        val explicit = requested != null
        val saved = prefs(context)
        if (!saved.contains(KEY)) return@synchronized state(context)
        val boot = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
        val legacy = saved.getBoolean(KEY, false)
        var usb = requested?.takeIf { USB_SETTING in scope.settings } ?: saved.getBoolean(USB, legacy)
        var wifi = requested?.takeIf { WIRELESS_SETTING in scope.settings } ?: saved.getBoolean(WIFI, legacy)
        if (requested != null) {
            saved.edit().also { edit ->
                if (USB_SETTING in scope.settings) edit.putBoolean(USB, usb)
                if (WIRELESS_SETTING in scope.settings) edit.putBoolean(WIFI, wifi)
            }.commit()
        } else {
            fun applied(key: String) = saved.getInt(key, -1).takeIf { it >= 0 }?.let { it == 1 }
            val adoptedUsb = ConnectionDebuggingPolicy.adopted(usb, applied(APPLIED_USB), usbEnabled(context), comparable = true)
            val adoptedWifi = ConnectionDebuggingPolicy.adopted(wifi, applied(APPLIED_WIFI), wirelessEnabled(context),
                comparable = boot >= 0 && saved.getInt(APPLIED_BOOT, -1) == boot)
            if (adoptedUsb != usb || adoptedWifi != wifi) {
                usb = adoptedUsb; wifi = adoptedWifi
                saved.edit().putLong(SEQUENCE, saved.getLong(SEQUENCE, 0) + 1).putBoolean(USB, usb).putBoolean(WIFI, wifi).commit()
            }
        }
        val allowed = blocked(context) == null
        val desired = mapOf(
            USB_SETTING to ConnectionDebuggingPolicy.reconciled(usb, usbEnabled(context), allowed, explicit, wireless = false),
            WIRELESS_SETTING to ConnectionDebuggingPolicy.reconciled(wifi, wirelessEnabled(context), allowed, explicit, wireless = true))
        ConnectionDebuggingPolicy.apply(desired.filterKeys { it in scope.settings },
            { Settings.Global.getInt(context.contentResolver, it, 0) == 1 },
            { key, value -> canWrite(context) && write(context, key, value, byHand) })
        if (requested != null) DebuggingPause.person(context, scope.settings.filter {
            !requested || Settings.Global.getInt(context.contentResolver, it, 0) == 1 }.toSet())
        saved.edit().putInt(APPLIED_BOOT, boot).putInt(APPLIED_USB, if (usbEnabled(context)) 1 else 0)
            .putInt(APPLIED_WIFI, if (wirelessEnabled(context)) 1 else 0).commit()
        ProductSignals.changed(); ProductSignals.localChanged()
        state(context)
    } }.getOrElse {
        android.util.Log.w("RelayLocalAdb", "connection_debugging:unavailable:${it.javaClass.simpleName}")
        mapOf("reason" to "unavailable")
    }
}
