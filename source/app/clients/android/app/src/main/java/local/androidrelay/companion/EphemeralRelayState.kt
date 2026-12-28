package local.androidrelay.companion

import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

data class NotificationPreview(
    val key: String,
    val appPackage: String,
    val appName: String,
    val title: String,
    val body: String,
    val postedAtEpochMilliseconds: Long,
    val isClearable: Boolean,
    val isOngoing: Boolean = false,
    val usesChronometer: Boolean = false,
    val canDismiss: Boolean = isClearable,
    val canDismissAll: Boolean = canDismiss,
    val hasExpandedContent: Boolean = false,
    val fieldsV2: local.androidrelay.companion.protocolv2.V2NotificationFields? = null,
    val groupAlertBehavior: String? = null,
    val sourceProfileID: String? = null,
    val sourceIsCurrentProfile: Boolean? = null,
    val hiddenByAndroid: Boolean = false,
    val sourceProfileKind: String? = null,
    val category: String? = null,
    val appPart: String? = null,
    val hasMediaSession: Boolean = false,
    val ownReply: String? = null,
    val incomingRevision: String? = null,
    val hasMessages: Boolean = false,
)

object EphemeralRelayState {
    private val notificationCounter = AtomicInteger(0)
    private val notificationRevision = AtomicLong(0)
    private val clipboardRevision = AtomicLong(0)
    private val notifications = linkedMapOf<String, NotificationPreview>()

    @Volatile
    var latestNotification: NotificationPreview? = null
        private set

    @Volatile
    var pendingClipboardText: String? = null
        private set

    @Synchronized
    fun receiveNotification(preview: NotificationPreview, countAsNew: Boolean = true): Boolean {
        val wasKnown = notifications.containsKey(preview.key)
        notifications.remove(preview.key)
        notifications[preview.key] = preview
        while (notifications.size > 1000 || notifications.values.sumOf { (it.title.length + it.body.length) * 3L } > 4 * 1024 * 1024) notifications.remove(notifications.keys.first())
        latestNotification = preview
        if (countAsNew && !wasKnown) notificationCounter.incrementAndGet()
        notificationRevision.incrementAndGet()
        return !wasKnown
    }

    @Synchronized
    fun removeNotification(key: String) {
        notifications.remove(key)
        if (latestNotification?.key == key) latestNotification = null
        notificationRevision.incrementAndGet()
    }

    @Synchronized
    fun replaceNotifications(values: List<NotificationPreview>, posted: String? = null): Set<String> {
        val removed = notifications.keys.toMutableSet()
        if (posted != null && removed.add(posted)) notificationCounter.incrementAndGet()
        notifications.clear()
        for (value in values.take(1000)) {
            removed.remove(value.key)
            notifications[value.key] = value
        }
        latestNotification = values.maxByOrNull { it.postedAtEpochMilliseconds }
        notificationRevision.incrementAndGet()
        return removed
    }

    @Synchronized
    fun notificationSnapshot(): List<NotificationPreview> =
        notifications.values.sortedByDescending { it.postedAtEpochMilliseconds }

    fun notificationCount(): Int = notificationCounter.get()

    fun notificationRevision(): Long = notificationRevision.get()

    fun clipboardRevision(): Long = clipboardRevision.get()

    fun offerClipboard(text: String) {
        require(text.toByteArray(Charsets.UTF_8).size <= local.androidrelay.companion.product.ProtocolLimits.MAX_CLIPBOARD_BYTES) { "size" }
        pendingClipboardText = text
        clipboardRevision.incrementAndGet()
    }
}
