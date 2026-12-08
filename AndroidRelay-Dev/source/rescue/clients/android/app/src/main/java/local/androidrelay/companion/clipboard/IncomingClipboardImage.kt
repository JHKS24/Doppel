package local.androidrelay.companion.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import local.androidrelay.companion.product.*
import local.androidrelay.companion.sharing.SharedClipboardStore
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

    @Synchronized fun begin(context: Context, p: JSONObject): JSONObject {
        check(ProductSettings(context).run { connected && enabled("clipboard") }) { "disabled" }
        val id = p.getString("id")
        val size = p.getString("size").toLong()
        require(size in 1..ImageClipboardStore.MAX_BYTES && p.getString("mime") == "image/png")
        val manifest = FileManifest(id, "Clipboard image.png", size, p.getString("sha256"), "image/png")
        SafeTransferStore.validate(manifest)
        if (active != id) {
            val currentURI = runCatching {
                context.getSystemService(ClipboardManager::class.java).primaryClip
                    ?.takeIf { it.itemCount == 1 }?.getItemAt(0)?.uri
            }.getOrNull()
            val currentID = currentURI?.takeIf { ReceivedClipboardProvider.isReceived(it) }?.lastPathSegment
            ReceivedClipboardFiles.reclaimExpired(File(context.filesDir, "clipboard-received"), currentID) { expiredID ->
                context.revokeUriPermission(ReceivedClipboardProvider.uri(expiredID), Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            ReceivedClipboardFiles.requireCapacity(File(context.filesDir, "clipboard-received"), size)
            val observedAt = p.optString("observedAtMilliseconds").toLongOrNull()?.also {
                require(it > 0 && it <= System.currentTimeMillis() + 5_000)
                check(!ClipboardPendingLifetime.expired(it, System.currentTimeMillis())) { "expired" }
            }
            val next = if (observedAt != null) checkNotNull(clipboardOfferOrder.observe(observedAt)) { "expired" }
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
                    check(local.androidrelay.companion.bridge.ClipboardBridgeStore.recordImageFromMac(context, timestamp)) { "clipboard_write_unverified" }
                    ClipboardOneTimeOffer.supersede()
                }) { "expired" }
            } catch (error: Exception) {
                if (publication.mayDelete) {
                    context.revokeUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    destination.delete()
                }
                throw error
            }
            runCatching {
                ImageClipboardStore.clear(context)
                SharedClipboardStore.clearOffers(context)
            }.onFailure {
                BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
            }
            root.listFiles().orEmpty().filter { it.name != destination.name }.sortedByDescending { it.lastModified() }
                .drop(3).forEach { old ->
                    runCatching { context.revokeUriPermission(ReceivedClipboardProvider.uri(old.nameWithoutExtension), Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                    old.delete()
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
