package local.androidrelay.companion.maccontrol

private val notificationUUID = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
data class MacNotificationInput(val operation: String, val id: String? = null, val revision: String? = null, val source: String? = null) {
    fun valid() = when (operation) {
        "list" -> id == null && revision == null && source == null
        "dismiss" -> id?.matches(notificationUUID) == true && revision?.matches(notificationUUID) == true && source == "localStatus"
        else -> false
    }
}
data class MacNotificationRow(val id: String, val revision: String, val source: String, val title: String,
    val body: String?, val createdAtEpochMilliseconds: Long, val previewHidden: Boolean) {
    fun valid() = id.matches(notificationUUID) && revision.matches(notificationUUID) && source == "localStatus" &&
        title.isNotEmpty() && title.toByteArray(Charsets.UTF_8).size <= 64 && (body?.toByteArray(Charsets.UTF_8)?.size ?: 0) <= 128 &&
        createdAtEpochMilliseconds >= 0 && (!previewHidden || body == null)
}
data class MacNotificationSnapshot(val rows: List<MacNotificationRow>, val hasMore: Boolean, val locked: Boolean, val dismissedID: String? = null) {
    fun valid() = rows.map { it.id }.toSet().size == rows.size && rows.all { it.valid() } &&
        (dismissedID == null || dismissedID.matches(notificationUUID) && rows.none { it.id == dismissedID }) &&
        (!locked || rows.all { it.previewHidden && it.body == null })
}
