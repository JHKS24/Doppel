package local.androidrelay.companion.notifications

internal class NotificationPostedRecovery<T>(private val capacity: Int = 10_000) {
    data class Pending<T>(val token: Long, val postTime: Long, val approval: T)
    private val pending = linkedMapOf<String, Pending<T>>()
    private var sequence = 0L
    @Synchronized fun record(key: String, postTime: Long, approval: T?): Pending<T>? {
        if (approval == null) { pending.remove(key); return null }
        check(key in pending || pending.size < capacity) { "size" }
        return Pending<T>(++sequence, postTime, approval).also { pending[key] = it }
    }
    @Synchronized fun snapshot(): Map<String, Pending<T>> = pending.toMap()
    @Synchronized fun complete(key: String, value: Pending<T>?) {
        if (value != null && pending[key]?.token == value.token) pending.remove(key)
    }
    @Synchronized fun forget(key: String) { pending.remove(key) }
    @Synchronized fun clear() { pending.clear() }
}
