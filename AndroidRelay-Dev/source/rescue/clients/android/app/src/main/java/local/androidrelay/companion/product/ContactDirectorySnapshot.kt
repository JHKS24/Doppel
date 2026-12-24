package local.androidrelay.companion.product

internal class ContactDirectorySnapshot<T>(private val bytes: (T) -> Int) {
    private var revision: Long? = null
    private var entries: List<T> = emptyList()
    data class Page<T>(val revision: Long, val entries: List<T>, val next: Int?)
    @Synchronized fun page(currentRevision: Long, expectedRevision: Long?, offset: Int, read: () -> List<T>): Page<T> {
        require(offset >= 0) { "size" }
        if (offset == 0 && revision != currentRevision) {
            val values = read()
            require(values.sumOf { bytes(it).toLong() } <= 8_388_608) { "size" }
            entries = values.toList(); revision = currentRevision
        }
        check(revision == currentRevision && (offset == 0 || expectedRevision == revision)) { "source_changed" }
        require(offset <= entries.size) { "size" }
        val values = mutableListOf<T>(); var size = 1024; var position = offset
        while (position < entries.size && values.size < 500) {
            val item = entries[position]; val cost = bytes(item) + 1
            if (size + cost > 704 * 1024) break
            size += cost; values.add(item); position++
        }
        check(position > offset || position == entries.size) { "size" }
        return Page(revision!!, values, position.takeIf { it < entries.size })
    }
    @Synchronized fun clear() { revision = null; entries = emptyList() }
}
