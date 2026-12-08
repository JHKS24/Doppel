package local.androidrelay.companion.clipboard

import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.SafeTransferStore
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

internal enum class ClipboardOneTimeState { IDLE, OFFERED, APPLIED, SUPERSEDED, EXPIRED, ACCEPTED_UNCONFIRMED, CANCELLED }

internal object ClipboardOneTimeOffer {
    private val oneTimeImageName: String get() = local.androidrelay.companion.UiText.text("한 번만 보내는 클립보드 이미지")
    private var body: ByteArray? = null
    private var owner: String? = null
    private var mime: String? = null
    private var id: String? = null
    private var revision = 0L
    private var createdAt = 0L
    private var deadline: ScheduledFuture<*>? = null
    private val deadlines = Executors.newSingleThreadScheduledExecutor()
    @Volatile var state = ClipboardOneTimeState.IDLE
        private set
    @Synchronized fun offer(bytes: ByteArray, imageMime: String?, target: String) {
        require(bytes.size in 1..(if (imageMime == null) 65_536 else ImageClipboardStore.MAX_BYTES))
        require(target.isNotEmpty())
        erase(ClipboardOneTimeState.CANCELLED)
        body = bytes; mime = imageMime; id = UUID.randomUUID().toString(); owner = target
        createdAt = System.currentTimeMillis(); revision = maxOf(ProductSignals.revision() + 1, revision + 1)
        state = ClipboardOneTimeState.OFFERED
        val offeredID = id
        deadline = deadlines.schedule({
            val expired = synchronized(this) {
                if (id == offeredID && body != null) { erase(ClipboardOneTimeState.EXPIRED); true } else false
            }
            if (expired) ProductSignals.changed()
        },
            ClipboardPendingLifetime.MILLISECONDS, TimeUnit.MILLISECONDS)
    }
    @Synchronized fun text(reader: String?): JSONObject? {
        expire()
        if (reader == null || reader != owner) return null
        val bytes = body?.takeIf { mime == null } ?: return null
        return JSONObject().put("text", bytes.toString(Charsets.UTF_8)).put("revision", revision)
            .put("createdAtMilliseconds", createdAt).put("oneTimeSensitive", true)
    }
    @Synchronized fun image(reader: String?): JSONObject? {
        expire()
        if (reader == null || reader != owner) return null
        val bytes = body?.takeIf { mime != null } ?: return null
        return JSONObject().put("id", id).put("name", oneTimeImageName).put("size", bytes.size)
            .put("mime", mime).put("sha256", SafeTransferStore.hash(bytes)).put("createdAt", createdAt)
            .put("oneTimeSensitive", true)
    }
    @Synchronized fun read(reader: String?, wanted: String, offset: Long, length: Int): JSONObject? {
        expire()
        if (reader == null || reader != owner) return null
        val bytes = body?.takeIf { id == wanted && mime != null } ?: return null
        require(length in 1..SafeTransferStore.CHUNK && offset >= 0 && offset <= bytes.size.toLong() - length) { "range" }
        val chunk = bytes.copyOfRange(offset.toInt(), offset.toInt() + length)
        try { return JSONObject().put("offset", offset).put("sha256", SafeTransferStore.hash(chunk))
            .put("data", java.util.Base64.getEncoder().encodeToString(chunk)) }
        finally { chunk.fill(0) }
    }
    @Synchronized fun acknowledge(reader: String?, wanted: String, outcome: String?, text: Boolean): Boolean {
        expire()
        if (reader == null || reader != owner) return false
        if (body == null || (mime == null) != text || (if (text) wanted != revision.toString() else wanted != id)) return false
        val result = when (outcome) {
            "applied" -> ClipboardOneTimeState.APPLIED
            "superseded" -> ClipboardOneTimeState.SUPERSEDED
            "expired" -> ClipboardOneTimeState.EXPIRED
            null -> ClipboardOneTimeState.ACCEPTED_UNCONFIRMED
            else -> error("invalid")
        }
        erase(result); return true
    }
    @Synchronized fun clear(expectedOwner: String? = null) {
        if (expectedOwner != null && owner != expectedOwner) return
        val hadOffer = body != null
        erase(ClipboardOneTimeState.CANCELLED)
        if (hadOffer) ProductSignals.changed()
    }
    @Synchronized fun supersede() { if (body != null) erase(ClipboardOneTimeState.SUPERSEDED) }
    private fun expire() { if (body != null && ClipboardPendingLifetime.expired(createdAt, System.currentTimeMillis())) erase(ClipboardOneTimeState.EXPIRED) }
    private fun erase(result: ClipboardOneTimeState) {
        body?.fill(0); body = null; mime = null; id = null; owner = null
        deadline?.cancel(false); deadline = null
        state = result
    }
}
