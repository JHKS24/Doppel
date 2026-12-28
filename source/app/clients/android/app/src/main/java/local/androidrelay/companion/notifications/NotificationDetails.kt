package local.androidrelay.companion.notifications

import android.app.Notification
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import android.service.notification.StatusBarNotification
import android.util.Base64
import org.json.JSONObject
import java.io.ByteArrayOutputStream

object NotificationDetails {
    @Suppress("DEPRECATION") internal fun messages(notification: Notification): List<NotificationMessageRevision.Message> =
        if (Build.VERSION.SDK_INT >= 30) {
            val me = runCatching { notification.extras.getParcelable<android.app.Person>(Notification.EXTRA_MESSAGING_PERSON) }.getOrNull()
            runCatching { Notification.MessagingStyle.Message.getMessagesFromBundleArray(notification.extras.getParcelableArray(Notification.EXTRA_MESSAGES)) }
                .getOrNull().orEmpty().takeLast(20).map {
                    val sender = it.senderPerson
                    NotificationMessageRevision.Message(it.text.toString(), it.timestamp, sender?.name?.toString(), sender?.key, sender?.uri,
                        own = NotificationMessageRevision.own(sender?.name, sender?.key, sender?.uri, me?.key, me?.uri))
                }
        } else emptyList()

    private fun expandedBody(notification: Notification, me: String? = null): String {
        val extras = notification.extras
        return expandedBody(extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty(), messages(notification),
            extras.getCharSequence(Notification.EXTRA_BIG_TEXT), extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES), me)
    }

    internal fun hasOther(messages: List<NotificationMessageRevision.Message>): Boolean = messages.any { !it.own }

    internal fun ownReply(messages: List<NotificationMessageRevision.Message>, history: Array<out CharSequence?>?): String? =
        (messages.lastOrNull()?.takeIf { it.own && hasOther(messages) }?.text ?: history?.firstOrNull { !it.isNullOrBlank() })
            ?.let { NotificationMetadata.text(it, 4_096) }?.takeIf { it.isNotBlank() }

    internal fun ownReply(notification: Notification): String? =
        ownReply(messages(notification), notification.extras.getCharSequenceArray(Notification.EXTRA_REMOTE_INPUT_HISTORY))

    internal fun expandedBody(body: String, messages: List<NotificationMessageRevision.Message>,
        bigText: CharSequence?, lines: Array<out CharSequence?>?, me: String? = null): String = NotificationMetadata.text(when {
        messages.isNotEmpty() -> newest(messages.map { message ->
            val sender = me?.takeIf { it.isNotEmpty() && message.own && hasOther(messages) } ?: message.senderName.orEmpty()
            (if (sender.isEmpty()) "" else "$sender: ") + message.text
        }, 20_000)
        !bigText.isNullOrBlank() -> bigText
        !lines.isNullOrEmpty() -> lines.joinToString("\n")
        else -> body
    }, 20_000)

    internal fun newest(messages: List<String>, bytes: Int): String {
        var left = bytes + 1
        return messages.takeLastWhile { left -= it.toByteArray().size + 1; left >= 0 }
            .ifEmpty { messages.takeLast(1) }.joinToString("\n")
    }

    @Suppress("DEPRECATION") fun hasImage(notification: Notification): Boolean =
        notification.extras.get(Notification.EXTRA_PICTURE) != null ||
            (Build.VERSION.SDK_INT >= 31 && notification.extras.get(Notification.EXTRA_PICTURE_ICON) != null)

    @Suppress("DEPRECATION") fun hasExpandedContent(notification: Notification): Boolean {
        val extras = notification.extras
        val hasImage = extras.get(Notification.EXTRA_PICTURE) != null ||
            (Build.VERSION.SDK_INT >= 31 && extras.get(Notification.EXTRA_PICTURE_ICON) != null)
        return NotificationExpansion.hasAdditionalContent(
            summary = NotificationMetadata.text(extras.getCharSequence(Notification.EXTRA_TEXT), 4_000),
            expanded = expandedBody(notification),
            hasImage = hasImage,
        )
    }

    @Suppress("DEPRECATION") fun read(context: Context, value: StatusBarNotification, fieldsV2: Boolean = false, allowSensitiveContent: Boolean = false,
        me: String = ""): JSONObject {
        check(NotificationMetadata.eligible(value)) { "permission" }
        val visibility = when (value.notification.visibility) {
            Notification.VISIBILITY_PUBLIC -> local.androidrelay.companion.protocolv2.V2Visibility.PUBLIC
            Notification.VISIBILITY_PRIVATE -> local.androidrelay.companion.protocolv2.V2Visibility.PRIVATE
            Notification.VISIBILITY_SECRET -> local.androidrelay.companion.protocolv2.V2Visibility.SECRET
            else -> null
        }
        NotificationPrivacySettings(context)
        val hide = NotificationPrivacySettings.hidden
        val forced = NotificationPrivacySettings.forcedHidden
        val publicBody = if (visibility == local.androidrelay.companion.protocolv2.V2Visibility.PRIVATE)
            value.notification.publicVersion?.let { expandedBody(it, me) }.orEmpty() else ""
        if (!NotificationPrivacyPolicy.fullDetail(visibility, hide, allowSensitiveContent, forced)) {
            val public = value.notification.publicVersion
            return JSONObject().put("id", NotificationWireIdentity.encode(value.key)).put("body", when (visibility) {
                local.androidrelay.companion.protocolv2.V2Visibility.PUBLIC -> expandedBody(value.notification, me)
                local.androidrelay.companion.protocolv2.V2Visibility.PRIVATE -> public?.let { expandedBody(it, me) }.orEmpty()
                else -> ""
            }).put("png", "").apply {
                    put("sourceVisibility", visibility?.wire ?: "unknown").put("publicBody", publicBody)
                    if (fieldsV2) put("imageStatus", "restricted")
                }
        }
        val notification = value.notification
        val extras = notification.extras
        val body = expandedBody(notification, me)
        val imageRead = runCatching {
            var bitmap = if (Build.VERSION.SDK_INT >= 33) extras.getParcelable(Notification.EXTRA_PICTURE, Bitmap::class.java)
                else extras.getParcelable<Bitmap>(Notification.EXTRA_PICTURE)
            val icon = if (Build.VERSION.SDK_INT >= 33) extras.getParcelable(Notification.EXTRA_PICTURE_ICON, Icon::class.java)
                else if (Build.VERSION.SDK_INT >= 31) extras.getParcelable<Icon>(Notification.EXTRA_PICTURE_ICON) else null
            var drawable = if (bitmap == null) icon?.loadDrawable(context) else null
            val width = bitmap?.width ?: drawable?.intrinsicWidth ?: 0
            val height = bitmap?.height ?: drawable?.intrinsicHeight ?: 0
            if (width <= 0 || height <= 0 || width.toLong() * height > 40_000_000) return@runCatching ByteArray(0)
            val hardware = (bitmap ?: (drawable as? BitmapDrawable)?.bitmap)?.takeIf { it.config == Bitmap.Config.HARDWARE }
            val software = hardware?.let { checkNotNull(it.copy(Bitmap.Config.ARGB_8888, false)) }
            if (software != null) {
                if (bitmap != null) bitmap = software else drawable = BitmapDrawable(context.resources, software)
            }
            try {
                for (edge in listOf(512, 256, 128)) {
                    val ratio = minOf(1.0, edge.toDouble() / maxOf(width, height))
                    val scaled = Bitmap.createBitmap(maxOf(1, (width * ratio).toInt()), maxOf(1, (height * ratio).toInt()), Bitmap.Config.ARGB_8888)
                    try {
                        val canvas = Canvas(scaled)
                        if (bitmap != null) canvas.drawBitmap(bitmap, null, Rect(0, 0, scaled.width, scaled.height), null)
                        else { drawable!!.setBounds(0, 0, scaled.width, scaled.height); drawable.draw(canvas) }
                        val output = ByteArrayOutputStream(); check(scaled.compress(Bitmap.CompressFormat.PNG, 100, output))
                        if (output.size() <= 262_144) return@runCatching output.toByteArray()
                    } finally { scaled.recycle() }
                }
                ByteArray(0)
            } finally { software?.recycle() }
        }
        val image = imageRead.getOrDefault(ByteArray(0))
        return JSONObject().put("id", NotificationWireIdentity.encode(value.key)).put("body", body)
            .put("png", Base64.encodeToString(image, Base64.NO_WRAP)).apply {
                put("sourceVisibility", visibility?.wire ?: "unknown").put("publicBody", publicBody)
                if (fieldsV2) put("imageStatus", if (!hasImage(notification)) "absent" else if (image.isNotEmpty()) "available" else "failed")
            }
    }
}
