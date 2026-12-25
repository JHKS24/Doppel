package local.androidrelay.companion.clipboard

import android.content.Context
import android.os.IBinder
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals

object NativeClipboardBridge {
    @Volatile private var service: IClipboardService? = null
    @Volatile private var localOwner = false
    private var death: IBinder.DeathRecipient? = null
    private var helperGeneration = 0L
    private data class HelperKey(val binder: IBinder, val generation: Long, val apk: String, val uid: Int,
                                 val update: Long, val configuration: local.androidrelay.companion.relay.RelayConfiguration)
    private val capability = ReadOnlyHelperCapability<HelperKey>(::probeRetainedShell, ProductSignals::changed,
        { local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(6,
            local.androidrelay.companion.adb.shellRecoveryReason(it)) })
    val isActive: Boolean get() = service?.asBinder()?.isBinderAlive == true
    val locallyOwned: Boolean get() = localOwner && isActive
    private var pending: LocalStart? = null
    private var localGeneration = 0L
    class LocalStart internal constructor(val nonce: String, internal val generation: Long) {
        internal val expiresAt = android.os.SystemClock.elapsedRealtime() + 15_000
        @Volatile internal var accepted = false
        internal val ready = java.util.concurrent.CountDownLatch(1)
        fun await() = ready.await(8, java.util.concurrent.TimeUnit.SECONDS)
    }
    @Synchronized fun beginLocalStart(): LocalStart {
        pending?.ready?.countDown()
        pending = null
        val bytes = ByteArray(32).also(java.security.SecureRandom()::nextBytes)
        return LocalStart(bytes.joinToString("") { "%02x".format(it) }, ++localGeneration).also { pending = it }
    }
    @Synchronized fun currentLocalStart(value: LocalStart): Boolean =
        value.generation == localGeneration && (pending === value || (value.accepted && locallyOwned)) && android.os.SystemClock.elapsedRealtime() < value.expiresAt
    @Synchronized fun endLocalStart(value: LocalStart) { if (pending === value) pending = null }

    @Synchronized fun attach(context: Context, binder: IBinder, localNonce: String? = null): Boolean {
        check(ProductSettings(context).run { connected && enabled("clipboard") })
        if (localNonce != null) {
            check(localNonce.length == 64 && pending?.nonce == localNonce &&
                android.os.SystemClock.elapsedRealtime() < requireNotNull(pending).expiresAt) { "local_start_not_requested" }
        } else if (locallyOwned) return false
        BackgroundClipboard.initialize(context)
        val next = IClipboardService.Stub.asInterface(binder)
        val recipient = IBinder.DeathRecipient {
            synchronized(this) {
                if (service?.asBinder() == binder) {
                    helperGeneration++; capability.invalidate()
                    service = null; death = null; localOwner = false; ProductSignals.changed()
                    local.androidrelay.companion.adb.OnDeviceAdb.helperLost(context)
                }
            }
        }
        binder.linkToDeath(recipient, 0)
        try { next.subscribe(BackgroundClipboard.callback) }
        catch (error: Exception) { binder.unlinkToDeath(recipient, 0); throw error }
        val previous = service
        death?.let { runCatching { previous?.asBinder()?.unlinkToDeath(it, 0) } }
        service = next; death = recipient; localOwner = localNonce != null
        helperGeneration++; capability.invalidate()
        BackgroundClipboard.catchUp(next)
        if (previous?.asBinder() != binder) runCatching { previous?.destroy() }
        if (localOwner) { pending?.accepted = true; pending?.ready?.countDown(); pending = null }
        BackgroundClipboard.reconcile()
        ProductSignals.changed()
        canStartRetainedShell(context)
        return true
    }
    internal fun startRetainedShell(context: Context, apk: String, nonce: String, ownerUid: Int,
                                    admitted: () -> Boolean): Boolean {
        check(ProductSettings(context).connected &&
            local.androidrelay.companion.adb.OnDeviceAdb.brokerApproved(context) && admitted()) { "permission" }
        if (!isActive) return false
        val key = checkNotNull(helperKey(context)) { "permission" }
        check(key.apk == apk && key.uid == ownerUid && admitted()) { "permission" }
        if (!capability.fresh(key)) return false
        check(admitted() && helperKey(context) == key) { "cancelled" }
        val request = android.os.Parcel.obtain(); val reply = android.os.Parcel.obtain()
        return try {
            request.writeInterfaceToken("local.androidrelay.companion.clipboard.IClipboardService")
            request.writeString(apk); request.writeString(nonce); request.writeInt(ownerUid)
            val supported = key.binder.transact(IBinder.FIRST_CALL_TRANSACTION + 7, request, reply, 0)
            if (!supported) {
                local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(2, 8)
                false
            } else {
                reply.readException()
                check(reply.readInt() != 0) { "unavailable" }
                check(admitted() && helperKey(context) == key) { "cancelled" }
                true
            }
        } finally { reply.recycle(); request.recycle() }
    }
    internal fun canStartRetainedShell(context: Context): Boolean {
        return try {
            val key = helperKey(context) ?: run { capability.invalidate(); return false }
            capability.available(key) && helperKey(context) == key
        } catch (error: Exception) {
            capability.invalidate()
            local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(6,
                local.androidrelay.companion.adb.shellRecoveryReason(error))
            false
        }
    }
    private fun helperKey(context: Context): HelperKey? {
        val settings = ProductSettings(context)
        val configuration = local.androidrelay.companion.adb.OnDeviceAdb.approvedGatewayConfiguration(context) ?: return null
        if (!settings.connected ||
            !local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(context, configuration)) return null
        val info = context.packageManager.getApplicationInfo(context.packageName, 0)
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        val path = java.io.File(info.sourceDir)
        check(info.packageName == local.androidrelay.companion.adb.RetainedShellHelperBootstrap.PACKAGE &&
            info.uid == android.os.Process.myUid() && path.isFile && path.canonicalPath == info.sourceDir) { "apk_owner_only" }
        return synchronized(this) { service?.asBinder()?.takeIf { it.isBinderAlive }?.let {
            HelperKey(it, helperGeneration, info.sourceDir, info.uid, pkg.lastUpdateTime, configuration)
        } }
    }
    private fun probeRetainedShell(key: HelperKey): Boolean {
        val request = android.os.Parcel.obtain(); val reply = android.os.Parcel.obtain()
        return try {
            request.writeInterfaceToken("local.androidrelay.companion.clipboard.IClipboardService")
            request.writeString(key.apk); request.writeInt(key.uid)
            if (!key.binder.transact(IBinder.FIRST_CALL_TRANSACTION + 8, request, reply, 0)) {
                local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(6, 8)
                false
            } else {
                reply.readException()
                check(reply.readInt() == 1 && reply.dataAvail() == 0) { "unavailable" }
                check(synchronized(this) { service?.asBinder() == key.binder && helperGeneration == key.generation && key.binder.isBinderAlive }) { "cancelled" }
                true
            }
        }
        finally { reply.recycle(); request.recycle() }
    }
    fun write(text: String): Long? = service?.let { runCatching { it.setText(text) }.onFailure { local.androidrelay.companion.relay.RelayFailureDiagnostics.clipboardApply(local.androidrelay.companion.relay.ClipboardApplyFailure.NATIVE_HELPER_WRITE_FAILED) }.getOrNull() }
    fun writeSensitive(text: String): Long? = service?.let { runCatching { it.setSensitiveText(text) }.onFailure { local.androidrelay.companion.relay.RelayFailureDiagnostics.clipboardApply(local.androidrelay.companion.relay.ClipboardApplyFailure.NATIVE_HELPER_WRITE_FAILED) }.getOrNull() }
    fun captureAfter(timestamp: Long) {
        service?.let { runCatching { it.captureAfter(timestamp) }
            .onFailure { BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.CAPTURE_FAILED); ProductSignals.changed() } }
    }
    fun wirelessAdbPort(): Int = service?.let { runCatching { it.wirelessAdbPort }.getOrNull() }
        ?.takeIf { it in 1..65535 } ?: 0
    fun writeImage(uri: String): Long? = service?.let { runCatching { it.setImage(uri) }.getOrNull() }
    fun writeSensitiveImage(uri: String): Long? = service?.let { runCatching { it.setSensitiveImage(uri) }.getOrNull() }
    @Synchronized fun stop() {
        localGeneration++
        local.androidrelay.companion.adb.RetainedShellBrokerOwner.retireClipboard()
        helperGeneration++; capability.invalidate()
        pending?.ready?.countDown(); pending = null
        val previous = service ?: return; service = null; localOwner = false
        death?.let { runCatching { previous?.asBinder()?.unlinkToDeath(it, 0) } }; death = null
        runCatching { previous?.destroy() }
        ProductSignals.changed()
        BackgroundClipboard.reconcile()
    }
}
