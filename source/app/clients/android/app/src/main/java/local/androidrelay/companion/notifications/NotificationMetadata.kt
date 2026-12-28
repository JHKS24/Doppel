package local.androidrelay.companion.notifications

import android.app.Notification
import android.content.Context
import android.content.res.Resources
import android.content.res.Configuration
import android.service.notification.StatusBarNotification
import local.androidrelay.companion.protocolv2.*
import java.io.File

object NotificationMetadata {
    private var revisions: NotificationRevisionStore? = null
    private val redactedText = SystemRedactedTextCache<Configuration>(::Configuration)
    @Synchronized fun initialize(context: Context) {
        if (revisions == null) revisions = NotificationRevisionStore.open(File(context.noBackupFilesDir, "notification-revisions-v1.json"))
    }
    fun eligible(value: StatusBarNotification): Boolean = value.notification.flags and Notification.FLAG_LOCAL_ONLY == 0
    fun text(value: CharSequence?, bytes: Int): String {
        val string = value?.toString().orEmpty()
        val result = StringBuilder(); var size = 0
        var offset = 0
        while (offset < string.length) {
            val raw = string.codePointAt(offset)
            offset += Character.charCount(raw)
            val point = if (raw in 0xD800..0xDFFF) 0xFFFD else raw
            val part = String(Character.toChars(point)); size += part.toByteArray(Charsets.UTF_8).size
            if (size > bytes) break
            result.append(part)
        }
        return result.toString()
    }
    @Synchronized fun fields(value: StatusBarNotification): V2NotificationFields {
        val n = value.notification; val e = n.extras
        val messaging = e.containsKey(Notification.EXTRA_MESSAGES) || n.category == Notification.CATEGORY_MESSAGE
        var incoming: String? = null
        var replied = false
        val content = if (value.isOngoing && !messaging) {
            if (n.category == Notification.CATEGORY_TRANSPORT || e.containsKey(Notification.EXTRA_MEDIA_SESSION))
                "media:" + text(e.getCharSequence(Notification.EXTRA_TITLE), 512)
            else "ongoing"
        } else buildString {
            append(text(e.getCharSequence(Notification.EXTRA_TITLE), 512)); append('\u0000')
            val body = e.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
            val entries = NotificationDetails.messages(n)
            incoming = NotificationMessageRevision.incoming(entries)?.let(NotificationRevisionStore::hash)
            replied = entries.lastOrNull()?.own == true
            NotificationMessageRevision.appendTo(this, entries, value.postTime, body,
                if (android.os.Build.VERSION.SDK_INT >= 35 && entries.size == 1) systemRedactedText() else null,
                e.getCharSequence(Notification.EXTRA_BIG_TEXT), e.getCharSequenceArray(Notification.EXTRA_TEXT_LINES))
            if (android.os.Build.VERSION.SDK_INT < 30) {
                @Suppress("DEPRECATION")
                val messages = e.getParcelableArray(Notification.EXTRA_MESSAGES)
                messages.orEmpty().filterIsInstance<android.os.Bundle>().takeLast(20).forEach {
                    if (it.containsKey("time") && it.containsKey("text")) {
                        append('\u0000'); append(it.getLong("time")); append(':'); append(text(it.getCharSequence("text"), 4096))
                    }
                }
            }
        }
        val revision = checkNotNull(revisions) { "unavailable" }
            .revision(value.key, NotificationRevisionStore.hash(content), incoming, replied)
        return V2NotificationFields(
            visibility = when (n.visibility) { Notification.VISIBILITY_PUBLIC -> V2Visibility.PUBLIC; Notification.VISIBILITY_SECRET -> V2Visibility.SECRET; else -> V2Visibility.PRIVATE },
            localOnly = !eligible(value),
            publicVersion = n.publicVersion?.let { V2PublicNotification(text(it.extras.getCharSequence(Notification.EXTRA_TITLE), 512), text(it.extras.getCharSequence(Notification.EXTRA_TEXT), 4096)) },
            groupKey = value.groupKey?.takeIf { value.isGroup }?.let(NotificationWireIdentity::encode),
            groupSummary = n.flags and Notification.FLAG_GROUP_SUMMARY != 0,
            alertOnce = n.flags and Notification.FLAG_ONLY_ALERT_ONCE != 0,
            logicalRevision = revision,
            imageStatus = if (n.visibility != Notification.VISIBILITY_PUBLIC) V2ImageStatus.RESTRICTED
                else if (NotificationDetails.hasImage(n)) V2ImageStatus.LOADING else V2ImageStatus.ABSENT)
    }
    private fun systemRedactedText(): String? {
        val resources = Resources.getSystem()
        return redactedText.get(resources.configuration) {
            runCatching {
                val id = resources.getIdentifier("redacted_notification_message", "string", "android")
                if (id == 0) null else resources.getString(id).takeIf { it.isNotEmpty() }
            }.getOrNull()
        }
    }
    @Synchronized fun hiddenByAndroid(body: String): Boolean =
        android.os.Build.VERSION.SDK_INT >= 35 && redacted(systemRedactedText(), body)
    internal fun redacted(marker: String?, body: String): Boolean =
        !marker.isNullOrBlank() && body.trim() == marker.trim()
    @Synchronized fun incomingRevision(key: String, revision: String): String? = checkNotNull(revisions).incoming(key, revision)
    @Synchronized fun forget(key: String) { checkNotNull(revisions).forget(key) }
    @Synchronized fun retain(keys: Set<String>) { checkNotNull(revisions).retain(keys) }
    @Synchronized internal fun currentRevisions(): Set<String> = checkNotNull(revisions).currentRevisions()
}
