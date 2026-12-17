package local.androidrelay.companion.notifications

import local.androidrelay.companion.NotificationPreview

internal class NotificationInventory {
    data class Entry(val preview: NotificationPreview, val dismissal: NotificationDismissals.Item,
                     val actions: String) {
        val estimatedBytes = actions.toByteArray().size + (preview.title.length + preview.body.length) * 3L + 1024
    }
    private var totalBytes = 0L
    private val entries = linkedMapOf<String, Entry>()

    @Synchronized fun contains(key: String): Boolean = key in entries
    @Synchronized fun requiresImmediatePublish(value: Entry): Boolean {
        val previous = entries[value.preview.key] ?: return true
        if (value.preview.isOngoing && value.preview.fieldsV2 != null &&
            previous.preview.fieldsV2?.logicalRevision == value.preview.fieldsV2.logicalRevision &&
            previous.actions == value.actions && previous.dismissal == value.dismissal) return false
        return !NotificationRefreshPolicy.stableSystemStatus(value.preview.appPackage,
            value.preview.isOngoing, value.preview.canDismiss) ||
            previous.actions != value.actions || previous.dismissal != value.dismissal
    }

    @Synchronized fun replace(values: List<Entry>) {
        clear()
        values.forEach { put(it) }
    }
    @Synchronized fun put(value: Entry): Boolean {
        val previous = entries[value.preview.key]
        if (previous == value) return false
        if (previous != null && NotificationRefreshPolicy.stableSystemStatus(
                value.preview.appPackage, value.preview.isOngoing, value.preview.canDismiss) &&
            previous == value.copy(preview = value.preview.copy(
                postedAtEpochMilliseconds = previous.preview.postedAtEpochMilliseconds))) return false
        if (previous != null) remove(value.preview.key)
        entries[value.preview.key] = value
        totalBytes += value.estimatedBytes
        while (entries.size > MAX_ENTRIES || totalBytes > 4 * 1024 * 1024) remove(entries.keys.first())
        return true
    }
    @Synchronized fun remove(key: String): Boolean {
        val removed = entries.remove(key) ?: return false
        totalBytes -= removed.estimatedBytes
        return true
    }
    @Synchronized fun clear() { entries.clear(); totalBytes = 0 }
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
