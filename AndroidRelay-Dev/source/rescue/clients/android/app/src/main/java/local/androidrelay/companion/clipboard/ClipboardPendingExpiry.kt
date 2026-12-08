package local.androidrelay.companion.clipboard

import android.content.Context
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.product.ProductSignals
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

internal object ClipboardPendingExpiry {
    private val worker = Executors.newSingleThreadScheduledExecutor()
    private var task: ScheduledFuture<*>? = null
    fun recover(context: Context) {
        val app = context.applicationContext
        worker.execute {
            try {
                val textExpired = ClipboardBridgeStore.expire(app)
                val imageExpired = ImageClipboardStore.expire(app)
                val uploadsExpired = IncomingClipboardImage.expireOwnedUploads(app)
                if (textExpired || imageExpired || uploadsExpired > 0) ProductSignals.changed()
                val text = ClipboardBridgeStore.snapshot(app)
                val image = ImageClipboardStore.snapshot(app).optJSONObject("image")
                val observedAt = listOfNotNull(
                    text.optLong("updatedAtEpochMilliseconds").takeIf { text.optBoolean("available") },
                    image?.optLong("createdAt")
                ).minOrNull()
                if (observedAt != null) schedule(app, observedAt)
            } catch (_: Exception) {
                BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
                ProductSignals.changed()
            }
        }
    }
    @Synchronized fun schedule(context: Context, observedAt: Long = System.currentTimeMillis()) {
        task?.cancel(false)
        val app = context.applicationContext
        val delay = (ClipboardPendingLifetime.MILLISECONDS - (System.currentTimeMillis() - observedAt)).coerceIn(0, ClipboardPendingLifetime.MILLISECONDS)
        task = worker.schedule({
            try {
                val text = ClipboardBridgeStore.expire(app)
                val image = ImageClipboardStore.expire(app)
                if (text || image) ProductSignals.changed()
            } catch (_: Exception) {
                BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
                ProductSignals.changed()
            }
        }, delay, TimeUnit.MILLISECONDS)
    }
    @Synchronized fun cancel() { task?.cancel(false); task = null }
}
