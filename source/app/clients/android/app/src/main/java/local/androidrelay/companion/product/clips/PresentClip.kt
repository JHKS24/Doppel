package local.androidrelay.companion.product.clips

import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.clipboard.BoundedImageBytes
import local.androidrelay.companion.clipboard.ClipboardPrivacy

internal data class ClipboardCard(val enabled: Boolean, val content: PresentClip?) {
    companion object {
        fun read(enabled: Boolean, read: () -> PresentClip?) = ClipboardCard(enabled, if (enabled) runCatching(read).getOrNull() else null)
    }
}

internal data class PresentClip(val text: String?, val image: Uri?, val sensitive: Boolean, val fromMac: Boolean, val at: Long) {
    companion object {
        fun read(context: Context): PresentClip? {
            val clip = context.getSystemService(ClipboardManager::class.java).primaryClip ?: return null
            val item = clip.takeIf { it.itemCount > 0 }?.getItemAt(0) ?: return null
            val at = clip.description.timestamp
            if (ClipboardPrivacy.isSensitive(clip.description)) return PresentClip(null, null, sensitive = true, fromMac = ClipboardBridgeStore.currentIsLastFromMac(context), at)
            val image = item.uri?.takeIf { it.scheme == "content" && clip.description.hasMimeType("image/*") }
            val text = if (image == null) item.text?.toString()?.ifEmpty { null } else null
            if (image == null && text == null) return null
            return PresentClip(text, image, sensitive = false, ClipboardBridgeStore.currentIsLastFromMac(context), at)
        }

        fun picture(context: Context, uri: Uri, pixels: Int): Bitmap =
            picture(checkNotNull(context.contentResolver.openInputStream(uri)).use(BoundedImageBytes::read), pixels)

        fun sampleSize(width: Int, height: Int, pixels: Int): Int {
            require(width > 0 && height > 0 && pixels > 0)
            var area = width.toLong() * height
            val target = pixels.toLong() * pixels
            var sample = 1
            while (area / 4 >= target) {
                area /= 4
                sample *= 2
            }
            return sample
        }

        fun picture(bytes: ByteArray, pixels: Int): Bitmap {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
            val sample = sampleSize(options.outWidth, options.outHeight, pixels)
            return checkNotNull(BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample }))
        }
    }
}
