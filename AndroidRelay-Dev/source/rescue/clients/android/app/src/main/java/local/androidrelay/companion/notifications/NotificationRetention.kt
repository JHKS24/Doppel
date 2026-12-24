package local.androidrelay.companion.notifications

import android.content.Context
import android.os.Process
import android.os.SystemClock
import android.os.UserManager
import android.service.notification.StatusBarNotification
import android.system.Os
import android.system.OsConstants
import local.androidrelay.companion.NotificationPreview
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.protocolv2.V2JSON
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayObservations
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

internal object NotificationRetention {
    data class Profile(val id: String, val serial: String?, val user: String?) {
        fun json() = JSONObject().put("sourceProfileID", id).put("serialNumber", serial ?: JSONObject.NULL)
            .put("userID", user ?: JSONObject.NULL).put("isCurrent", true)
    }
    class Scope(val pairing: String, val profile: String, val store: NotificationRetentionStore) {
        val generation = AtomicLong(0)
        private data class Failure(val reason: String)
        private val failed = java.util.concurrent.atomic.AtomicReference<Failure?>()
        var failure: String?
            get() = failed.get()?.reason
            set(value) { if (failed.getAndSet(value?.let(::Failure))?.reason != value) policyChanged() }
        fun recoverStorage() {
            val observed = failed.get() ?: return
            if (observed.reason != "storageUnavailable") return
            store.confirmWritable()
            if (failed.compareAndSet(observed, null)) policyChanged()
        }
        fun revoke() { generation.incrementAndGet(); policyChanged() }
    }
    private val policyChanges = AtomicLong(0)
    fun policyChanged() { policyChanges.incrementAndGet() }
    fun policyRevision(): String = "${RelayObservations.publisher.sourceEpoch}:${policyChanges.get()}"
    private val scopes = ConcurrentHashMap<String, Scope>()
    data class PostedApproval(val scope: Scope, val policy: NotificationRetentionStore.Policy, val generation: Long)
    fun postedApproval(context: Context, value: StatusBarNotification): PostedApproval? {
        @Suppress("DEPRECATION")
        if (!NotificationSourceProfile.isCurrent(value.userId, value.user == Process.myUserHandle())) return null
        val pairing = RelayConfigurationStore.load(context)?.pairingID ?: return null
        val grant = ProductSettings(context).notificationRetentionGrantGeneration
        for (scope in scopes.values.filter { it.pairing == pairing }) {
            val policy = scope.store.observedPolicy(value.packageName) ?: continue
            if (policy.armed && policy.mode == "macOnly" && policy.authorizationGeneration == grant)
                return PostedApproval(scope, policy, scope.generation.get())
        }
        return null
    }
    fun approvalIsCurrent(context: Context, value: PostedApproval): Boolean =
        RelayConfigurationStore.load(context)?.pairingID == value.scope.pairing && value.scope.generation.get() == value.generation &&
        runCatching { value.scope.store.policy(value.policy.packageName) == value.policy }.getOrDefault(false)
    fun recoveryFailed(value: PostedApproval) { value.scope.failure = "storageUnavailable" }
    fun preparePostedRecovery(context: Context) {
        val pairing = RelayConfigurationStore.load(context)?.pairingID ?: return
        val profile = currentProfile(context) ?: return
        scope(context, pairing, profile.id)
    }
    private val worker = NotificationRetentionWorker()

    fun currentProfile(context: Context): Profile? {
        val serial = runCatching {
            context.getSystemService(UserManager::class.java)?.getSerialNumberForUser(Process.myUserHandle())
        }.getOrNull()?.takeIf { it >= 0 }
        val id: Int? = null
        val profile = NotificationSourceProfile.from(true, serial, id).id ?: return null
        return Profile(profile, serial?.toString(), id?.toString())
    }
    fun scope(context: Context, pairing: String, profile: String): Scope {
        check(currentProfile(context)?.id == profile) { "permission" }
        val folder = NotificationRetentionStore.folder(context.noBackupFilesDir, pairing, profile)
        val name = folder.name
        return scopes.computeIfAbsent(name) {
            val parent = checkNotNull(folder.parentFile)
            if (!parent.exists()) { check(parent.mkdir()) { "unavailable" }; syncDirectory(context.noBackupFilesDir) }
            Scope(pairing, profile, NotificationRetentionStore(folder, NotificationRetentionCipher(name), ::syncDirectory,
                currentRevisions = { NotificationMetadata.initialize(context); NotificationMetadata.currentRevisions() }))
        }
    }
    fun profileResult(context: Context, pairing: String): JSONObject {
        val profile = currentProfile(context)
        var scope: Scope? = null
        if (profile != null) scope = runCatching { scope(context, pairing, profile.id) }.getOrNull()
        NotificationSensitiveAccess.prepareRead(context)
        val hidden = NotificationPrivacySettings.hidden
        val forced = NotificationPrivacySettings.forcedHidden
        val summary = runCatching {
            scope?.recoverStorage()
            scope?.store?.summary({ project(it, hidden, forced) }, "$hidden:$forced")
        }.getOrNull()
        return JSONObject().put("type", "notificationRetentionProfile").put("version", 1)
            .put("currentProfile", profile?.json() ?: JSONObject.NULL)
            .put("supportedModes", JSONArray(NotificationRetentionStore.MODES.sorted()))
            .put("listenerReady", RelayNotificationListenerService.isConnected() && ProductPermissions.hasNotificationAccess(context))
            .put("storageReady", summary != null).put("storageState", scope?.failure ?: if (summary != null) "ready" else "storageUnavailable")
            .put("archiveEpoch", scope?.store?.epoch ?: JSONObject.NULL).put("archiveRevision", summary?.first?.toString() ?: "0")
            .put("archiveSequence", if (summary != null) scope?.store?.sequence() else "0")
            .put("retainedCount", summary?.second ?: 0).put("unacknowledgedCount", summary?.third ?: 0).put("receiverReadySupported", false)
    }
    fun policyResult(context: Context, scope: Scope, name: String): JSONObject {
        scope.recoverStorage()
        val policy = scope.store.policy(name)
        val listener = RelayNotificationListenerService.isConnected() && ProductPermissions.hasNotificationAccess(context)
        val reason = scope.failure ?: if (!ProductSettings(context).allows("notifications")) "permission"
            else if (!listener) "listenerUnavailable" else null
        val authorizedArm = policy.armed && policy.authorizationGeneration == ProductSettings(context).notificationRetentionGrantGeneration
        val state = when {
            !authorizedArm -> "disabled"
            reason != null -> "blocked"
            else -> "active"
        }
        return policy.json().apply { remove("authorizationGeneration") }.put("type", "notificationRetentionPolicy").put("version", 1).put("sourceProfileID", scope.profile)
            .put("armed", authorizedArm).put("effectiveState", state).put("reason", reason ?: JSONObject.NULL)
            .put("receiverLeaseRemainingMs", 0)
    }
    fun project(payload: String): String = project(payload, NotificationPrivacySettings.hidden, NotificationPrivacySettings.forcedHidden)
    private fun project(payload: String, hidden: Boolean, forced: Boolean): String {
        val raw = V2JSON.parse(payload.toByteArray())
        val projected = if (hidden) NotificationPrivacyPolicy.row(raw, forced) else raw
        return String(V2JSON.encodeObject(projected), Charsets.UTF_8)
    }
    fun page(context: Context, scope: Scope, limit: Int, cursor: String?): JSONObject {
        NotificationSensitiveAccess.prepareRead(context)
        return NotificationRetentionPage.encode(scope.store, scope.profile, limit, cursor, ::project)
    }

    internal fun moves(preview: NotificationPreview, policy: NotificationRetentionStore.Policy, grant: String) =
        preview.canDismiss && policy.armed && policy.mode == "macOnly" && policy.authorizationGeneration == grant

    fun posted(context: Context, entry: NotificationInventory.Entry, recovering: Boolean = false,
        expectedApproval: PostedApproval? = null, retryWhenAvailable: () -> Unit): Boolean {
        val app = context.applicationContext
        if (!ProductSettings(app).allows("notifications") || !ProductPermissions.hasNotificationAccess(app)) return true
        val pairing = RelayConfigurationStore.load(app)?.pairingID ?: return true
        val preview = entry.preview
        val profile = preview.sourceProfileID ?: return true
        if (currentProfile(app)?.id != profile) return true
        val scope = try { scope(app, pairing, profile) } catch (_: Exception) { return true }
        val policy = try { scope.store.policy(preview.appPackage) } catch (_: IllegalArgumentException) { return true } catch (_: Exception) { scope.failure = "storageUnavailable"; return true }
        if (!moves(preview, policy, ProductSettings(app).notificationRetentionGrantGeneration)) return true
        val fields = preview.fieldsV2 ?: return true
        if (recovering && !scope.store.containsPending(preview.key, fields.logicalRevision)) return true
        val captured = scope.generation.get()
        if (expectedApproval != null && (scope !== expectedApproval.scope || policy != expectedApproval.policy || captured != expectedApproval.generation)) return true
        val key = preview.key; val revision = fields.logicalRevision; val sourceEpoch = RelayObservations.publisher.sourceEpoch
        val payload: String
        try {
            NotificationSensitiveAccess.prepareRead(app)
            if (NotificationPrivacySettings.forcedHidden) return true
            payload = NotificationSnapshotReader.retained(preview, JSONArray(entry.actions)).toString()
        } catch (_: Exception) { return true }
        return worker.post(Runnable {
            fun permitted(): Boolean = scope.generation.get() == captured &&
                !NotificationPrivacySettings.forcedHidden &&
                ProductSettings(app).allows("notifications") &&
                policy.authorizationGeneration == ProductSettings(app).notificationRetentionGrantGeneration && ProductPermissions.hasNotificationAccess(app) &&
                RelayConfigurationStore.load(app)?.pairingID == pairing &&
                runCatching { scope.store.policy(policy.packageName) == policy }.getOrDefault(false)
            try {
                NotificationRetentionCommit.run(scope.store, sourceEpoch, key, revision, payload, ::permitted, installed = {},
                    cancel = { RelayNotificationListenerService.cancelRetained(key, revision, profile, ::permitted) },
                    refresh = { NotificationSensitiveAccess.prepareRead(app) }) ?: return@Runnable
                scope.failure = null
            } catch (error: Exception) { scope.failure = if (error.message == "space") "storageFull" else "storageUnavailable" }
            ProductSignals.notificationsChanged()
        }, retryWhenAvailable)
    }
    fun listenerClosed() { scopes.values.forEach { it.revoke() } }
    fun suspendFromConfiguration(context: Context, pairing: String, successor: String? = null) {
        val app = context.applicationContext
        val invalidatedGrant = runCatching { ProductSettings(app).notificationRetentionGrantGeneration }.getOrNull()
        val capturedEpochs = mutableMapOf<Scope, Long>()
        var revoked = false
        NotificationRetentionRevocation.enqueue(revoke = {
            scopes.values.filter { it.pairing == pairing }.forEach { it.revoke(); capturedEpochs[it] = it.generation.get() }
            revoked = runCatching { ProductSettings(app).revokeNotificationRetentionApproval() }.isSuccess
        }, schedule = { task -> worker.execute(task) }, cleanup = {
            if (invalidatedGrant != null) cleanupConfigurationGrant(app, pairing, invalidatedGrant, capturedEpochs, revoked)
            if (successor != null) runCatching { moveWaiting(app, pairing, successor) }
        }, failed = {
            capturedEpochs.forEach { (scope, epoch) -> if (scope.generation.get() == epoch) scope.failure = "storageUnavailable" }
        })
    }
    private fun moveWaiting(app: Context, pairing: String, successor: String) {
        val profile = checkNotNull(currentProfile(app)).id
        val previous = scope(app, pairing, profile)
        previous.store.moveWaiting(scope(app, successor, profile).store)
        scopes.values.remove(previous)
        ProductSignals.notificationsChanged()
    }
    private fun cleanupConfigurationGrant(app: Context, pairing: String, grant: String, epochs: Map<Scope, Long>, revoked: Boolean) {
        val profile = currentProfile(app)?.id
        val existing = profile?.let { runCatching { scope(app, pairing, it) }.getOrNull() }
        (scopes.values.filter { it.pairing == pairing } + listOfNotNull(existing)).distinct().forEach { scope ->
            try {
                val changed = scope.store.suspend(grant) { epochs[scope] == scope.generation.get() }
                if (changed) policyChanged()
                if (changed && !revoked && epochs[scope] == scope.generation.get()) scope.failure = "storageUnavailable"
            } catch (_: Exception) {
                if (epochs[scope] == scope.generation.get()) scope.failure = "storageUnavailable"
            }
        }
    }
    private fun cleanupSuspendedScope(app: Context, pairing: String?, revoked: Boolean, allScopes: Boolean = false) {
        val profile = currentProfile(app)?.id
        val existing = if (pairing != null && profile != null) runCatching { scope(app, pairing, profile) }.getOrNull() else null
        (scopes.values.filter { allScopes || it.pairing == pairing } + listOfNotNull(existing)).distinct().forEach {
            it.revoke()
            try { it.store.suspend(); policyChanged(); if (!revoked) it.failure = "storageUnavailable" } catch (_: Exception) { it.failure = "storageUnavailable" }
        }
    }
    fun suspend(context: Context, pairing: String? = null) {
        val app = context.applicationContext
        scopes.values.forEach { it.revoke() }
        val revoked = runCatching { ProductSettings(app).revokeNotificationRetentionApproval() }.isSuccess
        val pair = pairing ?: RelayConfigurationStore.load(app)?.pairingID
        cleanupSuspendedScope(app, pair, revoked, allScopes = pairing == null)
    }
    fun forget(context: Context, pairing: String) {
        val app = context.applicationContext
        worker.post({
            scopes.values.removeAll { it.pairing == pairing }
            runCatching { currentProfile(app)?.id }.getOrNull()?.let {
                NotificationRetentionStore.folder(app.noBackupFilesDir, pairing, it).deleteRecursively()
            }
        }) { forget(app, pairing) }
    }
    private fun syncDirectory(directory: File) {
        val fd = Os.open(directory.absolutePath, OsConstants.O_RDONLY, 0)
        try { check(OsConstants.S_ISDIR(Os.fstat(fd).st_mode)); Os.fsync(fd) } finally { Os.close(fd) }
    }
}
