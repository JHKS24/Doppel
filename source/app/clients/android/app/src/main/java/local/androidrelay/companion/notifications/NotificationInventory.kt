package local.androidrelay.companion.notifications

import android.content.pm.ApplicationInfo
import android.os.UserHandle
import local.androidrelay.companion.NotificationPreview

internal class NotificationInventory {
    data class IconOrigin(val user: UserHandle, val application: ApplicationInfo?)
    data class Entry(val preview: NotificationPreview, val dismissal: NotificationDismissals.Item,
                     val actions: String, val progress: Boolean = false, val progressTargets: List<NotificationActions.Target>? = null) {
        var iconOrigin: IconOrigin? = null
        val estimatedBytes = actions.toByteArray().size + (preview.title.length + preview.body.length + preview.ownReply.orEmpty().length) * 3L + 1024
    }
    private var totalBytes = 0L
    var whole = false
        @Synchronized get
        private set
    private val entries = linkedMapOf<String, Entry>()

    @Synchronized fun iconOrigin(packageName: String, profile: String?): IconOrigin? {
        var origin: IconOrigin? = null
        for (entry in entries.values) {
            val source = entry.preview
            if (source.appPackage != packageName) continue
            if (profile == null) {
                if (source.sourceIsCurrentProfile != true) continue
            } else if (source.sourceProfileID != profile) continue
            origin = entry.iconOrigin ?: continue
            if (origin.application != null) break
        }
        return origin
    }

    @Synchronized fun contains(key: String): Boolean = key in entries
    @Synchronized fun mediaPackage(key: String) = entries[key]?.preview?.takeIf { it.hasMediaSession }?.appPackage
    @Synchronized fun mediaKeys(packageName: String): Array<String> = entries.values.mapNotNull { entry ->
        entry.preview.takeIf { it.hasMediaSession && it.appPackage == packageName }?.key
    }.toTypedArray()

    @Synchronized fun requiresImmediatePublish(value: Entry): Boolean {
        val previous = entries[value.preview.key] ?: return true
        val changed = if (value.progressTargets == null) previous.actions != value.actions else previous.progressTargets != value.progressTargets
        if (changed || previous.dismissal != value.dismissal ||
            previous.progress != value.progress || previous.preview.usesChronometer != value.preview.usesChronometer) return true
        if (value.progress || value.preview.usesChronometer) return false
        if (value.preview.isOngoing && value.preview.fieldsV2 != null &&
            previous.preview.fieldsV2?.logicalRevision == value.preview.fieldsV2.logicalRevision) return false
        return !NotificationRefreshPolicy.stableSystemStatus(value.preview.appPackage,
            value.preview.isOngoing, value.preview.canDismiss)
    }

    @Synchronized fun replace(values: List<Entry>) {
        clear()
        whole = true
        values.forEach { put(it) }
    }
    @Synchronized fun put(value: Entry): Boolean {
        val previous = entries[value.preview.key]
        if (previous != null) previous.iconOrigin = value.iconOrigin
        if (previous == value) return false
        if (previous != null && (value.progress || value.preview.usesChronometer || NotificationRefreshPolicy.stableSystemStatus(
                value.preview.appPackage, value.preview.isOngoing, value.preview.canDismiss)) &&
            previous == value.copy(preview = value.preview.copy(
                postedAtEpochMilliseconds = previous.preview.postedAtEpochMilliseconds))) return false
        if (previous != null) remove(value.preview.key)
        entries[value.preview.key] = value
        totalBytes += value.estimatedBytes
        while (entries.size > MAX_ENTRIES || totalBytes > 4 * 1024 * 1024) { remove(entries.keys.first()); whole = false }
        return true
    }
    @Synchronized fun remove(key: String): Boolean {
        val removed = entries.remove(key) ?: return false
        totalBytes -= removed.estimatedBytes
        return true
    }
    @Synchronized fun invalidate() { whole = false }
    @Synchronized fun clear() { entries.clear(); totalBytes = 0; whole = false }
    @Synchronized fun snapshot(): List<Entry> {
        val values = entries.values.toList()
        val bulk = NotificationDismissals.keysForAll(values.map { it.dismissal }).toSet()
        return values.map { it.copy(preview = it.preview.copy(canDismissAll = it.preview.key in bulk)) }
            .sortedByDescending { it.preview.postedAtEpochMilliseconds }
    }
    companion object { private const val MAX_ENTRIES = 1000 }
}

internal class NotificationObservationDemand {
    var enabled = false
        private set
    fun update(allowed: Boolean): Boolean {
        if (enabled == allowed) return false
        enabled = allowed
        return true
    }
    fun <T> collect(build: () -> T): T? = if (enabled) build() else null
}
