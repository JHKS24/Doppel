package local.androidrelay.companion.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.SystemClock
import local.androidrelay.companion.product.*
import local.androidrelay.companion.sharing.SharedClipboardStore
import org.json.JSONObject
import java.io.OutputStream
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

internal object SensitiveClipboardImage {
    private val publicationLock = Any()
    private var upload: MemoryClipboardImageUpload? = null
    private var ticket: ClipboardOfferOrder.Ticket? = null
    private var beganAt = 0L
    private var publishedID: String? = null
    private var published: ByteArray? = null
    private var publishedAt = 0L
    private var publicationApplied = false
    private var writers = 0
    private val deadlines = Executors.newSingleThreadScheduledExecutor()
    private var uploadDeadline: ScheduledFuture<*>? = null
    private var publicationDeadline: ScheduledFuture<*>? = null

    private fun allowed(context: Context) { check(ProductSettings(context).run { connected && enabled("clipboard") }) { "disabled" } }
    @Synchronized fun contains(id: String) = upload?.manifest?.id == id || synchronized(publicationLock) { publishedID == id }
    @Synchronized fun begin(context: Context, p: JSONObject): JSONObject {
        allowed(context)
        val manifest = FileManifest(p.getString("id"), "Clipboard image.png", p.getString("size").toLong(), p.getString("sha256"), p.getString("mime"))
        if (upload?.manifest == manifest) return receipt(manifest.id, upload!!.offset, "receiving")
        val observed = p.optString("observedAtMilliseconds").toLongOrNull()
        if (observed != null) check(!ClipboardPendingLifetime.expired(observed, System.currentTimeMillis())) { "expired" }
        val next = if (observed != null) checkNotNull(clipboardOfferOrder.observe(observed)) { "expired" } else clipboardOfferOrder.checkpoint()
        val candidate = MemoryClipboardImageUpload(manifest)
        upload?.discard(); uploadDeadline?.cancel(false)
        upload = candidate; ticket = next; beganAt = SystemClock.elapsedRealtime()
        val app = context.applicationContext
        uploadDeadline = deadlines.schedule({ cancel(app, manifest.id) }, ClipboardPendingLifetime.MILLISECONDS, TimeUnit.MILLISECONDS)
        return receipt(manifest.id, 0, "receiving")
    }
    @Synchronized fun append(context: Context, p: JSONObject): JSONObject {
        allowed(context); checkLive(context)
        val current = checkNotNull(upload?.takeIf { it.manifest.id == p.getString("id") }) { "expired" }
        val chunk = android.util.Base64.decode(p.getString("data"), android.util.Base64.NO_WRAP)
        try { current.append(p.getString("offset").toLong(), chunk, p.getString("sha256")) }
        finally { chunk.fill(0) }
        return receipt(current.manifest.id, current.offset, "receiving")
    }
    @Synchronized fun finish(context: Context, id: String): JSONObject {
        allowed(context)
        synchronized(publicationLock) {
            if (publishedID != null && SystemClock.elapsedRealtime() - publishedAt >= ClipboardPendingLifetime.MILLISECONDS) retirePublication(context)
            if (publishedID == id) {
                check(publicationApplied) { "clipboard_write_failed" }
                return receipt(id, checkNotNull(published).size, "complete")
            }
        }
        checkLive(context)
        val current = checkNotNull(upload?.takeIf { it.manifest.id == id }) { "expired" }
        val body = current.takeCompleted()
        val uri = ReceivedClipboardProvider.ephemeralURI(id)
        val publication = ClipboardPublicationState()
        try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(body, 0, body.size, bounds)
            require(bounds.outMimeType == "image/png" && bounds.outWidth > 0 && bounds.outHeight > 0
                && bounds.outWidth.toLong() * bounds.outHeight <= 40_000_000) { "corrupt" }
            check(clipboardOfferOrder.publish(checkNotNull(ticket)) {
                allowed(context)
                synchronized(publicationLock) {
                    retirePublication(context)
                    published = body; publishedID = id; publishedAt = SystemClock.elapsedRealtime()
                    val app = context.applicationContext
                    publicationDeadline = deadlines.schedule({ synchronized(publicationLock) {
                        if (publishedID == id) retirePublication(app)
                    } }, ClipboardPendingLifetime.MILLISECONDS, TimeUnit.MILLISECONDS)
                }
                context.grantUriPermission("com.android.shell", uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                if (NativeClipboardBridge.writeSensitiveImage(uri.toString()) == null) {
                    val clipboard = context.getSystemService(ClipboardManager::class.java)
                    clipboard.setPrimaryClip(ClipboardPrivacy.markSensitive(ClipData(local.androidrelay.companion.RelayIdentity.displayName, arrayOf("image/png"), ClipData.Item(uri))))
                    publication.dispatched = true
                    val clip = clipboard.primaryClip
                    check(clip?.itemCount == 1 && clip.getItemAt(0).uri == uri && ClipboardPrivacy.isSensitive(clip.description)) { "clipboard_write_failed" }
                }
                publication.dispatched = true
                synchronized(publicationLock) { publicationApplied = true }
                ClipboardOneTimeOffer.supersede()
                try { SharedClipboardStore.clearOffers(context) }
                catch (_: Exception) {
                    BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
                    ProductSignals.changed()
                }
            }) { "expired" }
            synchronized(publicationLock) {
                check(publishedID == id && published === body) { "expired" }
            }
            upload = null; ticket = null; uploadDeadline?.cancel(false); uploadDeadline = null
            ProductSignals.changed()
            return receipt(id, body.size, "complete")
        } catch (error: Exception) {
            upload = null; ticket = null
            uploadDeadline?.cancel(false); uploadDeadline = null
            if (publication.mayDelete) synchronized(publicationLock) {
                body.fill(0)
                if (publishedID == id) retirePublication(context)
                else context.revokeUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            throw error
        }
    }
    @Synchronized fun cancel(context: Context, id: String) {
        if (upload?.manifest?.id == id) {
            upload?.discard(); upload = null; ticket = null; uploadDeadline?.cancel(false); uploadDeadline = null
        }
        synchronized(publicationLock) { if (publishedID == id) retirePublication(context) }
    }
    @Synchronized fun clear(context: Context) {
        upload?.discard(); upload = null; ticket = null; uploadDeadline?.cancel(false); uploadDeadline = null
        retirePublication(context)
    }
    fun size(context: Context, id: String): Int = synchronized(publicationLock) {
        if (SystemClock.elapsedRealtime() - publishedAt >= ClipboardPendingLifetime.MILLISECONDS) retirePublication(context)
        check(publishedID == id) { "expired" }
        checkNotNull(published).size
    }
    fun writeTo(context: Context, id: String, output: OutputStream) {
        synchronized(publicationLock) { check(writers < 2) { "busy" }; size(context, id); writers += 1 }
        try {
            var offset = 0
            while (true) {
                val chunk = synchronized(publicationLock) {
                    val count = size(context, id)
                    if (offset == count) null else checkNotNull(published).copyOfRange(offset, minOf(count, offset + 32_768))
                } ?: break
                try { output.write(chunk); offset += chunk.size } finally { chunk.fill(0) }
            }
        } finally { synchronized(publicationLock) { writers -= 1 } }
    }
    private fun checkLive(context: Context) {
        if (SystemClock.elapsedRealtime() - beganAt >= ClipboardPendingLifetime.MILLISECONDS) {
            upload?.manifest?.id?.let { cancel(context, it) }
            error("expired")
        }
    }
    private fun retirePublication(context: Context) = synchronized(publicationLock) {
        val id = publishedID
        published?.fill(0); published = null; publishedID = null
        publicationApplied = false
        publicationDeadline?.cancel(false); publicationDeadline = null
        if (id != null) context.revokeUriPermission(ReceivedClipboardProvider.ephemeralURI(id), Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    private fun receipt(id: String, offset: Int, state: String) = ProductRuntime.json(FileAck(id, offset.toLong(), state)).apply {
        if (state == "complete") put("clipboardOutcome", "applied")
    }
}
