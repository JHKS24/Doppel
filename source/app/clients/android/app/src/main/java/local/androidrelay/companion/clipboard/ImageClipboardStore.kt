package local.androidrelay.companion.clipboard

import local.androidrelay.companion.protocolv2.V2Bytes
import android.content.Context
import android.graphics.BitmapFactory
import android.util.AtomicFile
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.UUID

object ImageClipboardStore {
    const val MAX_BYTES = 20 * 1024 * 1024
    private const val MAX_PIXELS = 40_000_000L
    private val openedRoots = HashSet<File>()

    internal class Prepared internal constructor(internal val body: File, internal val value: JSONObject) {
        internal var published = false
    }

    @Synchronized fun offer(context: Context, bytes: ByteArray, source: String, observedAt: Long = System.currentTimeMillis()) {
        val prepared = prepare(context, bytes, source, observedAt)
        try { publish(context, prepared) } finally { discard(prepared) }
    }

    @Synchronized internal fun prepare(context: Context, bytes: ByteArray, source: String,
        observedAt: Long = System.currentTimeMillis()): Prepared {
        val settings = ProductSettings(context)
        check(settings.connected && settings.enabled("clipboard"))
        require(source in setOf("copiedImage", "screenshot", "sharedImage"))
        require(bytes.size in 1..MAX_BYTES)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        require(bounds.outWidth > 0 && bounds.outHeight > 0
            && bounds.outWidth.toLong() * bounds.outHeight <= MAX_PIXELS)
        require(bounds.outMimeType in setOf("image/png", "image/jpeg", "image/webp", "image/gif"))
        val id = UUID.randomUUID().toString()
        val body = File(root(context), id)
        try {
            val value = JSONObject().put("id", id).put("name", "Clipboard image")
                .put("size", bytes.size).put("mime", bounds.outMimeType)
                .put("sha256", hash(bytes)).put("source", source)
                .put("createdAt", local.androidrelay.companion.bridge.ClipboardObservationTime.forPublication(observedAt, System.currentTimeMillis()))
            body.outputStream().use { it.write(bytes); it.fd.sync() }
            return Prepared(body, value)
        } catch (error: Exception) { body.delete(); throw error }
    }

    @Synchronized internal fun publish(context: Context, prepared: Prepared) {
        val settings = ProductSettings(context)
        check(settings.connected && settings.enabled("clipboard"))
        check(!prepared.published && prepared.body.isFile && prepared.body.parentFile == root(context))
        val previous = metadata(context)?.optString("id")
        val revision = local.androidrelay.companion.bridge.ClipboardBridgeStore.revision(context)
        val value = prepared.value
        val atomic = AtomicFile(File(root(context), "latest.json"))
        val output = atomic.startWrite()
        try { output.write(value.toString().toByteArray()); atomic.finishWrite(output) }
        catch (error: Exception) { atomic.failWrite(output); throw error }
        prepared.published = true
        local.androidrelay.companion.bridge.ClipboardBridgeStore.acknowledge(context, revision)
        ClipboardOneTimeOffer.supersede()
        if (previous != null && validID(previous)) {
            val old = File(root(context), previous)
            if (!old.delete() && old.exists()) BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.PUBLISH_FAILED)
        }
        ClipboardPendingExpiry.schedule(context, value.getLong("createdAt"))
        ProductSignals.clipboardImageChanged()
    }

    @Synchronized internal fun discard(prepared: Prepared) {
        if (!prepared.published) prepared.body.delete()
    }

    @Synchronized fun snapshot(context: Context): JSONObject {
        expire(context)
        return JSONObject().put("image", metadata(context) ?: JSONObject.NULL)
    }

    @Synchronized fun read(context: Context, id: String, offset: Long, length: Int): JSONObject {
        require(validID(id))
        expire(context)
        val value = metadata(context) ?: error("unavailable")
        check(value.getString("id") == id) { "changed" }
        require(offset >= 0 && length in 1..32_768 && offset + length <= value.getLong("size"))
        val bytes = RandomAccessFile(File(root(context), id), "r").use {
            it.seek(offset); ByteArray(length).also(it::readFully)
        }
        return JSONObject().put("offset", offset).put("sha256", hash(bytes))
            .put("data", android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP))
    }

    @Synchronized fun acknowledge(context: Context, id: String) {
        require(validID(id))
        if (metadata(context)?.optString("id") != id) return
        deleteMetadata(root(context))
        val body = File(root(context), id)
        check(body.delete() || !body.exists()) { "clipboard_storage_failed" }
        ProductSignals.clipboardImageChanged()
    }

    @Synchronized fun clear(context: Context, createdBefore: Long? = null) {
        if (createdBefore == null) {
            val directory = root(context)
            deleteMetadata(directory)
            directory.listFiles().orEmpty().filter { validID(it.name) && it.isFile }.forEach {
                check(it.delete() || !it.exists()) { "clipboard_storage_failed" }
            }
            ProductSignals.clipboardImageChanged()
            return
        }
        val current = metadata(context) ?: return
        if (current.optLong("createdAt", Long.MAX_VALUE) > createdBefore) return
        current.optString("id").takeIf(::validID)?.let { acknowledge(context, it) }
    }

    @Synchronized fun expire(context: Context, now: Long = System.currentTimeMillis()): Boolean {
        val current = metadata(context) ?: return false
        if (!ClipboardPendingLifetime.expired(current.optLong("createdAt", 0), now)) return false
        acknowledge(context, current.getString("id"))
        return true
    }

    private fun metadata(context: Context): JSONObject? {
        val file = File(root(context), "latest.json")
        if (!file.exists() && !File(file.path + ".bak").exists()) return null
        return JSONObject(AtomicFile(file).readFully().toString(Charsets.UTF_8))
    }
    private fun deleteMetadata(directory: File) {
        val metadata = File(directory, "latest.json")
        AtomicFile(metadata).delete()
        check(!metadata.exists() && !File(metadata.path + ".bak").exists()
            && !File(metadata.path + ".new").exists()) { "clipboard_storage_failed" }
    }
    private fun root(context: Context) = File(context.filesDir, "clipboard-image").apply {
        check((exists() || mkdirs()) && isDirectory) { "clipboard_storage_failed" }
        if (this !in openedRoots) {
            val latest = File(this, "latest.json")
            val kept = if (latest.exists() || File(latest.path + ".bak").exists())
                JSONObject(AtomicFile(latest).readFully().toString(Charsets.UTF_8)).optString("id") else null
            listFiles().orEmpty().filter { validID(it.name) && it.name != kept && it.isFile }.forEach {
                check(it.delete() || !it.exists()) { "clipboard_storage_failed" }
            }
            openedRoots += this
        }
    }
    private fun validID(id: String) = runCatching { UUID.fromString(id).toString() == id }.getOrDefault(false)
    private fun hash(bytes: ByteArray) = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(bytes))
}
