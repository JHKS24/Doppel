package local.androidrelay.companion.clipboard

import android.content.ClipDescription
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProtocolLimits
import local.androidrelay.companion.relay.RelayPhoneSessions
import local.androidrelay.companion.sharing.SharedClipboardStore
import java.util.concurrent.atomic.AtomicBoolean

internal class ShareClipboardCapture(
    private val context: Context,
    private val currentTarget: () -> String? = RelayPhoneSessions::oneTimeClipboardTarget,
) {
    enum class Kind { TEXT, IMAGE }
    enum class Rejection { CAPABILITY_REQUIRED, POLICY_DISABLED, INPUT_CHANGED, ALREADY_OFFERED, UNSUPPORTED, SIZE, READ_FAILED, INVALID_IMAGE, STORAGE_FAILED }
    class InvalidInput(val reason: Rejection) : IllegalArgumentException(reason.name.lowercase())
    sealed interface Result {
        data class Offered(val oneTimeSensitive: Boolean) : Result
        data class Rejected(val reason: Rejection) : Result
    }
    class Pending internal constructor(
        internal val intent: Intent, val kind: Kind, val oneTimeSensitive: Boolean,
        internal val target: String?, internal val imageURI: Uri?,
    ) { internal val used = AtomicBoolean(false) }

    fun prepareText(intent: Intent): Pending {
        if (intent.action != Intent.ACTION_SEND) throw InvalidInput(Rejection.UNSUPPORTED)
        return prepare(intent, Kind.TEXT, null)
    }
    fun prepareImage(intent: Intent, uri: Uri): Pending {
        if (intent.action != Intent.ACTION_SEND || uri.scheme != "content") throw InvalidInput(Rejection.UNSUPPORTED)
        return prepare(intent, Kind.IMAGE, uri)
    }
    private fun prepare(intent: Intent, kind: Kind, uri: Uri?): Pending {
        val sensitive = ShareClipboardSensitivity.isSensitive(intent)
        return Pending(intent, kind, sensitive, if (sensitive) currentTarget() else null, uri)
    }

    fun publish(pending: Pending, authorize: () -> Unit = {},
        commit: ((() -> Result) -> Result) = { it() }): Result {
        val sensitive = pending.oneTimeSensitive
        if (!ProductSettings(context).run { connected && enabled("clipboard") }) return Result.Rejected(Rejection.POLICY_DISABLED)
        if (sensitive && (pending.target == null || currentTarget() != pending.target)) return Result.Rejected(Rejection.CAPABILITY_REQUIRED)
        if (!sensitive && ShareClipboardSensitivity.isSensitive(pending.intent)) return Result.Rejected(Rejection.INPUT_CHANGED)
        if (!pending.used.compareAndSet(false, true)) return Result.Rejected(Rejection.ALREADY_OFFERED)
        var bytes: ByteArray? = null
        var handedOff = false
        var preparedImage: ImageClipboardStore.Prepared? = null
        try {
            authorize()
            bytes = when (pending.kind) {
                Kind.TEXT -> {
                    val text = pending.intent.getCharSequenceExtra(Intent.EXTRA_TEXT) ?: return Result.Rejected(Rejection.UNSUPPORTED)
                    if (text.isEmpty()) return Result.Rejected(Rejection.UNSUPPORTED)
                    val limit = if (sensitive) 65_536 else ProtocolLimits.MAX_CLIPBOARD_BYTES
                    if (text.length > limit) return Result.Rejected(Rejection.SIZE)
                    text.toString().toByteArray(Charsets.UTF_8).also {
                        if (it.size > limit) { it.fill(0); return Result.Rejected(Rejection.SIZE) }
                    }
                }
                Kind.IMAGE -> try {
                    checkNotNull(context.contentResolver.openInputStream(checkNotNull(pending.imageURI))).use(BoundedImageBytes::read)
                } catch (_: IllegalArgumentException) { return Result.Rejected(Rejection.SIZE) }
            }
            authorize()
            val mime = if (pending.kind == Kind.IMAGE) {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0 ||
                    bounds.outMimeType !in setOf("image/png", "image/jpeg", "image/webp", "image/gif")) return Result.Rejected(Rejection.INVALID_IMAGE)
                if (bounds.outWidth.toLong() * bounds.outHeight > 40_000_000) return Result.Rejected(Rejection.SIZE)
                bounds.outMimeType
            } else null
            if (!sensitive && mime != null) preparedImage = ImageClipboardStore.prepare(context, bytes, "sharedImage")
            authorize()
            val payload = checkNotNull(bytes)
            return commit {
                clipboardOfferOrder.publishExplicit({ it is Result.Offered }) {
                    if (!ProductSettings(context).run { connected && enabled("clipboard") }) return@publishExplicit Result.Rejected(Rejection.POLICY_DISABLED)
                    if (sensitive) {
                        if (currentTarget() != pending.target) return@publishExplicit Result.Rejected(Rejection.INPUT_CHANGED)
                        try { SharedClipboardStore.clearOffers(context) }
                        catch (_: Exception) { return@publishExplicit Result.Rejected(Rejection.STORAGE_FAILED) }
                        ClipboardOneTimeOffer.offer(payload, mime, checkNotNull(pending.target))
                        handedOff = true
                        if (currentTarget() != pending.target) {
                            ClipboardOneTimeOffer.clear(pending.target)
                            return@publishExplicit Result.Rejected(Rejection.INPUT_CHANGED)
                        }
                        ProductSignals.clipboardImageChanged()
                    } else {
                        if (ShareClipboardSensitivity.isSensitive(pending.intent)) return@publishExplicit Result.Rejected(Rejection.INPUT_CHANGED)
                        try {
                            if (mime == null) SharedClipboardStore.offer(context, payload.toString(Charsets.UTF_8))
                            else ImageClipboardStore.publish(context, checkNotNull(preparedImage))
                        } catch (_: Exception) { return@publishExplicit Result.Rejected(Rejection.STORAGE_FAILED) }
                    }
                    Result.Offered(sensitive)
                }
            }

        } catch (_: Exception) { return Result.Rejected(Rejection.READ_FAILED) }
        finally { preparedImage?.let(ImageClipboardStore::discard); if (!handedOff) bytes?.fill(0) }
    }
}

internal object ShareClipboardSensitivity {
    fun isSensitive(intent: Intent): Boolean = try {
        var remaining = 128
        fun inspect(value: Intent, depth: Int): Boolean {
            if (depth > 8 || --remaining < 0) return true
            if (value.getBooleanExtra(ClipDescription.EXTRA_IS_SENSITIVE, false)) return true
            val clip = value.clipData ?: return false
            if (ClipboardPrivacy.isSensitive(clip.description)) return true
            for (index in 0 until clip.itemCount) {
                val nested = clip.getItemAt(index).intent
                if (nested != null && inspect(nested, depth + 1)) return true
            }
            return false
        }
        inspect(intent, 0)
    } catch (_: Exception) { true }
}
