package local.androidrelay.companion.clipboard

import local.androidrelay.companion.UiText

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.sharing.SharedClipboardStore

internal fun affectsClipboardCapture(key: String?) = when (key) {
    "clipboard", "connectionEnabled", "pausedUntil", "offUntil" -> true
    else -> false
}

object BackgroundClipboard {
    private val handler = Handler(Looper.getMainLooper())
    private var app: Context? = null
    val isActive: Boolean get() = NativeClipboardBridge.isActive
    private val reconcileQueued = java.util.concurrent.atomic.AtomicBoolean()
    private data class PendingImage(val descriptor: ParcelFileDescriptor, val generation: Long, val ticket: ClipboardOfferOrder.Ticket)
    private val eventGeneration = java.util.concurrent.atomic.AtomicLong()
    private val pendingImage = java.util.concurrent.atomic.AtomicReference<PendingImage?>()
    private val activeImage = java.util.concurrent.atomic.AtomicReference<ParcelFileDescriptor?>()
    private val imageRunning = java.util.concurrent.atomic.AtomicBoolean()
    private val imageWorker = java.util.concurrent.Executors.newSingleThreadExecutor()
    private var lastDeliveredTimestamp = 0L
    internal val health = ClipboardCaptureHealth()
    private fun cancelImageReads() {
        pendingImage.getAndSet(null)?.descriptor?.let { runCatching { it.close() } }
        activeImage.getAndSet(null)?.let { runCatching { it.close() } }
    }
    @Volatile private var retryQueued = false
    @Volatile private var retryUsed = false
    private fun fail(state: ClipboardCaptureHealth.State) {
        health.failed(state)
        ProductSignals.changed()
        handler.post {
            if (!allowed() || retryQueued || retryUsed) return@post
            retryUsed = true; retryQueued = true
            handler.postDelayed({
                retryQueued = false
                if (allowed()) NativeClipboardBridge.captureAfter(lastDeliveredTimestamp)
            }, 1_000)
        }
    }
    fun catchUp(service: IClipboardService) {
        val context = app ?: return
        val prefs = context.getSharedPreferences("clipboard_capture", Context.MODE_PRIVATE)
        val cutoff = prefs.getLong("lastDelivered", 0).takeIf { it > 0 } ?: System.currentTimeMillis().also {
            prefs.edit().putLong("lastDelivered", it).apply()
        }
        lastDeliveredTimestamp = cutoff
        val now = System.currentTimeMillis()
        val adjusted = if (cutoff > now) now - 120_000 else maxOf(cutoff, now - 120_000)
        runCatching { service.captureAfter(adjusted) }.onFailure { fail(ClipboardCaptureHealth.State.CAPTURE_FAILED) }
    }
    private fun observed(timestamp: Long) {
        lastDeliveredTimestamp = timestamp
        app?.getSharedPreferences("clipboard_capture", Context.MODE_PRIVATE)?.edit()?.putLong("lastDelivered", timestamp)?.apply()
        retryUsed = false
    }
    private fun sensitive(timestamp: Long) {
        observed(timestamp)
        health.failed(ClipboardCaptureHealth.State.SENSITIVE)
        ProductSignals.changed()
    }
    private fun delivered(timestamp: Long) {
        observed(timestamp)
        health.succeeded(ProductSignals.revision(), System.currentTimeMillis())
        ProductSignals.changed()
    }
    internal val callback = object : IClipboardCallback.Stub() {
        override fun onChanged(text: String, timestamp: Long) {
            val ticket = clipboardOfferOrder.observe(timestamp) ?: return
            eventGeneration.incrementAndGet()
            cancelImageReads()
            val context = app ?: return
            if (local.androidrelay.companion.bridge.ClipboardBridgeStore.isMacOrigin(context, text, timestamp)) {
                delivered(timestamp); return
            }
            val settings = ProductSettings(context)
            if (settings.connected && settings.enabled("clipboard")) {
                imageWorker.execute {
                    runCatching {
                        if (allowed()) clipboardOfferOrder.publish(ticket) {
                            ClipboardPrivacy.requireAutomaticText(text,true)
                            SharedClipboardStore.offer(context, text, timestamp); delivered(timestamp)
                        }
                    }.onFailure {
                        if (it is ClipboardCaptureRejected) sensitive(timestamp)
                        else fail(ClipboardCaptureHealth.State.PUBLISH_FAILED)
                    }
                }
            }
        }
        override fun onHealth(state: String, timestamp: Long) {
            when (state) {
                "sensitive" -> {
                    clipboardOfferOrder.observe(timestamp)
                    eventGeneration.incrementAndGet()
                    cancelImageReads()
                    sensitive(timestamp)
                }
                "image_failed" -> fail(ClipboardCaptureHealth.State.IMAGE_FAILED)
                else -> fail(ClipboardCaptureHealth.State.CAPTURE_FAILED)
            }
        }
        override fun onImage(image: ParcelFileDescriptor, timestamp: Long) {
            val ticket = clipboardOfferOrder.observe(timestamp)
            if (ticket == null) { image.close(); return }
            val generation = eventGeneration.incrementAndGet()
            activeImage.getAndSet(null)?.let { runCatching { it.close() } }
            pendingImage.getAndSet(PendingImage(image, generation, ticket))?.descriptor?.close()
            drainImages()
        }
    }
    private fun drainImages() {
        if (!imageRunning.compareAndSet(false, true)) return
        imageWorker.execute {
            try {
                while (true) {
                    val pending = pendingImage.getAndSet(null) ?: break
                    activeImage.set(pending.descriptor)
                    runCatching {
                        ParcelFileDescriptor.AutoCloseInputStream(pending.descriptor).use { input ->
                            if (pending.generation != eventGeneration.get() || !allowed()) return@use
                            val bytes = BoundedImageBytes.read(input)
                            val context = app ?: return@use
                            if (pending.generation == eventGeneration.get() && allowed()) {
                                clipboardOfferOrder.publish(pending.ticket) {
                                    ImageClipboardStore.offer(context, bytes, "copiedImage", pending.ticket.timestamp)
                                    delivered(pending.ticket.timestamp)
                                }
                            }
                        }
                    }.onFailure {
                        if (pending.generation == eventGeneration.get() && allowed()) {
                            fail(ClipboardCaptureHealth.State.IMAGE_FAILED)
                            val site = it.stackTrace.firstOrNull()?.let { frame -> "${frame.className}.${frame.methodName}:${frame.lineNumber}" }.orEmpty()
                            android.util.Log.w("RelayClipboard", "imageReceiveFailed:${it.javaClass.simpleName}:$site")
                        }
                    }
                    activeImage.compareAndSet(pending.descriptor, null)
                }
            } finally {
                imageRunning.set(false)
                if (pendingImage.get() != null) drainImages()
            }
        }
    }
    fun initialize(context: Context) {
        if (app != null) return
        app = context.applicationContext
        ClipboardPendingExpiry.recover(context)
        local.androidrelay.companion.adb.OnDeviceAdb.initialize(context)
        ProductSettings(context).prefs.registerOnSharedPreferenceChangeListener(preferencesListener)
        reconcile()
    }
    private val preferencesListener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (affectsClipboardCapture(key)) reconcile()
    }
    private fun allowed(): Boolean = app?.let { ProductSettings(it).run { connected && enabled("clipboard") } } == true
    fun reconcile() {
        if (!reconcileQueued.compareAndSet(false, true)) return
        handler.post {
            reconcileQueued.set(false)
            val context = app ?: return@post
            if (!allowed()) {
                eventGeneration.incrementAndGet()
                cancelImageReads()
                health.failed(ClipboardCaptureHealth.State.DISABLED)
                imageWorker.execute { runCatching { SharedClipboardStore.clear(context) }
                    .onFailure { fail(ClipboardCaptureHealth.State.PUBLISH_FAILED) } }
                if (!ProductSettings(context).connected) local.androidrelay.companion.adb.OnDeviceAdb.cancel()
                NativeClipboardBridge.stop()
                context.getSharedPreferences("clipboard_capture", Context.MODE_PRIVATE).edit().remove("lastDelivered").apply()
            } else {
                health.recovering()
                local.androidrelay.companion.adb.OnDeviceAdb.recover(context)
            }
        }
    }
    fun request(activity: Activity) {
        initialize(activity)
        activity.startActivity(android.content.Intent(activity, local.androidrelay.companion.adb.OnDeviceAdbActivity::class.java))
    }
    fun write(text: String): Long? = NativeClipboardBridge.write(text)
    fun writeImage(uri: String): Long? = NativeClipboardBridge.writeImage(uri)
    fun status(): String = UiText.text(app?.let { local.androidrelay.companion.adb.OnDeviceAdb.statusText(it) }
        ?: "폰 자체 감지 설정")
    fun diagnostics(): org.json.JSONObject = org.json.JSONObject()
        .put("nativeSupported", android.os.Build.VERSION.SDK_INT >= 31).put("native", isActive)
        .put("phoneOwnedStartSupported", android.os.Build.VERSION.SDK_INT >= 31)
        .put("active", isActive && !health.failed).put("binding", local.androidrelay.companion.adb.OnDeviceAdb.isBusy)
        .put("failed", health.failed || local.androidrelay.companion.adb.OnDeviceAdb.failure.isNotEmpty())
        .put("captureState", health.state.name.lowercase())
        .put("lastSuccessRevision", health.lastSuccessRevision)
        .put("lastSuccessAtMilliseconds", health.lastSuccessAt)
        .put("server", isActive).put("authorized", isActive)
        .put("owner", if (NativeClipboardBridge.locallyOwned) "phone" else if (isActive) "mac" else "none")
        .put("standalonePaired", app?.let(local.androidrelay.companion.adb.OnDeviceAdb::isPaired) == true)
        .put("standaloneState", local.androidrelay.companion.adb.OnDeviceAdb.phase)
}
