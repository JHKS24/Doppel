package local.androidrelay.companion.messages

internal class MmsDecodeCache<Key, Value : Any>(private val maximumBytes: Int, private val text: (Value) -> String) {
    private val entries = LinkedHashMap<Key, Value>(16, 0.75f, true)
    private var revision = -1L
    private var bytes = 0L
    private fun weight(value: Value) = 128L + text(value).length * 2L

    @Synchronized fun get(key: Key, currentRevision: Long): Value? {
        if (revision != currentRevision) {
            entries.clear(); bytes = 0; revision = currentRevision
        }
        return entries[key]
    }
    @Synchronized fun put(key: Key, value: Value, currentRevision: Long) {
        if (revision != currentRevision) return
        entries.remove(key)?.let { bytes -= weight(it) }
        val size = weight(value)
        if (size > maximumBytes) return
        val iterator = entries.iterator()
        while (bytes + size > maximumBytes && iterator.hasNext()) {
            bytes -= weight(iterator.next().value); iterator.remove()
        }
        entries[key] = value; bytes += size
    }
}
