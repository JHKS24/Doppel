package local.androidrelay.companion.bridge

internal class NativeLANListenerSet<K, T>(private val close: (T) -> Unit,
    private val jitter: (Long) -> Long = { java.util.concurrent.ThreadLocalRandom.current().nextLong(it / 5 + 1) }) {
    private data class Retry(val attempts: Int, val at: Long)
    private val active = linkedMapOf<K, T>()
    private val retries = mutableMapOf<K, Retry>()
    val values: List<T> get() = active.values.toList()
    val keys: Set<K> get() = active.keys.toSet()
    fun reconcile(desired: Set<K>, now: Long, open: (K) -> T?) {
        active.keys.filter { it !in desired }.forEach { key -> active.remove(key)?.let(close) }
        retries.keys.retainAll(desired)
        for (key in desired) {
            if (key in active || now < (retries[key]?.at ?: 0L)) continue
            val value = open(key)
            if (value != null) { active[key] = value; retries.remove(key) }
            else {
                val attempt = ((retries[key]?.attempts ?: 0) + 1).coerceAtMost(5)
                val delay = (500L shl (attempt - 1)).coerceAtMost(5_000L)
                retries[key] = Retry(attempt, now + (delay + jitter(delay).coerceIn(0, delay / 5)).coerceAtMost(5_000L))
            }
        }
    }
    fun terminated(value: T, now: Long) {
        val key = active.entries.firstOrNull { it.value === value }?.key ?: return
        active.remove(key)?.let(close)
        retries[key] = Retry(1, now + 500)
    }
    fun remaining(now: Long): Long? = retries.values.minOfOrNull { (it.at - now).coerceAtLeast(1L) }
    fun clear() { active.values.forEach(close); active.clear(); retries.clear() }
}
