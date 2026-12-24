package local.androidrelay.companion.relay

import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.AtomicFile
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.SafeTransferStore
import local.androidrelay.companion.protocolv2.V2GatewayOperation
import local.androidrelay.companion.protocolv2.V2HelperOperation
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.util.UUID

internal object CompanionPackageInstaller {
    const val ACTION_STATUS = "local.androidrelay.companion.UPDATE_INSTALL_STATUS"
    private const val ACTION_CONSENT = "local.androidrelay.companion.UPDATE_INSTALL_CONFIRMATION"
    private val receiptLock = Any()
    @Volatile private var receiptStore: ReceiptStore? = null
    private val reconcilePending = java.util.concurrent.atomic.AtomicBoolean()
    private fun store(context: Context): ReceiptStore = receiptStore ?: synchronized(receiptLock) {
        receiptStore ?: ReceiptStore(context.applicationContext).also { receiptStore = it }
    }
    private fun authorized(context: Context, value: CompanionInstallCoordinator.Receipt): Boolean {
        val settings = ProductSettings(context)
        return settings.connected && !settings.updateGrantRevoked(value) &&
            RelayConfigurationStore.load(context)?.pairingID == value.pairing
    }
    private fun coordinator(context: Context, file: File? = null, admitted: () -> Boolean = { true }) =
        CompanionInstallCoordinator(store(context), Platform(context, file), finished = {
            ProductSettings(context).endCompanionUpdateOnce(it.pairing, it.version, it.generation)
        }) { admitted() && authorized(context, it) }
    private fun continuation(context: Context) = CompanionConsentContinuation(store(context), coordinator(context),
        ConsentActions(context), { authorized(context, it) })

    fun install(context: Context, pairing: String, command: V2GatewayOperation, file: File, admitted: () -> Boolean) {
        GatewayProtocol.validate(command)
        val settings = ProductSettings(context)
        check(admitted() && settings.companionUpdateDeliveryAllowed &&
            RelayConfigurationStore.load(context)?.pairingID == pairing) { "permission" }
        val target = CompanionInstallCoordinator.Receipt(pairing, checkNotNull(command.resourceID),
            (command.parameters["versionCode"] as Number).toLong(), command.parameters["sha256"] as String,
            file.length(), settings.companionUpdateGrantGeneration, UUID.randomUUID().toString())
        try {
            validateFile(context, command, file)
            val receipt = coordinator(context, file, admitted).begin(target)
            check(receipt.sameArtifact(target)) { "busy" }
        }
        finally { ProductSignals.changed() }
    }
    private fun validateFile(context: Context, command: V2GatewayOperation, file: File) {
        require(file.isFile) { "not_found" }
        GatewayUpdates.validateAPKSize(file.length())
        require(SafeTransferStore.hash(file) == command.parameters["sha256"]) { "corrupt" }
        val pm = context.packageManager
        val archive = pm.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES) ?: error("corrupt")
        val installed = pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        GatewayUpdates.validateIdentity(context.packageName, archive.packageName, installed.longVersionCode, archive.longVersionCode,
            (command.parameters["versionCode"] as Number).toLong(),
            installed.signingInfo?.apkContentsSigners?.map { it.toCharsString() }?.toSet(),
            archive.signingInfo?.apkContentsSigners?.map { it.toCharsString() }?.toSet())
    }
    fun state(context: Context, installedVersion: Long): CompanionInstallCoordinator.Receipt? {
        val snapshot = store(context).read() ?: return null
        val installed = snapshot.completedBy(installedVersion)
        if (!installed && !snapshot.needsReconciliation && !needsRevocation(context, snapshot) && !continuation(context).hasSavedAction(snapshot)) return snapshot
        if (reconcilePending.compareAndSet(false, true)) RelayExecution.updates.execute {
            try {
                val changed = synchronized(this) {
                    val before = store(context).read()
                    val current = coordinator(context).reconcile(RelayConfigurationStore.load(context)?.pairingID, installedVersion)
                    val continuation = continuation(context)
                    if (current != null && needsRevocation(context, current)) continuation.revoke() else continuation.recover()
                    before != store(context).read()
                }
                if (changed) ProductSignals.changed()
            } finally { reconcilePending.set(false) }
        }
        return if (installed) snapshot.copy(state = CompanionInstallCoordinator.State.COMPLETED) else snapshot
    }
    private fun needsRevocation(context: Context, receipt: CompanionInstallCoordinator.Receipt) =
        !receipt.state.terminal && receipt.state != CompanionInstallCoordinator.State.REVOKED && ProductSettings(context).updateGrantRevoked(receipt)

    @Synchronized fun revoke(context: Context) {
        try { continuation(context).revoke() }
        catch (_: UnresolvedInstall) { RelayFailureDiagnostics.update(2) }
        ProductSignals.changed()
    }

    fun continueOnPhoneAsync(activity: Activity, completed: (Result<Unit>) -> Unit) {
        RelayExecution.updates.execute {
            val action = runCatching { phoneContinuation(activity) }
            activity.runOnUiThread { completed(action.mapCatching { it.invoke() }) }
        }
    }
    private fun phoneContinuation(activity: Activity): () -> Unit {
        val old = synchronized(this) { continuation(activity).recover() } ?: return {}
        val saved = if (!old.submitted && old.state == CompanionInstallCoordinator.State.REVOKED)
            old.copy(generation = ProductSettings(activity).companionUpdateGrantGeneration) else old
        check(authorized(activity, saved)) { "permission" }
        if (saved.state == CompanionInstallCoordinator.State.PREPARED ||
            saved.state == CompanionInstallCoordinator.State.BLOCKED_PERMISSION ||
            !saved.submitted && saved.state == CompanionInstallCoordinator.State.REVOKED) {
            if (!activity.packageManager.canRequestPackageInstalls()) {
                return { activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}"))) }
            }
            val command = V2GatewayOperation(requestID = UUID.randomUUID().toString(),
                operation = V2HelperOperation.COMPANIONUPDATE, resourceID = saved.resource,
                parameters = mapOf("packageName" to activity.packageName, "versionCode" to saved.version, "sha256" to saved.hash))
            val file = File(activity.filesDir, "gateway-updates/${saved.pairing}/${saved.resource}.apk")
            GatewayUpdates.reserveInstall(saved.pairing, saved.resource).use {
                install(activity, saved.pairing, command, file) { true }
            }
            return {}
        }
        if (saved.state == CompanionInstallCoordinator.State.PENDING_CONSENT) {
            return { launchPhoneConsent(activity, saved) }
        }
        return {}
    }
    private fun launchPhoneConsent(activity: Activity, saved: CompanionInstallCoordinator.Receipt) {
            check(authorized(activity, saved)) { "permission" }
            val pending = PendingIntent.getActivity(activity, saved.session, consentWrapper(activity, saved),
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE) ?: error("unavailable")
            if (Build.VERSION.SDK_INT >= 34) {
                val options = android.app.ActivityOptions.makeBasic().apply {
                    setPendingIntentBackgroundActivityStartMode(android.app.ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
                }
                pending.send(activity, 0, null, null, null, null, options.toBundle())
            } else pending.send()
    }
    @Synchronized fun launchPreservedConsent(activity: Activity, launch: Intent) {
        val saved = continuation(activity).recover() ?: error("unavailable")
        check(saved.state == CompanionInstallCoordinator.State.PENDING_CONSENT && authorized(activity, saved)) { "permission" }
        check(launch.action == ACTION_CONSENT && launch.data == consentWrapper(activity, saved).data &&
            launch.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) == saved.session &&
            ConsentActions(activity).exists(saved)) { "unavailable" }
        @Suppress("DEPRECATION")
        val confirmation = launch.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: error("unavailable")
        activity.startActivity(confirmation)
    }
    @Synchronized fun status(context: Context, intent: Intent) {
        if (intent.action != ACTION_STATUS) return
        if (!intent.hasExtra(PackageInstaller.EXTRA_STATUS)) return
        val nonce = intent.data?.lastPathSegment ?: return
        val session = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val state = CompanionInstallMode.state(status)
        if (state == CompanionInstallCoordinator.State.PENDING_CONSENT) {
            @Suppress("DEPRECATION")
            val confirmation = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
            if (confirmation != null) continuation(context).pending(nonce, session, confirmation)
            else coordinator(context).status(nonce, session, CompanionInstallCoordinator.State.UNKNOWN)
        } else {
            val saved = coordinator(context).status(nonce, session, state) ?: return
            if (saved.nonce == nonce && saved.session == session && (saved.state.terminal ||
                    saved.state == CompanionInstallCoordinator.State.AWAITING_RECONNECT || saved.state == CompanionInstallCoordinator.State.REVOKED)) ConsentActions(context).discard(saved)
        }
        ProductSignals.changed()
    }

    private fun consentWrapper(context: Context, receipt: CompanionInstallCoordinator.Receipt) =
        Intent(context, CompanionInstallConsentActivity::class.java).apply {
            action = ACTION_CONSENT
            data = Uri.parse("androidrelay-update://consent/${receipt.nonce}")
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
            putExtra(PackageInstaller.EXTRA_SESSION_ID, receipt.session)
        }
    private class ConsentActions(private val context: Context) : CompanionConsentContinuation.Actions<Intent> {
        private fun existing(receipt: CompanionInstallCoordinator.Receipt): PendingIntent? =
            PendingIntent.getActivity(context, receipt.session, consentWrapper(context, receipt),
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE)
        override fun preserve(receipt: CompanionInstallCoordinator.Receipt, action: Intent) {
            val pending = PendingIntent.getActivity(context, receipt.session, consentWrapper(context, receipt).apply {
                putExtra(Intent.EXTRA_INTENT, action)
            }, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val manager = context.getSystemService(android.app.NotificationManager::class.java)
            val title = local.androidrelay.companion.UiText.text("폰 앱 업데이트")
            manager.createNotificationChannel(android.app.NotificationChannel("companion-update", title, android.app.NotificationManager.IMPORTANCE_DEFAULT))
            manager.notify("companion-update", receipt.session, android.app.Notification.Builder(context, "companion-update")
                .setSmallIcon(local.androidrelay.companion.R.drawable.product_notification)
                .setContentTitle(title).setContentIntent(pending).setOnlyAlertOnce(true).setAutoCancel(true).build())
        }
        override fun exists(receipt: CompanionInstallCoordinator.Receipt): Boolean {
            val session = context.packageManager.packageInstaller.getSessionInfo(receipt.session) ?: return false
            return session.appPackageName == context.packageName && session.installerPackageName == context.packageName &&
                existing(receipt) != null
        }
        override fun launch(receipt: CompanionInstallCoordinator.Receipt) {
            val pending = existing(receipt) ?: error("unavailable")
            try { pending.send() } catch (_: PendingIntent.CanceledException) { error("unavailable") }
        }
        override fun discard(receipt: CompanionInstallCoordinator.Receipt) {
            existing(receipt)?.cancel()
            context.getSystemService(android.app.NotificationManager::class.java).cancel("companion-update", receipt.session)
        }
    }

    private class Platform(private val context: Context, private val file: File?) : CompanionInstallCoordinator.Platform {
        private val installer get() = context.packageManager.packageInstaller
        override fun canInstall() = context.packageManager.canRequestPackageInstalls()
        override fun hasSession(session: Int) = installer.getSessionInfo(session) != null
        override fun abandon(session: Int) { installer.abandonSession(session) }
        override fun discardConsent(receipt: CompanionInstallCoordinator.Receipt) = ConsentActions(context).discard(receipt)
        override fun prepare(receipt: CompanionInstallCoordinator.Receipt): Int {
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setAppPackageName(context.packageName); setSize(receipt.bytes)
                if (Build.VERSION.SDK_INT >= 31) {
                    val requiresAction = CompanionInstallMode.requireUserAction(ProductSettings(context).companionUpdatePermitted,
                        runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.isSuccess)
                    setRequireUserAction(if (requiresAction) PackageInstaller.SessionParams.USER_ACTION_REQUIRED
                        else PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                }
                if (Build.VERSION.SDK_INT >= 33) setPackageSource(PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE)
            }
            val id = installer.createSession(params)
            try {
                installer.openSession(id).use { session ->
                    val digest = MessageDigest.getInstance("SHA-256")
                    var count = 0L
                    checkNotNull(file).inputStream().use { input ->
                        session.openWrite("base.apk", 0, receipt.bytes).use { output ->
                            val buffer = ByteArray(65536)
                            while (true) {
                                val read = input.read(buffer); if (read < 0) break
                                count += read; require(count <= receipt.bytes) { "size" }
                                digest.update(buffer, 0, read); output.write(buffer, 0, read)
                            }
                            session.fsync(output)
                        }
                    }
                    require(count == receipt.bytes && digest.digest().joinToString("") { "%02x".format(it) } == receipt.hash) { "corrupt" }
                }
            } catch (error: Exception) { installer.abandonSession(id); throw error }
            return id
        }
        override fun commit(receipt: CompanionInstallCoordinator.Receipt, beforeSubmit: () -> Unit) {
            val callback = Intent(context, CompanionInstallStatusReceiver::class.java).apply {
                action = ACTION_STATUS; data = Uri.parse("androidrelay-update://status/${receipt.nonce}")
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            val sender = PendingIntent.getBroadcast(context, receipt.session, callback, flags).intentSender
            installer.openSession(receipt.session).use {
                beforeSubmit()
                it.commit(sender)
            }
        }
    }
    class UnresolvedInstall : IllegalStateException("unavailable")
    private class ReceiptStore(private val context: Context) : CompanionInstallCoordinator.Store {
        private val file = File(context.filesDir, "companion-install-v1.json")
        private val atomic = AtomicFile(file)
        @Volatile private var loaded = false
        @Volatile private var cached: CompanionInstallCoordinator.Receipt? = null
        override fun read(): CompanionInstallCoordinator.Receipt? {
            if (loaded) return cached
            return synchronized(receiptLock) {
                if (!loaded) { cached = readFile(); loaded = true }
                cached
            }
        }
        private fun readFile(): CompanionInstallCoordinator.Receipt? {
            val input = try { atomic.openRead() } catch (_: java.io.FileNotFoundException) {
                if (file.exists()) throw UnresolvedInstall()
                return null
            }
            return try {
                input.use {
                    require(file.isFile && !java.nio.file.Files.isSymbolicLink(file.toPath()) && file.length() <= 16384) { "invalid" }
                    decode(JSONObject(String(it.readBytes(), Charsets.UTF_8)))
                }
            } catch (_: org.json.JSONException) { damaged() }
            catch (_: IllegalArgumentException) { damaged() }
        }
        private fun damaged(): CompanionInstallCoordinator.Receipt? {
            RelayFailureDiagnostics.update(2)
            if (context.packageManager.packageInstaller.mySessions.any { it.appPackageName == context.packageName }) {
                throw UnresolvedInstall()
            }
            atomic.delete()
            return null
        }
        private fun decode(json: JSONObject): CompanionInstallCoordinator.Receipt {
            val receipt = CompanionInstallCoordinator.Receipt(json.getString("pairing"), json.getString("resource"),
                json.getLong("version"), json.getString("hash"), json.getLong("bytes"), json.getLong("generation"),
                json.getString("nonce"), json.getInt("session"), json.getBoolean("submitted"),
                CompanionInstallCoordinator.State.valueOf(json.getString("state")))
            require(receipt.pairing.matches(Regex("[0-9a-f-]{36}")) && receipt.resource.matches(Regex("[0-9a-f]{32}")) &&
                receipt.hash.matches(Regex("[0-9a-f]{64}")) && receipt.version in 1..Int.MAX_VALUE.toLong() &&
                receipt.bytes in 1..GatewayUpdates.MAX_APK_BYTES && receipt.generation >= 0 &&
                UUID.fromString(receipt.nonce).toString() == receipt.nonce && (!receipt.submitted || receipt.session >= 0)) { "invalid" }
            return receipt
        }
        override fun save(receipt: CompanionInstallCoordinator.Receipt) = synchronized(receiptLock) {
            val json = JSONObject().put("pairing", receipt.pairing).put("resource", receipt.resource)
                .put("version", receipt.version).put("hash", receipt.hash).put("bytes", receipt.bytes)
                .put("generation", receipt.generation).put("nonce", receipt.nonce).put("session", receipt.session)
                .put("submitted", receipt.submitted).put("state", receipt.state.name)
            val output = atomic.startWrite()
            try { output.write(json.toString().toByteArray()); atomic.finishWrite(output); cached = receipt; loaded = true }
            catch (error: Exception) { atomic.failWrite(output); throw error }
        }
    }
}

internal object CompanionInstallMode {
    fun requireUserAction(updatesFromMac: Boolean, updatesItself: Boolean) = !(updatesFromMac && updatesItself)

    fun state(status: Int): CompanionInstallCoordinator.State = when (status) {
        PackageInstaller.STATUS_PENDING_USER_ACTION -> CompanionInstallCoordinator.State.PENDING_CONSENT
        PackageInstaller.STATUS_SUCCESS -> CompanionInstallCoordinator.State.AWAITING_RECONNECT
        PackageInstaller.STATUS_FAILURE_ABORTED, PackageInstaller.STATUS_FAILURE_BLOCKED -> CompanionInstallCoordinator.State.REJECTED
        PackageInstaller.STATUS_FAILURE_STORAGE -> CompanionInstallCoordinator.State.NO_SPACE
        PackageInstaller.STATUS_FAILURE, PackageInstaller.STATUS_FAILURE_CONFLICT, PackageInstaller.STATUS_FAILURE_INCOMPATIBLE,
        PackageInstaller.STATUS_FAILURE_INVALID, PackageInstaller.STATUS_FAILURE_TIMEOUT -> CompanionInstallCoordinator.State.FAILED
        else -> CompanionInstallCoordinator.State.UNKNOWN
    }
}
