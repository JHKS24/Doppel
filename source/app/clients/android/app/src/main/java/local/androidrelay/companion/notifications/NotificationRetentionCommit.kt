package local.androidrelay.companion.notifications

internal object NotificationRetentionCommit {
    fun run(store: NotificationRetentionStore, sourceEpoch: String, key: String, revision: String, payload: String,
        current: () -> Boolean, installed: (NotificationRetentionStore.Row) -> Unit, cancel: () -> String,
        refresh: () -> Unit = {}): NotificationRetentionStore.Row? {
        refresh()
        if (!current()) return null
        val row = store.retain(sourceEpoch, key, revision, payload)
        if (row.deleted || !current()) return row
        installed(row)
        if (!current()) return row
        store.suppression(row.id, cancel())
        return row
    }
}
