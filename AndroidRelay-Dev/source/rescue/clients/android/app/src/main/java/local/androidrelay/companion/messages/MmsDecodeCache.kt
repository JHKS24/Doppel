package local.androidrelay.companion.messages

internal class MmsDecodeCache<Key>(private val maximumBytes: Int) {
    private val entries = LinkedHashMap<Key, String>(16, 0.75f, true)
    private var revision = -1L
    private var bytes = 0L
    private fun weight(value: String) = 128L + value.length * 2L

    @Synchronized fun get(key: Key, currentRevision: Long): String? {
        if (revision != currentRevision) {
            entries.clear(); bytes = 0; revision = currentRevision
        }
        return entries[key]
    }
    @Synchronized fun put(key: Key, value: String, currentRevision: Long) {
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
