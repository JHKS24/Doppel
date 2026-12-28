package local.androidrelay.companion.sharing

import android.content.Context
import org.json.JSONObject
import local.androidrelay.companion.bridge.ClipboardArrivalPolicy
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.product.ProductSignals
import java.util.UUID

object SharedClipboardStore {
    private val receivedIDs = linkedMapOf<String, ClipboardBridgeStore.MacWriteResult>()

    @Synchronized
    fun offer(context: Context, text: String, observedAt: Long = System.currentTimeMillis()) {
        SharingPreferences.requireEnabled(context, SharingPreferences.CLIPBOARD)
        val bounded = SharingValidation.clipboard(text)
        local.androidrelay.companion.clipboard.ImageClipboardStore.clear(context, createdBefore = Long.MAX_VALUE)
        check(ClipboardBridgeStore.offerForMac(context, bounded, "android", observedAt))
        local.androidrelay.companion.clipboard.ClipboardOneTimeOffer.supersede()
        local.androidrelay.companion.clipboard.ClipboardPendingExpiry.schedule(context, observedAt)
        ProductSignals.changed()
    }

    @Synchronized
    fun snapshot(context: Context): JSONObject {
        SharingPreferences.requireEnabled(context, SharingPreferences.CLIPBOARD)
        val pending = ClipboardBridgeStore.snapshot(context)
        val offered = if (pending.optBoolean("available")) JSONObject()
            .put("schemaVersion", SharingValidation.SCHEMA_VERSION)
            .put("eventID", eventID(pending.getLong("revision")))
            .put("revision", pending.getLong("revision"))
            .put("text", pending.getString("text"))
            .put("createdAtMilliseconds", pending.getLong("updatedAtEpochMilliseconds")) else null
        return JSONObject().put("schemaVersion", SharingValidation.SCHEMA_VERSION)
            .put("clipboard", offered?.let { JSONObject(it.toString()) } ?: JSONObject.NULL)
    }

    fun receive(context: Context, payload: JSONObject): ClipboardBridgeStore.MacWriteResult =
        receiveResult(context, payload).also {
            check(it != ClipboardBridgeStore.MacWriteResult.FAILED) { "permission" }
            check(it != ClipboardBridgeStore.MacWriteResult.UNVERIFIED) { "clipboard_write_unverified" }
        }

    internal fun receiveResult(context: Context, payload: JSONObject) = synchronized(local.androidrelay.companion.clipboard.clipboardOfferOrder) {
        synchronized(this) { receiveOrdered(context, payload) }
    }

    private fun receiveOrdered(context: Context, payload: JSONObject): ClipboardBridgeStore.MacWriteResult {
        SharingPreferences.requireEnabled(context, SharingPreferences.CLIPBOARD)
        require(payload.getInt("schemaVersion") == SharingValidation.SCHEMA_VERSION)
        val id = SharingValidation.id(payload.getString("eventID"))
        val text = SharingValidation.clipboard(payload.getString("text"))
        require(payload.getLong("createdAtMilliseconds") > 0)
        receivedIDs[id]?.let { return it }
        val observedAt = when {
            payload.optBoolean("phoneClockCalibrated") -> payload.getLong("createdAtMilliseconds")
            payload.has("observedAgeMilliseconds") -> System.currentTimeMillis() - payload.getLong("observedAgeMilliseconds")
                .coerceIn(0, ClipboardArrivalPolicy.AUTOMATIC_COPY_LIFETIME_MILLISECONDS)
            else -> null
        }
        val clearImagesBefore = observedAt ?: System.currentTimeMillis()
        var result = ClipboardBridgeStore.MacWriteResult.OBSOLETE
        local.androidrelay.companion.clipboard.clipboardOfferOrder.applyIncoming(observedAt) {
            result = ClipboardBridgeStore.writeFromMac(context, text, observedAt, payload.optBoolean("oneTimeSensitive"))
            result == ClipboardBridgeStore.MacWriteResult.APPLIED
        }
        if (result == ClipboardBridgeStore.MacWriteResult.APPLIED) {
            local.androidrelay.companion.clipboard.ClipboardOneTimeOffer.supersede()
            local.androidrelay.companion.clipboard.ImageClipboardStore.clear(context, clearImagesBefore)
        }
        receivedIDs[id] = result
        if (receivedIDs.size > 128) receivedIDs.remove(receivedIDs.keys.first())
        ProductSignals.changed()
        return result
    }

    fun clear(context: Context) {
        runClearSteps(
            { local.androidrelay.companion.clipboard.IncomingClipboardImage.clear(context) },
            { local.androidrelay.companion.clipboard.SensitiveClipboardImage.clear(context) },
            { local.androidrelay.companion.clipboard.ClipboardOneTimeOffer.clear() },
            { local.androidrelay.companion.clipboard.ClipboardPendingExpiry.cancel() },
            { clearOffers(context) }
        )
    }
    @Synchronized fun clearOffers(context: Context) {
        receivedIDs.clear()
        runClearSteps({ ClipboardBridgeStore.clear(context) },
            { local.androidrelay.companion.clipboard.ImageClipboardStore.clear(context) })
    }
    private fun runClearSteps(vararg steps: () -> Unit) {
        var failure: Exception? = null
        steps.forEach { step ->
            try { step() } catch (error: Exception) {
                if (failure == null) failure = error else failure!!.addSuppressed(error)
            }
        }
        failure?.let { throw it }
    }

    @Synchronized
    fun acknowledge(context: Context, id: String) {
        SharingPreferences.requireEnabled(context, SharingPreferences.CLIPBOARD)
        val revision = ClipboardBridgeStore.revision(context)
        if (id == eventID(revision)) ClipboardBridgeStore.acknowledge(context, revision)
    }

    private fun eventID(revision: Long): String =
        UUID.nameUUIDFromBytes("relay-clipboard-$revision".toByteArray(Charsets.UTF_8)).toString()
}
