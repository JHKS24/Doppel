package local.androidrelay.companion.notifications

internal object NotificationWireIdentity {
    private const val PREFIX = "doppel-sha256:"
    fun encode(key: String): String = if (key.toByteArray(Charsets.UTF_8).size <= 256) key
        else PREFIX + NotificationRetentionStore.sha(key)
    fun opaque(id: String): Boolean = id.startsWith(PREFIX)
}
