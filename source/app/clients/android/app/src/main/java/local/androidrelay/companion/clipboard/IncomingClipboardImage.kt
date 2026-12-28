package local.androidrelay.companion.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.product.*
import org.json.JSONObject
import java.io.File

object IncomingClipboardImage {
    private val upload = ClipboardImageUpload()
    private var active: String? = null
    private var ticket: ClipboardOfferOrder.Ticket? = null
    private var startedAt = 0L
    private val deadlines = java.util.concurrent.Executors.newSingleThreadScheduledExecutor()
    private var deadline: java.util.concurrent.ScheduledFuture<*>? = null
    private fun root(context: Context) = File(context.cacheDir, "clipboard-image-upload")

    private fun reclaim(context: Context, currentID: String?, currentKnown: Boolean) {
        ReceivedClipboardFiles.reclaimExpired(File(context.filesDir, "clipboard-received"), currentID, currentKnown = currentKnown) { expiredID ->
            context.revokeUriPermission(ReceivedClipboardProvider.uri(expiredID), Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }

    @Synchronized fun begin(context: Context, p: JSONObject): JSONObject {
        check(ProductSettings(context).run { connected && enabled("clipboard") }) { "disabled" }
        val id = p.getString("id")
        val size = p.getString("size").toLong()
        require(size in 1..ImageClipboardStore.MAX_BYTES && p.getString("mime") == "image/png")
        val manifest = FileManifest(id, "Clipboard image.png", size, p.getString("sha256"), "image/png")
        SafeTransferStore.validate(manifest)
        if (active != id) {
            val clip = runCatching { context.getSystemService(ClipboardManager::class.java).primaryClip }.getOrNull()
            val currentID = if (clip == null) ClipboardBridgeStore.lastReceivedImage(context)
                else clip.takeIf { it.itemCount == 1 }?.getItemAt(0)?.uri?.takeIf { ReceivedClipboardProvider.isReceived(it) }?.lastPathSegment
            val received = File(context.filesDir, "clipboard-received")
            if (!File(received, "$id.png").exists()) reclaim(context, currentID, clip?.itemCount == 1)
            ReceivedClipboardFiles.requireCapacity(received, id, size)
            val observedAt = p.optString("observedAtMilliseconds").toLongOrNull()?.also {
                require(it > 0 && it <= System.currentTimeMillis() + 5_000)
                check(!ClipboardPendingLifetime.expired(it, System.currentTimeMillis())) { "expired" }
            }
            val next = if (observedAt != null) checkNotNull(clipboardOfferOrder.observe(observedAt)) { "stale_action" }
                else clipboardOfferOrder.checkpoint()
            cancel(context)
            ticket = next
            active = id
            startedAt = android.os.SystemClock.elapsedRealtime()
            val app = context.applicationContext
            deadline = deadlines.schedule({
                runCatching { cancel(app, id) }.onFailure {
                    BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
                    ProductSignals.changed()
                }
            }, ClipboardPendingLifetime.MILLISECONDS, java.util.concurrent.TimeUnit.MILLISECONDS)
        }
        return ProductRuntime.json(upload.begin(manifest))
    }
    @Synchronized fun append(context: Context, p: JSONObject): JSONObject {
        check(ProductSettings(context).run { connected && enabled("clipboard") }) { "disabled" }
        expire(context)
        check(active == p.getString("id")) { "expired" }
        return ProductRuntime.json(upload.append(p.getString("id"), p.getString("offset").toLong(),
            android.util.Base64.decode(p.getString("data"), android.util.Base64.NO_WRAP), p.getString("sha256")))
    }
    @Synchronized fun finish(context: Context, id: String): JSONObject {
        check(ProductSettings(context).run { connected && enabled("clipboard") }) { "disabled" }
        expire(context)
        check(active == id) { "expired" }
        val receipt = upload.finish(id) { bytes ->
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            require(bounds.outMimeType == "image/png" && bounds.outWidth > 0 && bounds.outHeight > 0
                && bounds.outWidth.toLong() * bounds.outHeight <= 40_000_000)
            val root = File(context.filesDir, "clipboard-received").apply { mkdirs() }
            val reused = File(root, "$id.png").exists()
            val destination = ReceivedClipboardFiles.write(root, id, bytes)
            val uri = ReceivedClipboardProvider.uri(id)
            val publication = ClipboardPublicationState()
            try {
                check(clipboardOfferOrder.publish(checkNotNull(ticket)) {
                    context.grantUriPermission("com.android.shell", uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    var timestamp = BackgroundClipboard.writeImage(uri.toString())
                    if (timestamp == null) {
                        val clipboard = context.getSystemService(ClipboardManager::class.java)
                        clipboard.setPrimaryClip(
                            ClipData(local.androidrelay.companion.RelayIdentity.displayName, arrayOf("image/png"), ClipData.Item(uri)))
                        publication.dispatched = true
                        val clip = clipboard.primaryClip
                        check(clip?.itemCount == 1 && clip.getItemAt(0).uri == uri) { "clipboard_write_unverified" }
                        timestamp = clip.description.timestamp
                    }
                    publication.dispatched = true
                    check(ClipboardBridgeStore.recordImageFromMac(context, timestamp, id)) { "clipboard_write_unverified" }
                    ClipboardOneTimeOffer.supersede()
                    runCatching { ImageClipboardStore.clear(context, createdBefore = Long.MAX_VALUE) }.onFailure {
                        BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
                    }
                }) { "stale_action" }
            } catch (error: Exception) {
                if (!reused && publication.mayDelete) {
                    context.revokeUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    destination.delete()
                }
                throw error
            }
            runCatching { reclaim(context, id, true) }.onFailure {
                BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
            }
            ProductSignals.changed()
        }
        return ProductRuntime.json(receipt).put("clipboardOutcome", "applied")
    }
    @Synchronized fun cancel(context: Context, id: String? = null) {
        if (id != null && active != id) return
        active?.let {
            ClipboardOwnedUploadCleanup.clear(root(context), it)
        }
        deadline?.cancel(false); deadline = null
        upload.clear()
        active = null; ticket = null
    }
    @Synchronized fun clear(context: Context) {
        cancel(context)
        ClipboardOwnedUploadCleanup.clear(root(context))
    }
    @Synchronized fun expireOwnedUploads(context: Context) = ClipboardOwnedUploadCleanup.expire(root(context))
    private fun expire(context: Context) {
        if (active != null && android.os.SystemClock.elapsedRealtime() - startedAt >= ClipboardPendingLifetime.MILLISECONDS) {
            cancel(context)
            error("expired")
        }
    }
}
