package local.androidrelay.companion

import local.androidrelay.companion.UiText

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.DisplayMetrics
import android.view.WindowManager
import android.widget.Toast
import local.androidrelay.companion.sharing.OutgoingFileStore
import java.io.ByteArrayOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

class ScreenshotCaptureService : Service() {
    private val completed = AtomicBoolean(false)
    private val workerThread = HandlerThread("relay-screenshot")
    private lateinit var worker: Handler
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private val projectionCallback = object : MediaProjection.Callback() {
        override fun onStop() { finishCapture(null) }
    }

    override fun onCreate() {
        super.onCreate()
        workerThread.start()
        worker = Handler(workerThread.looper)
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, UiText.text("스크린샷 공유"), NotificationManager.IMPORTANCE_LOW).apply {
                setShowBadge(false)
            },
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForeground(ID, notification(UiText.text("스크린샷 준비 중")))
        val resultCode = intent?.getIntExtra(EXTRA_RESULT_CODE, ActivityResultMissing) ?: ActivityResultMissing
        val resultData = if (Build.VERSION.SDK_INT >= 33) {
            intent?.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent?.getParcelableExtra(EXTRA_RESULT_DATA)
        }
        if (resultCode == ActivityResultMissing || resultData == null) {
            finishCapture(UiText.text("스크린샷 승인을 확인하지 못했어요."))
            return START_NOT_STICKY
        }
        runCatching {
            val manager = getSystemService(MediaProjectionManager::class.java)
            projection = manager.getMediaProjection(resultCode, resultData).also {
                it.registerCallback(projectionCallback, worker)
            }
            worker.postDelayed({
                runCatching(::startVirtualDisplay)
                    .onFailure { finishCapture(UiText.text("스크린샷 공유를 시작하지 못했어요.")) }
            }, 300)
            worker.postDelayed({ finishCapture(UiText.text("스크린샷을 받지 못했어요.")) }, TIMEOUT_MILLISECONDS)
        }.onFailure { finishCapture(UiText.text("스크린샷 공유를 시작하지 못했어요.")) }
        return START_NOT_STICKY
    }

    private fun startVirtualDisplay() {
        if (completed.get()) return
        val metrics = displayMetrics()
        val width = metrics.widthPixels.coerceAtLeast(1)
        val height = metrics.heightPixels.coerceAtLeast(1)
        val density = metrics.densityDpi.coerceAtLeast(1)
        val imageReader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        reader = imageReader
        imageReader.setOnImageAvailableListener({ source ->
            val image = runCatching { source.acquireLatestImage() }.getOrNull() ?: return@setOnImageAvailableListener
            image.use {
                if (completed.get()) return@use
                runCatching {
                    val plane = it.planes.first()
                    val pixelStride = plane.pixelStride
                    val rowStride = plane.rowStride
                    val paddedWidth = width + (rowStride - pixelStride * width) / pixelStride
                    val padded = Bitmap.createBitmap(paddedWidth, height, Bitmap.Config.ARGB_8888)
                    padded.copyPixelsFromBuffer(plane.buffer)
                    val cropped = Bitmap.createBitmap(padded, 0, 0, width, height)
                    if (cropped !== padded) padded.recycle()
                    val bytes = ByteArrayOutputStream().use { stream ->
                        check(cropped.compress(Bitmap.CompressFormat.PNG, 100, stream))
                        cropped.recycle()
                        stream.toByteArray()
                    }
                    val name = "Screenshot_${SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())}.png"
                    ScreenshotStaging.commit(
                        stage = { OutgoingFileStore(applicationContext).stageBytes(name, "image/png", bytes, "photos"); Unit },
                        clipboardEnabled = { local.androidrelay.companion.product.ProductSettings(applicationContext).enabled("clipboard") },
                        clipboard = { local.androidrelay.companion.clipboard.ImageClipboardStore.offer(applicationContext, bytes, "screenshot"); Unit })
                }.onSuccess { clipboard ->
                    val message = if (clipboard == ScreenshotStaging.Clipboard.FAILED)
                        "스크린샷을 저장했어요. 클립보드 연동은 확인하지 못했어요."
                    else "스크린샷을 Mac이 가져갈 수 있게 대기 목록에 넣었어요."
                    finishCapture(UiText.text(message), success = true)
                }.onFailure {
                    finishCapture(UiText.text("스크린샷을 저장하지 못했어요."))
                }
            }
        }, worker)
        display = projection?.createVirtualDisplay(
            "AndroidRelayScreenshot",
            width,
            height,
            density,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
            imageReader.surface,
            null,
            worker,
        ) ?: error("projection unavailable")
    }

    @Suppress("DEPRECATION")
    private fun displayMetrics(): DisplayMetrics {
        val metrics = DisplayMetrics()
        val manager = getSystemService(WindowManager::class.java)
        if (Build.VERSION.SDK_INT >= 30) {
            val bounds = manager.maximumWindowMetrics.bounds
            metrics.widthPixels = bounds.width()
            metrics.heightPixels = bounds.height()
            metrics.densityDpi = resources.displayMetrics.densityDpi
        } else {
            manager.defaultDisplay.getRealMetrics(metrics)
        }
        return metrics
    }

    private fun finishCapture(message: String?, success: Boolean = false) {
        if (!completed.compareAndSet(false, true)) return
        worker.removeCallbacksAndMessages(null)
        reader?.setOnImageAvailableListener(null, null)
        display?.release()
        display = null
        reader?.close()
        reader = null
        projection?.unregisterCallback(projectionCallback)
        projection?.stop()
        projection = null
        message?.let {
            Handler(mainLooper).post {
                Toast.makeText(applicationContext, it, if (success) Toast.LENGTH_LONG else Toast.LENGTH_SHORT).show()
            }
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun notification(message: String): Notification {
        val content = PendingIntent.getActivity(
            this,
            733,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.product_notification)
            .setContentTitle(local.androidrelay.companion.RelayIdentity.displayName)
            .setContentText(message)
            .setContentIntent(content)
            .setOnlyAlertOnce(true)
            .build()
    }

    override fun onDestroy() {
        finishCapture(null)
        workerThread.quitSafely()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_RESULT_DATA = "resultData"
        private const val CHANNEL = "quick-share.screenshot"
        private const val ID = 4213
        private const val TIMEOUT_MILLISECONDS = 10_000L
        private const val ActivityResultMissing = Int.MIN_VALUE
    }
}
