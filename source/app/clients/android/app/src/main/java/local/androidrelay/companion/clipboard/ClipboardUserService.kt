package local.androidrelay.companion.clipboard

import android.content.ClipData
import android.os.Binder
import android.os.IBinder
import android.os.Parcel
import java.lang.reflect.Method
import java.lang.reflect.Proxy

class ClipboardUserService : IClipboardService.Stub() {
    @Volatile private var ownerUID: Int? = null
    private fun requireOwner() {
        val caller = Binder.getCallingUid()
        check(caller == android.os.Process.myUid() || caller == ownerUID) { "clipboard_owner_only" }
    }
    private val service: Any = run {
        val binder = Class.forName("android.os.ServiceManager")
            .getMethod("getService", String::class.java).invoke(null, "clipboard") as IBinder
        Class.forName("android.content.IClipboard\$Stub")
            .getMethod("asInterface", IBinder::class.java).invoke(null, binder) ?: error("Clipboard service unavailable")
    }
    private var callback: IClipboardCallback? = null
    private var suppressDigest: String? = null
    private var suppressUntil = 0L
    private var suppressTimestamp = 0L
    private var catchUpAfter = Long.MIN_VALUE
    private data class ImageOffer(val uri: android.net.Uri, val timestamp: Long, val generation: Long)
    private val generation = java.util.concurrent.atomic.AtomicLong()
    private val writeSignal = ClipboardWriteSignal()
    private val pendingImage = java.util.concurrent.atomic.AtomicReference<ImageOffer?>()
    private val imageRunning = java.util.concurrent.atomic.AtomicBoolean()
    private val imageWorker = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val listenerBinder = object : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code == IBinder.INTERFACE_TRANSACTION) {
                reply?.writeString("android.content.IOnPrimaryClipChangedListener")
                return true
            }
            if (code != IBinder.FIRST_CALL_TRANSACTION) return super.onTransact(code, data, reply, flags)
            data.enforceInterface("android.content.IOnPrimaryClipChangedListener")
            writeSignal.changed()
            changed()
            return true
        }
    }
    private val listener: Any = Class.forName("android.content.IOnPrimaryClipChangedListener").let { type ->
        Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { _, method, _ ->
            when (method.name) { "asBinder" -> listenerBinder; "dispatchPrimaryClipChanged" -> { changed(); null }; else -> null }
        }
    }
    private fun method(name: String): Method = service.javaClass.methods.first { it.name == name }
    private fun invoke(name: String, first: Any? = null): Any? {
        val method = method(name)
        var strings = 0
        val args = method.parameterTypes.map { type ->
            when {
                type == String::class.java -> if (strings++ == 0) "com.android.shell" else null
                type == Int::class.javaPrimitiveType -> 0
                type == Boolean::class.javaPrimitiveType -> false
                type == ClipData::class.java -> first
                type.name == "android.content.IOnPrimaryClipChangedListener" -> listener
                else -> error("Unsupported clipboard signature")
            }
        }.toTypedArray()
        val identity = Binder.clearCallingIdentity()
        return try { method.invoke(service, *args) } finally { Binder.restoreCallingIdentity(identity) }
    }
    @Synchronized override fun subscribe(callback: IClipboardCallback) {
        if (ownerUID != null) requireOwner()
        ownerUID = Binder.getCallingUid()
        if (this.callback != null) runCatching { invoke("removePrimaryClipChangedListener") }
        this.callback = callback
        callback.asBinder().linkToDeath({ destroy() }, 0)
        invoke("addPrimaryClipChangedListener")
    }
    @Synchronized override fun captureAfter(timestamp: Long) {
        requireOwner()
        catchUpAfter = timestamp
        changed()
        catchUpAfter = Long.MIN_VALUE
    }
    private val brokerBootstrap = local.androidrelay.companion.adb.RetainedShellHelperBootstrap(
        installed = {
            val binder = Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java)
                .invoke(null, "package") as IBinder
            val manager = Class.forName("android.content.pm.IPackageManager\$Stub")
                .getMethod("asInterface", IBinder::class.java).invoke(null, binder)
            val info = local.androidrelay.companion.adb.readRetainedShellApplicationInfo(manager,
                android.os.Process.myUid() / 100000) as android.content.pm.ApplicationInfo
            val path = java.io.File(info.sourceDir)
            check(path.isFile && path.canonicalPath == info.sourceDir) { "apk_owner_only" }
            local.androidrelay.companion.adb.RetainedShellHelperBootstrap.Installed(info.packageName, info.uid, info.sourceDir)
        }, classpath = { android.system.Os.getenv("CLASSPATH") })
    override fun startRetainedShell(apk: String, nonce: String, ownerUid: Int): Boolean {
        val caller = Binder.getCallingUid()
        val registered = ownerUID
        check(caller >= 10000 && caller == registered && caller == ownerUid) { "owner_only" }
        val identity = Binder.clearCallingIdentity()
        return try { brokerBootstrap.start(caller, registered, ownerUid, apk, nonce) }
        finally { Binder.restoreCallingIdentity(identity) }
    }
    override fun canStartRetainedShell(apk: String, ownerUid: Int): Boolean {
        val caller = Binder.getCallingUid()
        val registered = ownerUID
        check(caller >= 10000 && caller == registered && caller == ownerUid) { "owner_only" }
        val identity = Binder.clearCallingIdentity()
        return try { brokerBootstrap.available(caller, registered, ownerUid, apk) }
        finally { Binder.restoreCallingIdentity(identity) }
    }
    override fun getWirelessAdbPort(): Int {
        requireOwner()
        val identity = Binder.clearCallingIdentity()
        return try {
            val binder = Class.forName("android.os.ServiceManager")
                .getMethod("getService", String::class.java).invoke(null, "adb") as IBinder
            val manager = Class.forName("android.debug.IAdbManager\$Stub")
                .getMethod("asInterface", IBinder::class.java).invoke(null, binder)
            (manager.javaClass.getMethod("getAdbWirelessPort").invoke(manager) as Int)
                .takeIf { it in 1..65535 } ?: 0
        } catch (_: Exception) { 0 }
        finally { Binder.restoreCallingIdentity(identity) }
    }
    @Synchronized private fun changed() {
        val ticket = generation.incrementAndGet()
        pendingImage.set(null)
        runCatching {
            val description = invoke("getPrimaryClipDescription") as? android.content.ClipDescription
            if (ClipboardPrivacy.isSensitive(description)) {
                callback?.onHealth("sensitive", description!!.timestamp)
                return
            }
            val clip = invoke("getPrimaryClip") as? ClipData ?: return
            if (ClipboardPrivacy.isSensitive(clip.description)) {
                callback?.onHealth("sensitive", clip.description.timestamp)
                return
            }
            if (clip.description.timestamp <= catchUpAfter) return
            if (clip.itemCount > 0 && clip.description.hasMimeType("image/*")) {
                if (ReceivedClipboardProvider.isReceived(clip.getItemAt(0).uri)) return
                clip.getItemAt(0).uri?.takeIf { it.scheme == "content" }?.let {
                    pendingImage.set(ImageOffer(it, clip.description.timestamp, ticket))
                    drainImages()
                }
                return
            }
            val text = if (clip.itemCount > 0) clip.getItemAt(0).text?.toString().orEmpty() else ""
            if (text.isEmpty() || text.toByteArray().size > local.androidrelay.companion.product.ProtocolLimits.MAX_CLIPBOARD_BYTES) return
            val digest = local.androidrelay.companion.bridge.ClipboardOriginFingerprint.digest(text)
            if (android.os.SystemClock.elapsedRealtime() <= suppressUntil && digest == suppressDigest &&
                (suppressTimestamp == 0L || clip.description.timestamp == 0L || clip.description.timestamp == suppressTimestamp)) {
                suppressDigest = null; return
            }
            suppressDigest = null
            callback?.onChanged(text, clip.description.timestamp)
        }.onFailure {
            callback?.let { callback -> runCatching { callback.onHealth("capture_failed", 0) } }
            android.util.Log.w("RelayClipboard", "backgroundReadFailed:${(it.cause ?: it).javaClass.simpleName}")
        }
    }
    private fun drainImages() {
        if (!imageRunning.compareAndSet(false, true)) return
        imageWorker.execute {
            try {
                while (true) {
                    val offer = pendingImage.getAndSet(null) ?: break
                    runCatching {
                        if (offer.generation != generation.get()) return@runCatching
                        ShellClipboardImage.snapshot(offer.uri).use { descriptor ->
                            if (offer.generation == generation.get()) callback?.onImage(descriptor, offer.timestamp)
                        }
                    }.onFailure {
                        if (offer.generation != generation.get()) return@onFailure
                        callback?.let { callback -> runCatching { callback.onHealth("image_failed", offer.timestamp) } }
                        android.util.Log.w("RelayClipboard", "imageOpenFailed:${(it.cause ?: it).javaClass.simpleName}")
                    }
                }
            } finally {
                imageRunning.set(false)
                if (pendingImage.get() != null) drainImages()
            }
        }
    }
    @Synchronized override fun setText(text: String): Long = setText(text, sensitive = false)
    @Synchronized override fun setSensitiveText(text: String): Long = setText(text, sensitive = true)
    private fun setText(text: String, sensitive: Boolean): Long {
        requireOwner()
        require(text.toByteArray().size in 1..local.androidrelay.companion.product.ProtocolLimits.MAX_CLIPBOARD_BYTES)
        suppressDigest = local.androidrelay.companion.bridge.ClipboardOriginFingerprint.digest(text)
        suppressUntil = android.os.SystemClock.elapsedRealtime() + 5_000
        val offered = ClipData.newPlainText(local.androidrelay.companion.RelayIdentity.displayName, text)
        val clip = write(offered, sensitive) ?: run { suppressTimestamp = 0; return 0 }
        check(clip.itemCount == 1 && clip.getItemAt(0).text?.toString() == text) { "clipboard_write_failed" }
        check(!sensitive || ClipboardPrivacy.isSensitive(clip.description)) { "clipboard_write_failed" }
        suppressTimestamp = clip.description.timestamp
        return suppressTimestamp
    }
    private fun write(offered: ClipData, sensitive: Boolean): ClipData? = writeSignal.readBack(
        write = { invoke("setPrimaryClip", if (sensitive) ClipboardPrivacy.markSensitive(offered) else offered) },
        read = { invoke("getPrimaryClip") as? ClipData })
    @Synchronized override fun setImage(uri: String): Long = setImage(uri, sensitive = false)
    @Synchronized override fun setSensitiveImage(uri: String): Long = setImage(uri, sensitive = true)
    private fun setImage(uri: String, sensitive: Boolean): Long {
        requireOwner()
        val parsed = android.net.Uri.parse(uri)
        require(ReceivedClipboardProvider.isReceived(parsed) &&
            (parsed.pathSegments.size == 1 || sensitive && parsed.pathSegments.size == 2 && parsed.pathSegments.first() == "ephemeral"))
        local.androidrelay.companion.product.SafeTransferStore.validID(requireNotNull(parsed.lastPathSegment))
        generation.incrementAndGet(); pendingImage.set(null)
        val offered = ClipData(local.androidrelay.companion.RelayIdentity.displayName, arrayOf("image/png"), ClipData.Item(parsed))
        val clip = write(offered, sensitive) ?: return 0
        check(clip.itemCount == 1 && clip.getItemAt(0).uri == parsed) { "clipboard_write_failed" }
        check(!sensitive || ClipboardPrivacy.isSensitive(clip.description)) { "clipboard_write_failed" }
        return clip.description.timestamp
    }
    override fun destroy() {
        requireOwner()
        generation.incrementAndGet(); pendingImage.set(null); imageWorker.shutdownNow()
        runCatching { invoke("removePrimaryClipChangedListener") }
        callback = null
        kotlin.system.exitProcess(0)
    }
}
