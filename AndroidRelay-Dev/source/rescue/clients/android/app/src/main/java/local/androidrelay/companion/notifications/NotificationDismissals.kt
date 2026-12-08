package local.androidrelay.companion.notifications

object NotificationDismissals {
    data class Item(val key: String, val canDismiss: Boolean, val isMedia: Boolean = false,
        val groupKey: String? = null, val isGroupSummary: Boolean = false, val usesChronometer: Boolean = false)

    fun keysForAll(items: List<Item>): List<String> {
        val mediaGroups = items.filter { it.isMedia }.mapNotNull { it.groupKey }.toSet()
        return items.filter { it.canDismiss && !it.isMedia && !it.usesChronometer &&
            !(it.isGroupSummary && it.groupKey in mediaGroups) }.map { it.key }.distinct()
    }

    @Synchronized
    fun requestAll(
        requestID: String,
        active: () -> List<Item>,
        reserve: (String, Int) -> Boolean,
        cancel: (List<String>) -> Unit,
    ): Int {
        val keys = keysForAll(active())
        if (!reserve(requestID, keys.size)) return 0
        if (keys.isNotEmpty()) cancel(keys)
        return keys.size
    }
}
