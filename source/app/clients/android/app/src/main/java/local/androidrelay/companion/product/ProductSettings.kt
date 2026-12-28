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
    fun set(feature: String, enabled: Boolean) {
        require(feature in FEATURES)
        val before = enabled(feature)
        val edit = prefs.edit().putBoolean(feature, enabled)
        if (feature == "notifications" && !enabled) edit.putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString())
        if (!edit.commit()) {
            prefs.edit().putBoolean(feature, before).apply()
            error("unavailable")
        }
        didSet(feature, enabled)
    }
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
    fun policy(recipient: String? = null): JSONObject = JSONObject().apply {
        FEATURES.forEach { put(it, enabled(it)) }
        put("automaticCompanionUpdates", automaticCompanionUpdates)
        put("allowMeteredCompanionUpdates", allowMeteredCompanionUpdates)
        val permitted = permittedUpdate(recipient)
        put("companionUpdatesEnabled", permitted != null)
        if (permitted != null && !permitted.enabled) put("companionUpdateOnce:${permitted.once}", true)
        put("companionUpdateRequestPermits", true)
        put("companionPackageInstallerAvailable", true)
        val installed = app.packageManager.getPackageInfo(app.packageName, 0).longVersionCode
        val state = companionUpdateState(installed, forDisplay = false)
        put("companionUpdatePendingConsent", state == "pending_consent")
        put("companionUpdateBlockedPermission", state == "blocked_permission")
        put("companionUpdateInstalling", state == "installing")
        put("companionUpdateUnknown", state == "unknown" || state == "revoked")
        put("companionUpdateVerified", state == "completed")
        val receipt = if (state in setOf("rejected", "failed", "no_space"))
            local.androidrelay.companion.relay.CompanionPackageInstaller.state(app, installed) else null
        val selected = receipt?.let { RelayConfigurationStore.primaryPairingID(app) }
        if (receipt != null && receipt.state.failed && receipt.pairing == selected) {
            val reason = if (receipt.state == local.androidrelay.companion.relay.CompanionInstallCoordinator.State.NO_SPACE) "space" else "unavailable"
            put("companionUpdateFailed:" + receipt.resource + ":" + reason, true)
        }
        val rejection = receipt?.rejectionPolicy(selected).orEmpty()
        put("companionUpdateRejected", rejection["companionUpdateRejected"] == true)
        rejection.forEach { (key, value) -> put(key, value) }
    }
    private val updatePolicy get() = CompanionUpdatePolicyStore(prefs, ProductSignals::changed)
    val automaticCompanionUpdates get() = unavailableClosed { updatePolicy.read().automatic }
    val allowMeteredCompanionUpdates get() = unavailableClosed { updatePolicy.read().metered }
    val companionUpdatesEnabled get() = unavailableClosed { updatePolicy.read().enabled }
    private fun permittedUpdate(recipient: String? = null): CompanionUpdatePolicyStore.Policy? {
        val policy = try { updatePolicy.read() } catch (error: IllegalStateException) {
            if (error.message == "unavailable") return null else throw error
        }
        if (policy.enabled) return policy
        if (!policy.open || recipient != null && recipient != policy.oncePairing) return null
        val allowed = policy.permits(RelayConfigurationStore.primaryPairingID(app)) {
            app.packageManager.getPackageInfo(app.packageName, 0).longVersionCode
        }
        return policy.takeIf { allowed }
    }
    val companionUpdatePermitted get() = permittedUpdate() != null
    val companionUpdateDeliveryAllowed get() = connected && companionUpdatePermitted
    fun companionUpdateTransferAllowed(origin: ContentReadCost): Boolean {
        if (!companionUpdateDeliveryAllowed) return false
        if (origin == ContentReadCost.LOCAL) return true
        if (origin != ContentReadCost.INTERNET) return false
        val network = app.getSystemService(ConnectivityManager::class.java) ?: return false
        return network.activeNetwork != null && (!network.isActiveNetworkMetered || allowMeteredCompanionUpdates)
    }
    val companionUpdateGrantGeneration get() = updatePolicy.read().generation
    internal fun updateGrantRevoked(receipt: local.androidrelay.companion.relay.CompanionInstallCoordinator.Receipt) =
        updatePolicy.read().let { it.revoked(receipt.generation) || !it.matches(receipt.pairing, receipt.version) }
    fun setCompanionUpdatesEnabled(value: Boolean) { updatePolicy.set(enabled = value); if (!value) local.androidrelay.companion.relay.CompanionPackageInstaller.revoke(app) }
    internal fun allowCompanionUpdateOnce(pairing: String, version: Long) = updatePolicy.allowOnce(pairing, version)
    internal fun endCompanionUpdateOnce(pairing: String, version: Long, grant: Long) { updatePolicy.endOnce(pairing, version, grant) }
    fun setAutomaticCompanionUpdates(value: Boolean) { updatePolicy.set(automatic = value) }
    fun setAllowMeteredCompanionUpdates(value: Boolean) { updatePolicy.set(metered = value) }
    internal fun companionUpdateState(installedVersion: Long, forDisplay: Boolean = true): String {
        val receipt = try {
            local.androidrelay.companion.relay.CompanionPackageInstaller.state(app, installedVersion)
                ?.takeIf { it.pairing == RelayConfigurationStore.load(app)?.pairingID }
        } catch (_: local.androidrelay.companion.relay.CompanionPackageInstaller.UnresolvedInstall) { return "unknown" }
        val transfer = companionUpdateTransferStatus()
        if (transfer != null && (receipt == null || receipt.state.terminal) &&
            transfer.transferID.replace("-", "") != receipt?.resource) {
            CompanionUpdateTransferStatus.phase(transfer)?.let { return it }
        }
        if (receipt == null) return "idle"
        if (!receipt.submitted && receipt.state == local.androidrelay.companion.relay.CompanionInstallCoordinator.State.REVOKED)
            return "revoked_before_install"
        val state = receipt.state.name.lowercase()
        return if (forDisplay) ProductUpdateStates.displayed(state, receipt.version, installedVersion) else state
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
    fun setPauseNotificationsOnCellular(value: Boolean): Boolean {
        val before = pauseNotificationsOnCellular
        if (value == before) return true
        val saved = try { prefs.edit().putBoolean("pauseNotificationsOnCellular", value).commit() }
            catch (_: RuntimeException) { false }
        if (!saved) {
            prefs.edit().putBoolean("pauseNotificationsOnCellular", before).apply()
            return false
        }
        ProductSignals.notificationsChanged()
        return true
    }
    val allowMacResume get() = PhoneMacResume.allowed(prefs) && !off
    fun setAllowMacResume(value: Boolean) {
        PhoneMacResume.setAllowed(prefs, value)
        reconcileConnectionService()
        if (!storedConnectionEnabled) reconcileDisconnectedNotice()
        ProductSignals.changed()
    }
    val pausedUntil get() = prefs.getLong("pausedUntil", 0)
    internal fun endPause(until: Long) { if (pausedUntil == until) prefs.edit().putLong("pausedUntil", 0).apply() }
    val offUntil get() = prefs.getLong("offUntil", 0)
    val off get() = System.currentTimeMillis() < offUntil
    val connectionEnabled get() = storedConnectionEnabled && !off
    private val storedConnectionEnabled get() = prefs.getBoolean("connectionEnabled", true)
    val connected get() = connectionEnabled && System.currentTimeMillis() >= pausedUntil
    fun pause() { PhoneOff.cancelPending(); savePause(prefs, System.currentTimeMillis());local.androidrelay.companion.adb.ConnectionDebugging.stop(app);ProductSignals.sharingStateChanged();local.androidrelay.companion.notifications.NotificationRetention.suspend(app);local.androidrelay.companion.relay.ScreenSharingRevocation.revoke(app);local.androidrelay.companion.relay.CompanionPackageInstaller.revoke(app);local.androidrelay.companion.clipboard.NativeClipboardBridge.stop(); local.androidrelay.companion.guard.GuardClient.release(app); ProductFindPhone.stop(); local.androidrelay.companion.relay.PhonePauseExpiry.restore(app); ProductSignals.changed() }
    fun disconnect() {
        PhoneOff.cancelPending()
        check(prefs.edit().putBoolean("connectionEnabled", false).putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString()).commit())
        local.androidrelay.companion.adb.ConnectionDebugging.stop(app)
        ProductSignals.sharingStateChanged()
        local.androidrelay.companion.notifications.NotificationRetention.suspend(app)
        local.androidrelay.companion.relay.ScreenSharingRevocation.revoke(app)
        local.androidrelay.companion.relay.CompanionPackageInstaller.revoke(app)
        local.androidrelay.companion.clipboard.NativeClipboardBridge.stop()
        ProductFindPhone.stop()
        ProductRuntime.lastMacSeen = 0
        local.androidrelay.companion.guard.GuardClient.release(app)
        app.stopService(Intent(app, RelayForegroundService::class.java))
        reconcileConnectionService()
        local.androidrelay.companion.relay.PhonePauseExpiry.restore(app)
        ProductSignals.changed()
        reconcileDisconnectedNotice()
    }
    private fun reconcileConnectionService() {
        local.androidrelay.companion.relay.RelayStartupCoordinator.reconcileServices(app)
    }
    private fun reconcileDisconnectedNotice() {
        val mode = local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(app, connected, connectionEnabled, mobileDataEnabled)
        if (mode == null) local.androidrelay.companion.QuickShareNotificationActions.showDisconnected(app)
        else local.androidrelay.companion.QuickShareNotificationActions.clearDisconnected(app)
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
        ProductRuntime.lastMacSeen = 0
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
        if (connectionEnabled) local.androidrelay.companion.adb.ConnectionDebugging.resume(app)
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
        if (!configuration.localOnly && local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(app, connected, connectionEnabled, mobileDataEnabled) ==
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.RELAY) {
            app.startForegroundService(Intent(app, RelayForegroundService::class.java).setAction("retry"))
        } else {
            local.androidrelay.companion.relay.RelayPhoneSessions.retryCarriers(configuration)
            local.androidrelay.companion.bridge.NativeLANRuntime.refresh()
            ProductSignals.changed()
        }
    }
    fun switchToMac(pairingID: String) {
        RelayConfigurationStore.selectExclusive(app, pairingID)
        CompanionUpdateCheckResult.clear()
        resume()
    }
    fun setMacConnectionEnabled(pairingID: String, value: Boolean) {
        val before = RelayConfigurationStore.primaryPairingID(app)
        RelayConfigurationStore.setEnabled(app, pairingID, value)
        if (before != RelayConfigurationStore.primaryPairingID(app)) CompanionUpdateCheckResult.clear()
        if (value) resume() else reconcileMacConnections()
    }
    fun selectPrimaryMac(pairingID: String) {
        RelayConfigurationStore.selectPrimary(app, pairingID)
        CompanionUpdateCheckResult.clear()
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
        val outgoing = local.androidrelay.companion.sharing.OutgoingFileStore(app)
        val owner = outgoing.owner(pairingID)
        RelayConfigurationStore.forgetPairing(app, pairingID) {
            owner?.let {
                local.androidrelay.companion.product.send.Sending.forget(app, it)
                outgoing.withdrawAll(it)
            }
            check(app.getSharedPreferences("relay_waiting_state_" + pairingID, Context.MODE_PRIVATE).edit().clear().commit())
            val waiting = app.getSharedPreferences("relay_waiting_state", Context.MODE_PRIVATE)
            if (waiting.getString("pairingID", null) == pairingID) check(waiting.edit().clear().commit())
            check(app.getSharedPreferences("relay_action_receipts", Context.MODE_PRIVATE).edit()
                .remove(pairingID).remove(pairingID + ".derived").remove(pairingID + ".archive-v1").commit())
            val actionArchive = local.androidrelay.companion.relay.FileRelayActionArchive.directory(app.noBackupFilesDir, pairingID)
            check(!actionArchive.exists() || actionArchive.deleteRecursively()) { "receipt_archive_remove" }
            DoppReminders.forget(app, pairingID)
            local.androidrelay.companion.notifications.NotificationRetention.forget(app, pairingID)
            local.androidrelay.companion.relay.RelayBulkRouter.forget(pairingID)
            listOf("bulk-transfers.v2", "gateway-updates").forEach { java.io.File(app.filesDir, "$it/$pairingID").deleteRecursively() }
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
        internal fun savePause(prefs: android.content.SharedPreferences, now: Long) {
            check(prefs.edit().putLong("pausedUntil", now + 3_600_000)
                .putString("notificationRetentionGrantGeneration", java.util.UUID.randomUUID().toString()).commit())
            ProductRuntime.lastMacSeen = 0
        }

        internal const val HELPER_TRANSITION = "local.androidrelay.helper.connectionTransition"
        val FEATURES = listOf("notifications", "messages", "calls", "photos", "files", "clipboard", "screen")
    }
}

internal class CompanionUpdatePolicyStore(private val prefs: android.content.SharedPreferences, private val changed: () -> Unit) {
    data class Policy(val enabled: Boolean = true, val automatic: Boolean = true, val metered: Boolean = false, val generation: Long = 0,
                      val revokedAt: Long = 0, val once: Long = 0, val oncePairing: String = "") {
        val open get() = enabled || once > 0 && oncePairing.isNotEmpty()
        fun revoked(grant: Long) = !open || grant < revokedAt
        fun matches(pairing: String?, version: Long) = enabled || open && oncePairing == pairing && once == version
        fun permits(pairing: String?, version: Long = once, installed: () -> Long) =
            enabled || matches(pairing, version) && once > installed()
        fun permitsAutomatic(isMetered: Boolean) = enabled && automatic && (!isMetered || metered)
    }
    fun read(): Policy = synchronized(lock) { readLocked() }
    private fun readLocked(): Policy {
        unavailable.removeAll { it.get() == null }
        check(unavailable.none { it.get() === prefs }) { "unavailable" }
        val fresh = Policy()
        return Policy(prefs.getBoolean("companionUpdatesEnabled", fresh.enabled), prefs.getBoolean("automaticCompanionUpdates", fresh.automatic),
            prefs.getBoolean("allowMeteredCompanionUpdates", fresh.metered), prefs.getLong("companionUpdateGrantGeneration", 0).also { check(it >= 0) },
            prefs.getLong("companionUpdateRevokedAt", 0), prefs.getLong("companionUpdateOnce", 0),
            prefs.getString("companionUpdateOncePairing", "").orEmpty())
    }
    private fun write(policy: Policy): Boolean = prefs.edit()
        .putBoolean("automaticCompanionUpdates", policy.automatic)
        .putBoolean("allowMeteredCompanionUpdates", policy.metered)
        .putBoolean("companionUpdatesEnabled", policy.enabled)
        .putLong("companionUpdateRevokedAt", policy.revokedAt)
        .putLong("companionUpdateOnce", policy.once)
        .putString("companionUpdateOncePairing", policy.oncePairing)
        .putLong("companionUpdateGrantGeneration", policy.generation).commit()
    fun set(enabled: Boolean? = null, automatic: Boolean? = null, metered: Boolean? = null) {
        change { old ->
            val keepOnce = enabled == null && automatic != true
            old.copy(enabled = enabled ?: if (automatic == true) true else old.enabled,
                automatic = if (enabled == false) false else automatic ?: old.automatic, metered = metered ?: old.metered,
                once = if (keepOnce) old.once else 0, oncePairing = if (keepOnce) old.oncePairing else "")
        }
    }
    fun allowOnce(pairing: String, version: Long) = change { old ->
        if (old.enabled) old else old.copy(once = version, oncePairing = pairing)
    }
    fun endOnce(pairing: String, version: Long, grant: Long) = change {
        if (it.oncePairing == pairing && it.once == version && !it.revoked(grant)) it.copy(once = 0, oncePairing = "") else it
    }
    private fun change(next: (Policy) -> Policy) = synchronized(lock) {
        val old = readLocked()
        val desired = next(old)
        if (desired == old) return@synchronized old.generation
        check(old.generation < Long.MAX_VALUE) { "unavailable" }
        val revoked = old.open && !desired.enabled && (old.enabled || old.once != desired.once || old.oncePairing != desired.oncePairing)
        val next = desired.copy(generation = old.generation + 1,
            revokedAt = if (revoked) old.generation + 1 else old.revokedAt)
        if (!runCatching { write(next) }.getOrDefault(false)) {
            try { write(old) } catch (_: Exception) { unavailable.add(java.lang.ref.WeakReference(prefs)) }
            throw IllegalStateException("unavailable")
        }
        changed()
        next.generation
    }
    companion object {
        private val lock = Any()
        private val unavailable = mutableListOf<java.lang.ref.WeakReference<android.content.SharedPreferences>>()
    }
}
