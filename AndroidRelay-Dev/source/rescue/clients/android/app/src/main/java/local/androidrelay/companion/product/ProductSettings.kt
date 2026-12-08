package local.androidrelay.companion.product

import android.content.Context
import org.json.JSONObject
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayForegroundService

class ProductSettings(context: Context) {
    enum class PairingCleanupResult { REMOVED, STORAGE_UNAVAILABLE, STORAGE_WRITE_FAILED }
    private val app = context.applicationContext
    val prefs = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
    fun enabled(feature: String): Boolean = prefs.getBoolean(feature, false)
    fun allows(feature: String): Boolean = connected && enabled(feature)
    fun set(feature: String, enabled: Boolean) { require(feature in FEATURES);check(prefs.edit().putBoolean(feature, enabled).also { if (feature == "notifications" && !enabled) it.putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString()) }.commit());didSet(feature, enabled) }
    internal fun enableFromMac(feature: String, withAuthority: (() -> Unit) -> Boolean): Boolean {
        require(feature in FEATURES) { "invalid" }
        var alreadyEnabled = false
        check(withAuthority {
            check(connected) { "paused" }
            alreadyEnabled = enabled(feature)
            if (!alreadyEnabled) check(prefs.edit().putBoolean(feature, true).commit()) { "unavailable" }
        }) { "permission" }
        if (!alreadyEnabled) didSet(feature, true)
        return alreadyEnabled
    }
    private fun didSet(feature: String, enabled: Boolean) {if (feature == "notifications" && !enabled) local.androidrelay.companion.notifications.NotificationRetention.suspend(app);if (feature == "screen" && !enabled) local.androidrelay.companion.relay.ScreenSharingRevocation.revoke(app); if (feature == "screen" && !enabled) { local.androidrelay.companion.guard.GuardClient.release(app) }; if (feature == "screen" && enabled) local.androidrelay.companion.adb.RetainedShellBrokerOwner.prepareAsync(app); if (feature == "clipboard" && !enabled) { local.androidrelay.companion.clipboard.NativeClipboardBridge.stop(); local.androidrelay.companion.sharing.SharedClipboardStore.clear(app) };ProductSignals.changed() }
    internal val notificationRetentionGrantGeneration: String get() =
        prefs.getString("notificationRetentionGrantGeneration", "0") ?: error("unavailable")
    internal fun revokeNotificationRetentionApproval() {
        check(prefs.edit().putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString()).commit()) { "unavailable" }
    }
    fun policy(): JSONObject = JSONObject().apply {
        FEATURES.forEach { put(it, enabled(it)) }
        put("automaticCompanionUpdates", automaticCompanionUpdates)
        put("allowMeteredCompanionUpdates", allowMeteredCompanionUpdates)
        put("companionUpdatesEnabled", companionUpdatesEnabled)
        put("companionPackageInstallerAvailable", true)
        val installed = app.packageManager.getPackageInfo(app.packageName, 0).longVersionCode
        val state = companionUpdateState(installed)
        put("companionUpdatePendingConsent", state == "pending_consent")
        put("companionUpdateBlockedPermission", state == "blocked_permission")
        put("companionUpdateInstalling", state == "installing")
        put("companionUpdateUnknown", state == "unknown" || state == "revoked")
        put("companionUpdateVerified", state == "completed")
        val receipt = local.androidrelay.companion.relay.CompanionPackageInstaller.state(app, installed)
        val rejection = receipt?.rejectionPolicy(RelayConfigurationStore.load(app)?.pairingID).orEmpty()
        put("companionUpdateRejected", rejection["companionUpdateRejected"] == true)
        rejection.forEach { (key, value) -> put(key, value) }
    }
    private val updatePolicy get() = CompanionUpdatePolicyStore(prefs, ProductSignals::changed)
    val automaticCompanionUpdates get() = unavailableClosed { updatePolicy.read().automatic }
    val allowMeteredCompanionUpdates get() = unavailableClosed { updatePolicy.read().metered }
    val companionUpdatesEnabled get() = unavailableClosed { updatePolicy.read().enabled }
    val companionUpdateDeliveryAllowed get() = connected && companionUpdatesEnabled
    fun companionUpdateTransferAllowed(origin: ContentReadCost): Boolean {
        if (!companionUpdateDeliveryAllowed) return false
        if (origin == ContentReadCost.LOCAL) return true
        if (origin != ContentReadCost.INTERNET) return false
        val network = app.getSystemService(ConnectivityManager::class.java) ?: return false
        return network.activeNetwork != null && (!network.isActiveNetworkMetered || allowMeteredCompanionUpdates)
    }
    val companionUpdateGrantGeneration get() = updatePolicy.read().generation
    fun setCompanionUpdatesEnabled(value: Boolean) { updatePolicy.set(enabled = value); if (!value) local.androidrelay.companion.relay.CompanionPackageInstaller.revoke(app) }
    fun setAutomaticCompanionUpdates(value: Boolean) { updatePolicy.set(automatic = value) }
    fun setAllowMeteredCompanionUpdates(value: Boolean) { updatePolicy.set(metered = value) }
    internal fun companionUpdateState(installedVersion: Long): String {
        val receipt = local.androidrelay.companion.relay.CompanionPackageInstaller.state(app, installedVersion)
        val transfer = companionUpdateTransferStatus()
        if (transfer != null && (receipt == null || receipt.state in setOf(
                local.androidrelay.companion.relay.CompanionInstallCoordinator.State.COMPLETED,
                local.androidrelay.companion.relay.CompanionInstallCoordinator.State.REJECTED)) &&
            transfer.transferID.replace("-", "") != receipt?.resource) {
            CompanionUpdateTransferStatus.phase(transfer)?.let { return it }
        }
        if (receipt == null) return "idle"
        if (!receipt.submitted && receipt.state == local.androidrelay.companion.relay.CompanionInstallCoordinator.State.REVOKED)
            return "revoked_before_install"
        return receipt.state.name.lowercase()
    }
    internal fun companionUpdateTransferStatus(): local.androidrelay.companion.protocolv2.V2TransferStatus? {
        val pairing = RelayConfigurationStore.load(app)?.pairingID ?: return null
        return CompanionUpdateTransferStatus.snapshot(pairing)
    }
    private val contentSyncStore get() = ContentSyncPolicyStore(prefs, ProductSignals::changed)
    val contentSyncPolicy get() = contentSyncStore.read()
    private fun unavailableClosed(read: () -> Boolean): Boolean = try { read() } catch (error: IllegalStateException) {
        if (error.message == "unavailable") false else throw error
    }
    val automaticContentSync get() = unavailableClosed { contentSyncPolicy.automaticContentSync }
    val allowCellularContentSync get() = unavailableClosed { contentSyncPolicy.allowCellularContentSync }
    val allowMeteredContentSync get() = unavailableClosed { contentSyncPolicy.allowMeteredContentSync }
    fun setAutomaticContentSync(value: Boolean) { contentSyncStore.patch(null, mapOf("automaticContentSync" to value)) }
    fun setAllowCellularContentSync(value: Boolean) { contentSyncStore.patch(null, mapOf("allowCellularContentSync" to value)) }
    fun setAllowMeteredContentSync(value: Boolean) { contentSyncStore.patch(null, mapOf("allowMeteredContentSync" to value)) }
    internal fun contentSyncSettings(parameters: Map<String, Any?>) = contentSyncStore.request(parameters)
    val automaticContentDownloadsAllowed: Boolean get() = allowsAutomaticContentRead(ContentReadCost.INTERNET)
    fun allowsAutomaticContentRead(origin: ContentReadCost): Boolean = unavailableClosed {
        val policy = contentSyncPolicy
        if (origin != ContentReadCost.INTERNET) policy.permits(origin, null, null)
        else {
            val cm = app.getSystemService(ConnectivityManager::class.java)
            if (cm == null) false else {
                val capabilities = cm.getNetworkCapabilities(cm.activeNetwork)
                if (capabilities == null) false
                else policy.permits(capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR), cm.isActiveNetworkMetered)
            }
        }
    }
    val pauseNotificationsOnCellular get() = prefs.getBoolean("pauseNotificationsOnCellular", true)
    val notificationUpdatesPaused: Boolean get() {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        return NotificationNetworkPolicy.paused(pauseNotificationsOnCellular,
            cm.getNetworkCapabilities(cm.activeNetwork)?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true)
    }
    fun setPauseNotificationsOnCellular(value: Boolean) {
        check(prefs.edit().putBoolean("pauseNotificationsOnCellular", value).commit())
        ProductSignals.notificationsChanged()
    }
    val allowMacResume get() = PhoneMacResume.allowed(prefs) && !off
    fun setAllowMacResume(value: Boolean) { PhoneMacResume.setAllowed(prefs, value); reconcileConnectionService(); ProductSignals.changed() }
    val pausedUntil get() = prefs.getLong("pausedUntil", 0)
    val offUntil get() = prefs.getLong("offUntil", 0)
    val off get() = System.currentTimeMillis() < offUntil
    val connectionEnabled get() = storedConnectionEnabled && !off
    private val storedConnectionEnabled get() = prefs.getBoolean("connectionEnabled", true)
    val connected get() = connectionEnabled && System.currentTimeMillis() >= pausedUntil
    fun pause() { check(prefs.edit().putLong("pausedUntil", System.currentTimeMillis() + 3_600_000).putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString()).commit());local.androidrelay.companion.adb.ConnectionDebugging.stop(app);ProductSignals.sharingStateChanged();local.androidrelay.companion.notifications.NotificationRetention.suspend(app);local.androidrelay.companion.relay.ScreenSharingRevocation.revoke(app);local.androidrelay.companion.relay.CompanionPackageInstaller.revoke(app);local.androidrelay.companion.clipboard.NativeClipboardBridge.stop(); local.androidrelay.companion.guard.GuardClient.release(app); ProductFindPhone.stop(); local.androidrelay.companion.relay.PhonePauseExpiry.restore(app); ProductSignals.changed() }
    fun disconnect() {
        check(prefs.edit().putBoolean("connectionEnabled", false).putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString()).commit())
        local.androidrelay.companion.adb.ConnectionDebugging.stop(app)
        ProductSignals.sharingStateChanged()
        local.androidrelay.companion.notifications.NotificationRetention.suspend(app)
        local.androidrelay.companion.relay.ScreenSharingRevocation.revoke(app)
        local.androidrelay.companion.relay.CompanionPackageInstaller.revoke(app)
        local.androidrelay.companion.clipboard.NativeClipboardBridge.stop()
        ProductFindPhone.stop()
        local.androidrelay.companion.guard.GuardClient.release(app)
        app.stopService(Intent(app, RelayForegroundService::class.java))
        reconcileConnectionService()
        local.androidrelay.companion.relay.PhonePauseExpiry.restore(app)
        ProductSignals.changed()
        local.androidrelay.companion.QuickShareNotificationActions.showDisconnected(app)
    }
    private fun reconcileConnectionService() {
        local.androidrelay.companion.relay.RelayStartupCoordinator.reconcileServices(app)
    }
    fun resume(completed: ((Map<String, Any?>) -> Unit)? = null) {
        PhoneOff.cancelPending()
        if (offUntil != 0L) endOff()
        PhoneConnectionResume.perform(
            { PhoneConnectionResume.State(storedConnectionEnabled, pausedUntil) },
            { check(prefs.edit().putBoolean("connectionEnabled", it.enabled).putLong("pausedUntil", it.pausedUntil).commit()) { "unavailable" } },
        ) {
            local.androidrelay.companion.relay.RelayStartupCoordinator.reconcileServices(app)
        }
        local.androidrelay.companion.adb.ConnectionDebugging.resume(app, completed)
        ProductSignals.sharingStateChanged()
        local.androidrelay.companion.relay.PhonePauseExpiry.restore(app)
        local.androidrelay.companion.QuickShareNotificationActions.clearDisconnected(app)
        ProductSignals.changed()
    }
    fun turnOff(until: Long) {
        require(until > System.currentTimeMillis())
        PhoneOff.cancelPending()
        check(prefs.edit().putLong("offUntil", until).putLong("pausedUntil", 0)
            .putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString()).commit())
        ProductSignals.sharingStateChanged()
        local.androidrelay.companion.notifications.NotificationRetention.suspend(app)
        local.androidrelay.companion.relay.ScreenSharingRevocation.revoke(app)
        local.androidrelay.companion.relay.CompanionPackageInstaller.revoke(app)
        local.androidrelay.companion.clipboard.NativeClipboardBridge.stop()
        ProductFindPhone.stop()
        local.androidrelay.companion.guard.GuardClient.release(app)
        local.androidrelay.companion.adb.RetainedShellBrokerOwner.retire()
        local.androidrelay.companion.adb.OnDeviceAdb.cancel()
        app.stopService(Intent(app, RelayForegroundService::class.java))
        app.stopService(Intent(app, ProductConnectionService::class.java))
        local.androidrelay.companion.relay.RelayPhoneSessions.retire()
        local.androidrelay.companion.relay.PhonePauseExpiry.restore(app)
        PhoneOff.restore(app)
        local.androidrelay.companion.notifications.RelayNotificationListenerService.unbindWhileOff()
        ProductSignals.changed()
        PhoneOff.showNotice(app)
    }
    fun turnOn(): Boolean {
        PhoneOff.cancelPending()
        if (offUntil == 0L) return false
        endOff()
        ProductSignals.sharingStateChanged()
        return local.androidrelay.companion.relay.RelayStartupCoordinator.restore(app).also { ProductSignals.changed() }
    }
    private fun endOff() {
        check(prefs.edit().putLong("offUntil", 0).commit()) { "unavailable" }
        PhoneOff.restore(app)
        local.androidrelay.companion.QuickShareNotificationActions.clearDisconnected(app)
    }
    val mobileDataEnabled get() = prefs.getBoolean("mobileDataEnabled", false)
    fun retryRelayConnection() {
        if (!connected) return
        val configuration = RelayConfigurationStore.load(app) ?: return
        if (local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(app, connected, connectionEnabled, mobileDataEnabled) ==
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.RELAY) {
            app.startForegroundService(Intent(app, RelayForegroundService::class.java).setAction("retry"))
        } else {
            local.androidrelay.companion.relay.RelayPhoneSessions.retryCarriers(configuration)
            ProductSignals.changed()
        }
    }
    fun switchToMac(pairingID: String) {
        RelayConfigurationStore.selectExclusive(app, pairingID)
        resume()
    }
    fun setMacConnectionEnabled(pairingID: String, value: Boolean) {
        RelayConfigurationStore.setEnabled(app, pairingID, value)
        if (value) resume() else reconcileMacConnections()
    }
    fun selectPrimaryMac(pairingID: String) {
        RelayConfigurationStore.selectPrimary(app, pairingID)
        reconcileMacConnections()
    }
    fun renameMac(pairingID: String, name: String) {
        require(ProductMacConnectionPresentation.validName(name))
        RelayConfigurationStore.rename(app, pairingID, name)
        ProductSignals.changed()
    }
    fun resetMacName(pairingID: String) {
        RelayConfigurationStore.clearAlias(app, pairingID)
        ProductSignals.changed()
    }
    fun removeMac(pairingID: String) {
        RelayConfigurationStore.forgetPairing(app, pairingID) {
            check(app.getSharedPreferences("relay_waiting_state_" + pairingID, Context.MODE_PRIVATE).edit().clear().commit())
            val waiting = app.getSharedPreferences("relay_waiting_state", Context.MODE_PRIVATE)
            if (waiting.getString("pairingID", null) == pairingID) check(waiting.edit().clear().commit())
            check(app.getSharedPreferences("relay_action_receipts", Context.MODE_PRIVATE).edit()
                .remove(pairingID).remove(pairingID + ".derived").remove(pairingID + ".archive-v1").commit())
            val actionArchive = local.androidrelay.companion.relay.FileRelayActionArchive.directory(app.noBackupFilesDir, pairingID)
            check(!actionArchive.exists() || actionArchive.deleteRecursively()) { "receipt_archive_remove" }
        }
        reconcileMacConnections()
    }
    private fun reconcileMacConnections() {
        local.androidrelay.companion.relay.RelayStartupCoordinator.reconcileServices(app)
        ProductSignals.notificationProjectionChanged()
    }
    fun setMobileData(enabled: Boolean, updateService: Boolean = true) {
        prefs.edit().putBoolean("mobileDataEnabled", enabled).apply()
        if (updateService) local.androidrelay.companion.relay.RelayStartupCoordinator.reconcileServices(app)
        ProductSignals.changed()
    }
    internal fun helperContentSync(expected: ContentSyncPolicy, automatic: Boolean, cellular: Boolean, metered: Boolean): ContentSyncPolicy {
        val (applied, policy) = contentSyncStore.patch(expected.revision, mapOf("automaticContentSync" to automatic,
            "allowCellularContentSync" to cellular, "allowMeteredContentSync" to metered))
        check(applied) { "conflict" }; return policy
    }
    internal fun helperMobileData(expected: Boolean, enabled: Boolean, operationID: String): Boolean {
        check(mobileDataEnabled == expected) { "conflict" }
        if (!prefs.edit().putBoolean("mobileDataEnabled", enabled).commit()) {
            prefs.edit().putBoolean("mobileDataEnabled", expected).commit()
            error("unavailable")
        }
        when (local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(app, connected, connectionEnabled, enabled)) {
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.RELAY -> {
                app.stopService(Intent(app, ProductConnectionService::class.java)); app.startForegroundService(Intent(app, RelayForegroundService::class.java).putExtra(HELPER_TRANSITION, operationID))
            }
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.LOCAL -> {
                app.stopService(Intent(app, RelayForegroundService::class.java)); app.startForegroundService(Intent(app, ProductConnectionService::class.java).putExtra(HELPER_TRANSITION, operationID))
            }
            null -> { app.stopService(Intent(app, RelayForegroundService::class.java)); reconcileConnectionService() }
        }
        ProductSignals.changed(); return mobileDataEnabled
    }
    internal fun helperMobileDataTransitionComplete(operationID: String): Boolean =
        when (local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(app, connected, connectionEnabled, mobileDataEnabled)) {
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.RELAY ->
                !ProductConnectionService.isRunning && RelayForegroundService.helperTransitionID == operationID
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.LOCAL ->
                !RelayForegroundService.isRunning && ProductConnectionService.helperTransitionID == operationID
            null -> !RelayForegroundService.isRunning && !ProductConnectionService.isRunning
        }
    internal fun helperNotificationRebind(): Boolean {
        check(enabled("notifications") && ProductPermissions.hasNotificationAccess(app)) { "unavailable" }
        android.service.notification.NotificationListenerService.requestRebind(android.content.ComponentName(app,
            local.androidrelay.companion.notifications.RelayNotificationListenerService::class.java))
        return true
    }
    companion object {
        internal const val HELPER_TRANSITION = "local.androidrelay.helper.connectionTransition"
        val FEATURES = listOf("notifications", "messages", "calls", "photos", "files", "clipboard", "screen")
    }
}

internal class CompanionUpdatePolicyStore(private val prefs: android.content.SharedPreferences, private val changed: () -> Unit) {
    data class Policy(val enabled: Boolean = false, val automatic: Boolean = false, val metered: Boolean = false, val generation: Long = 0) {
        fun permitsAutomatic(isMetered: Boolean) = enabled && automatic && (!isMetered || metered)
    }
    fun read(): Policy = synchronized(lock) { readLocked() }
    private fun readLocked(): Policy {
        unavailable.removeAll { it.get() == null }
        check(unavailable.none { it.get() === prefs }) { "unavailable" }
        return Policy(prefs.getBoolean("companionUpdatesEnabled", false), prefs.getBoolean("automaticCompanionUpdates", false),
            prefs.getBoolean("allowMeteredCompanionUpdates", false), prefs.getLong("companionUpdateGrantGeneration", 0).also { check(it >= 0) })
    }
    private fun write(policy: Policy): Boolean = prefs.edit()
        .putBoolean("automaticCompanionUpdates", policy.automatic)
        .putBoolean("allowMeteredCompanionUpdates", policy.metered)
        .putBoolean("companionUpdatesEnabled", policy.enabled)
        .putLong("companionUpdateGrantGeneration", policy.generation).commit()
    fun set(enabled: Boolean? = null, automatic: Boolean? = null, metered: Boolean? = null) = synchronized(lock) {
        val old = readLocked()
        val desired = old.copy(enabled = enabled ?: if (automatic == true) true else old.enabled,
            automatic = if (enabled == false) false else automatic ?: old.automatic, metered = metered ?: old.metered)
        if (desired == old) return@synchronized
        check(old.generation < Long.MAX_VALUE) { "unavailable" }
        val next = desired.copy(generation = old.generation + 1)
        if (!runCatching { write(next) }.getOrDefault(false)) {
            try { write(old) } catch (_: Exception) { unavailable.add(java.lang.ref.WeakReference(prefs)) }
            throw IllegalStateException("unavailable")
        }
        changed()
    }
    companion object {
        private val lock = Any()
        private val unavailable = mutableListOf<java.lang.ref.WeakReference<android.content.SharedPreferences>>()
    }
}
