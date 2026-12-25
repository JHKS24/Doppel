package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText
import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.*
import android.view.Surface
import android.view.WindowManager
import local.androidrelay.companion.R
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals

class CompositedCaptureService : Service() {
    private val lock = Any()
    private val main = Handler(Looper.getMainLooper())
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var attachedSurface: Surface? = null
    private var outputWidth = 0
    private var outputHeight = 0
    private var geometry = intArrayOf(0, 0, 0)
    private var ended = false
    private var consentConsumed = false
    private var displayCreated = false
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) {
            if (displayId == android.view.Display.DEFAULT_DISPLAY) {
                updatePhysicalGeometry(onlyBeforeCapture = Build.VERSION.SDK_INT >= 34)
            }
        }
    }
    @Suppress("DEPRECATION")
    private fun updatePhysicalGeometry(onlyBeforeCapture: Boolean = false) {
        if (synchronized(lock) { ended || onlyBeforeCapture && displayCreated }) return
        val manager = getSystemService(WindowManager::class.java)
        val modern = if (Build.VERSION.SDK_INT >= 30) {
            val bounds = manager.maximumWindowMetrics.bounds
            bounds.width() to bounds.height()
        } else null
        val rotation = getSystemService(DisplayManager::class.java)
            .getDisplay(android.view.Display.DEFAULT_DISPLAY)?.rotation ?: 0
        val physical = CompositedPhysicalGeometry.read(modern, {
            val metrics = android.util.DisplayMetrics()
            manager.defaultDisplay.getRealMetrics(metrics)
            metrics.widthPixels to metrics.heightPixels
        }, rotation)
        val changed = synchronized(lock) {
            if (ended || onlyBeforeCapture && displayCreated || geometry.contentEquals(physical)) false
            else { geometry = physical; true }
        }
        if (changed) CompositedCaptureProvider.geometryChanged(this)
    }
    private val callback = object : MediaProjection.Callback() {
        override fun onStop() { finish() }
        override fun onCapturedContentResize(width: Int, height: Int) {
            if (width in 64..8192 && height in 64..8192) {
                val next = intArrayOf(width, height, 0)
                val changed = synchronized(lock) {
                    if (ended || geometry.contentEquals(next)) false
                    else { geometry = next; true }
                }
                if (changed) CompositedCaptureProvider.geometryChanged(this@CompositedCaptureService)
            }
        }
    }
    private val capture = object : IScreenCaptureService.Stub() {
        override fun geometry(): IntArray {
            if (Build.VERSION.SDK_INT >= 34) updatePhysicalGeometry(onlyBeforeCapture = true)
            return synchronized(lock) {
                check(!ended && projection != null) { "projection_revoked" }; geometry.copyOf()
            }
        }
        override fun start(surface: Surface, width: Int, height: Int) = synchronized(lock) {
            require(width in 64..4096 && height in 64..4096 && surface.isValid) { "invalid" }
            check(!ended && ProductSettings(applicationContext).allows("screen")) { "projection_revoked" }
            val consent = checkNotNull(projection) { "projection_revoked" }
            val existing = display
            val density = resources.configuration.densityDpi.coerceAtLeast(1)
            if (existing == null) {
                check(!displayCreated) { "projection_consent_required" }
                displayCreated = true
                try {
                    display = consent.createVirtualDisplay("AndroidRelayApprovedScreen", width, height, density,
                        DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, surface, null, main)
                        ?: error("projection_unavailable")
                } catch (error: Exception) {
                    main.post { finish() }
                    throw IllegalStateException("capture_source_lost", error)
                }
            } else {
                try {
                    existing.resize(width, height, density)
                    existing.surface = surface
                } catch (error: Exception) {
                    try {
                        existing.resize(outputWidth, outputHeight, density)
                        existing.surface = attachedSurface
                    } catch (restore: Exception) {
                        error.addSuppressed(restore)
                        main.post { finish() }
                        throw IllegalStateException("capture_source_lost", error)
                    }
                    throw error
                }
            }
            attachedSurface = surface; outputWidth = width; outputHeight = height
            Unit
        }
        override fun stop() = synchronized(lock) {
            display?.surface = null
            attachedSurface = null
            Unit
        }
    }
    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, UiText.text("승인된 화면 공유"), NotificationManager.IMPORTANCE_LOW))
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) { finish(); return START_NOT_STICKY }
        val receiver = if (Build.VERSION.SDK_INT >= 33) intent?.getParcelableExtra(PREPARATION_RESULT, ResultReceiver::class.java)
            else @Suppress("DEPRECATION") (intent?.getParcelableExtra(PREPARATION_RESULT) as? ResultReceiver)
        fun report(error: String? = null) {
            runCatching { receiver?.send(if (error == null) PREPARATION_READY else PREPARATION_FAILED,
                Bundle().apply { if (error != null) putString(PREPARATION_ERROR, error) }) }
        }
        if (consentConsumed) { report(if (!ended && projection != null) null else "projection_revoked"); return START_NOT_STICKY }
        val result = intent?.getIntExtra(RESULT, Activity.RESULT_CANCELED) ?: Activity.RESULT_CANCELED
        val data = if (Build.VERSION.SDK_INT >= 33) intent?.getParcelableExtra(DATA, Intent::class.java)
            else @Suppress("DEPRECATION") (intent?.getParcelableExtra(DATA) as? Intent)
        if (Build.VERSION.SDK_INT < 31 || result != Activity.RESULT_OK || data == null || !ProductSettings(this).allows("screen")) {
            report(when {
                Build.VERSION.SDK_INT < 31 -> "unsupported_operation"
                !ProductSettings(this).allows("screen") -> "disabled"
                else -> "projection_consent_required"
            })
            finish(); return START_NOT_STICKY
        }
        consentConsumed = true
        var failure: String? = null
        try {
            startForeground(ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            val value = getSystemService(MediaProjectionManager::class.java).getMediaProjection(result, data)
            value.registerCallback(callback, main)
            synchronized(lock) {
                projection = value
            }
            updatePhysicalGeometry()
            getSystemService(DisplayManager::class.java).registerDisplayListener(displayListener, main)
            check(CompositedCaptureProvider.install(this, capture, value)) { "projection_busy" }
            val generation = ScreenSharingRevocation.register(this) { main.post { finish() }; Unit }
            check(ScreenSharingRevocation.current(generation) && ProductSettings(this).allows("screen")) { "projection_revoked" }
            ProductSignals.changed()
        } catch (error: Exception) {
            failure = error.message?.takeIf { it == "projection_busy" || it == "projection_revoked" } ?: "capture_start_failed"
            finish()
        }
        report(failure)
        return START_NOT_STICKY
    }
    private fun finish() {
        val old = synchronized(lock) {
            if (ended) return
            ended = true
            runCatching { display?.release() }; display = null; attachedSurface = null
            projection.also { projection = null }
        }
        ScreenSharingRevocation.remove(this)
        getSystemService(DisplayManager::class.java).unregisterDisplayListener(displayListener)
        CompositedCaptureProvider.revoke(this)
        ProductSignals.changed()
        runCatching { old?.unregisterCallback(callback) }
        runCatching { old?.stop() }
        stopForeground(STOP_FOREGROUND_REMOVE); stopSelf()
    }
    private fun notification(): Notification {
        val stop = PendingIntent.getService(this, ID, Intent(this, CompositedCaptureService::class.java).setAction(STOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.product_notification)
            .setContentTitle(getString(R.string.composited_capture_title, local.androidrelay.companion.RelayIdentity.displayName))
            .setContentText(UiText.text("Mac 연결을 기다리거나 화면을 보내는 중이에요. 원격 조작은 지원하지 않아요."))
            .setOngoing(true).addAction(Notification.Action.Builder(null, UiText.text("공유 중지"), stop).build()).build()
    }
    override fun onDestroy() { finish(); super.onDestroy() }
    override fun onBind(intent: Intent?): IBinder? = null
    companion object {
        const val RESULT = "resultCode"; const val DATA = "resultData"
        const val PREPARATION_RESULT = "preparationResult"
        const val PREPARATION_READY = 1; const val PREPARATION_FAILED = 0
        const val PREPARATION_ERROR = "error"
        const val STOP = "local.androidrelay.companion.STOP_COMPOSITED_CAPTURE"
        private const val CHANNEL = "screen.approved-compositor"
        private const val ID = 4212
    }
}
