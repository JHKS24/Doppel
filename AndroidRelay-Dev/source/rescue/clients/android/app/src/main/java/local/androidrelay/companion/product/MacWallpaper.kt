package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import java.io.File
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.onSubscription
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.androidrelay.companion.protocolv2.V2Bytes
import local.androidrelay.companion.relay.RelayConfigurationStore

internal object MacWallpaper {
    const val ACTION = "macWallpaper"
    private const val MAX_BYTES = 60_000
    private val revision = MutableStateFlow(0L)
    private val openings = AtomicLong()
    private var cached: Pair<File, String>? = null
    val changes = revision.onSubscription {
        openings.incrementAndGet()
        ProductSignals.changed()
    }

    fun current(context: Context): File? = RelayConfigurationStore.primaryPairingID(context)?.let {
        file(context, it).takeIf(File::isFile)
    }

    fun observe(context: Context, changed: (Bitmap?) -> Unit): () -> Unit {
        val app = context.applicationContext
        val job = CoroutineScope(Dispatchers.Main.immediate).launch {
            changes.collectLatest { version ->
                val image = withContext(Dispatchers.IO) {
                    runCatching { current(app)?.let { decode(it.readBytes()) } }.getOrNull()
                }
                if (version == revision.value) changed(image)
            }
        }
        return { job.cancel() }
    }

    internal fun requestRevision() = if (revision.subscriptionCount.value > 0) openings.get() else 0L

    internal fun targetChanged() = revision.update { it + 1 }

    private fun file(context: Context, pairingID: String) =
        File(context.noBackupFilesDir, "mac-wallpaper-${digest(pairingID.toByteArray())}.jpg")

    private fun digest(bytes: ByteArray) = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    private fun decode(bytes: ByteArray): Bitmap {
        require(bytes.size in 4 until MAX_BYTES) { "size" }
        return ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
            require(info.mimeType == "image/jpeg" && info.size.width in 1..640 && info.size.height in 1..1600) { "corrupt" }
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        }
    }

    @Synchronized internal fun hash(context: Context, pairingID: String): String {
        val target = file(context, pairingID)
        cached?.takeIf { it.first == target }?.let { return it.second }
        val value = runCatching {
            if (target.length() in 1L until MAX_BYTES.toLong()) digest(target.readBytes()) else ""
        }.getOrDefault("")
        cached = target to value
        return value
    }

    internal fun validate(bytes: ByteArray) = decode(bytes).recycle()

    internal fun receive(context: Context, pairingID: String, parameters: Map<String, Any?>,
        validate: (ByteArray) -> Unit, commit: (() -> Unit) -> Boolean) {
        if ("clear" in parameters) {
            require(parameters == mapOf("clear" to "true")) { "invalid" }
            check(commit {
                check(forget(context, pairingID)) { "unavailable" }
                targetChanged()
            }) { "permission" }
            return
        }
        val encoded = parameters["jpeg"] as? String ?: error("invalid")
        require(encoded.length <= MAX_BYTES * 4 / 3) { "size" }
        val bytes = Base64.getDecoder().decode(encoded)
        require(bytes.size in 4 until MAX_BYTES) { "size" }
        val hash = digest(bytes)
        require(hash == parameters["sha256"] && bytes[0] == 0xff.toByte() && bytes[1] == 0xd8.toByte() &&
            bytes[bytes.lastIndex - 1] == 0xff.toByte() && bytes.last() == 0xd9.toByte()) { "corrupt" }
        validate(bytes)
        check(commit { store(context, pairingID, bytes, hash) }) { "permission" }
    }

    @Synchronized private fun store(context: Context, pairingID: String, bytes: ByteArray, sha256: String) {
        val target = file(context, pairingID)
        if (target.isFile && hash(context, pairingID) == sha256) return
        try {
            TransferDisk.atomic(target, bytes)
        } finally {
            File(target.path + ".tmp").delete()
        }
        cached = target to sha256
        revision.update { it + 1 }
    }

    @Synchronized internal fun forget(context: Context, pairingID: String): Boolean {
        val target = file(context, pairingID)
        cached = null
        File(target.path + ".tmp").delete()
        return target.delete() || !target.exists()
    }
}
