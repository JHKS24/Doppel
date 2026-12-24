package local.androidrelay.companion.clipboard

import android.content.ClipData
import android.content.Context
import android.net.Uri
import local.androidrelay.companion.bridge.ClipboardObservationTime
import local.androidrelay.companion.sharing.SharedClipboardStore
import local.androidrelay.companion.relay.RelayPhoneSessions

internal enum class ClipboardOneTimeRejection { EMPTY, UNSUPPORTED, CAPABILITY_REQUIRED, POLICY_DISABLED, CLIPBOARD_CHANGED, READ_FAILED, SIZE, INVALID_IMAGE }
internal class ClipboardOneTimeRejected(val reason: ClipboardOneTimeRejection, cause: Throwable? = null) :
    IllegalStateException(reason.name.lowercase(), cause)

internal object PrimaryClipboardCapture {
    sealed interface Content {
        data class Text(val value: String) : Content
        data class Image(val uri: Uri) : Content
    }
    data class Pending internal constructor(val content: Content, internal val ticket: ClipboardOfferOrder.Ticket,
        internal val automatic:Boolean)
    data class OneTimePending internal constructor(val content: Content, internal val timestamp: Long, internal val target: String?)

    fun prepareOneTime(clip: ClipData?): OneTimePending {
        if (clip == null || clip.itemCount == 0) throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.EMPTY)
        val item = clip.getItemAt(0)
        val content = if (clip.description.hasMimeType("image/*")) {
            Content.Image(item.uri?.takeIf { it.scheme == "content" } ?: throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.UNSUPPORTED))
        } else Content.Text(item.text?.toString()?.takeIf { it.isNotEmpty() } ?: throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.UNSUPPORTED))
        return OneTimePending(content, clip.description.timestamp, RelayPhoneSessions.oneTimeClipboardTarget())
    }
    fun publishOneTime(context: Context, pending: OneTimePending): ClipboardOneTimeState {
        if (pending.target == null || RelayPhoneSessions.oneTimeClipboardTarget() != pending.target)
            throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.CAPABILITY_REQUIRED)
        if (!local.androidrelay.companion.product.ProductSettings(context).run { connected && enabled("clipboard") })
            throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.POLICY_DISABLED)
        val bytes = try { when (val content = pending.content) {
            is Content.Text -> content.value.toByteArray(Charsets.UTF_8).also {
                if (it.size !in 1..65_536) { it.fill(0); throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.SIZE) }
            }
            is Content.Image -> checkNotNull(context.contentResolver.openInputStream(content.uri)).use(BoundedImageBytes::read)
        } } catch (error: ClipboardOneTimeRejected) { throw error }
        catch (error: IllegalArgumentException) { throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.SIZE, error) }
        catch (error: Exception) { throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.READ_FAILED, error) }
        try {
            val clipboard = context.getSystemService(android.content.ClipboardManager::class.java)
            if (clipboard.primaryClipDescription?.timestamp != pending.timestamp || RelayPhoneSessions.oneTimeClipboardTarget() != pending.target)
                throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.CLIPBOARD_CHANGED)
            val mime = if (pending.content is Content.Image) {
                val bounds = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0 || bounds.outWidth.toLong() * bounds.outHeight > 40_000_000)
                    throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.INVALID_IMAGE)
                bounds.outMimeType?.takeIf { it in setOf("image/png", "image/jpeg", "image/webp", "image/gif") }
                    ?: throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.INVALID_IMAGE)
            } else null
            clipboardOfferOrder.publishExplicit({ true }) {
                SharedClipboardStore.clearOffers(context)
                ClipboardOneTimeOffer.offer(bytes, mime, checkNotNull(pending.target))
            }
            if (RelayPhoneSessions.oneTimeClipboardTarget() != pending.target) {
                ClipboardOneTimeOffer.clear(pending.target)
                throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.CLIPBOARD_CHANGED)
            }
            BackgroundClipboard.health.failed(ClipboardCaptureHealth.State.SENSITIVE)
            local.androidrelay.companion.product.ProductSignals.clipboardImageChanged()
            return ClipboardOneTimeOffer.state
        } catch (error: Exception) { bytes.fill(0); throw error }
    }

    fun prepare(clip: ClipData?, automatic: Boolean = false): Pending {
        require(clip != null && clip.itemCount > 0) { "empty_clipboard" }
        ClipboardPrivacy.requireAutomatic(clip.description)
        val item = clip.getItemAt(0)
        val content = if (clip.description.hasMimeType("image/*")) {
            Content.Image(requireNotNull(item.uri?.takeIf { it.scheme == "content" }) { "unsupported_clipboard" })
        } else {
            Content.Text(requireNotNull(item.text?.toString()?.takeIf { it.isNotEmpty() }) { "unsupported_clipboard" })
        }
        val timestamp = ClipboardObservationTime.forCapture(clip.description.timestamp, automatic, System.currentTimeMillis())
        val ticket = if (automatic) clipboardOfferOrder.observeAutomatic(timestamp) else clipboardOfferOrder.observe(timestamp)
        return Pending(content, checkNotNull(ticket) { "clipboard_changed" },automatic)
    }

    fun publish(context: Context, pending: Pending): Boolean {
        val bytes = (pending.content as? Content.Image)?.let {
            checkNotNull(context.contentResolver.openInputStream(it.uri)) { "image_unavailable" }.use(BoundedImageBytes::read)
        }
        return clipboardOfferOrder.publish(pending.ticket) {
            when (val content = pending.content) {
                is Content.Text -> { ClipboardPrivacy.requireAutomaticText(content.value,pending.automatic);SharedClipboardStore.offer(context, content.value, pending.ticket.timestamp) }
                is Content.Image -> ImageClipboardStore.offer(context, checkNotNull(bytes), "copiedImage", pending.ticket.timestamp)
            }
        }
    }
}
