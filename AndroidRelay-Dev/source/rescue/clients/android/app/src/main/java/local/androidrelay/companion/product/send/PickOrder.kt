package local.androidrelay.companion.product.send

internal class PickOrder<K>(chosen: Collection<K> = emptyList()) {
    private val places = LinkedHashMap<K, Int>()
    private var before: List<K> = emptyList()
    private var range: List<K> = emptyList()
    private var anchor: K? = null
    private var end: K? = null

    init { chosen.forEach(::add) }

    val size get() = places.size
    val all: List<K> get() = places.keys.toList()

    fun place(item: K) = places[item] ?: 0

    fun endRange() {
        anchor = null
        end = null
        range = emptyList()
        before = emptyList()
    }

    fun toggle(item: K) {
        endRange()
        if (item in places) write(all - item) else add(item)
    }

    fun clear() {
        endRange()
        places.clear()
    }

    fun keep(items: Collection<K>) {
        val known = items as? Set<K> ?: items.toHashSet()
        if (places.keys.any { it !in known }) write(all.filter { it in known })
        if (anchor !in known) endRange()
    }

    fun replace(items: List<K>) {
        endRange()
        write(items)
    }

    fun restore(items: List<K>) {
        items.forEach(::add)
        if (anchor != null) before = (before + items).distinct()
    }

    fun press(item: K, items: List<K>) {
        range = items
        if (anchor == null || anchor !in places || anchor !in items) anchor = item
        before = all
        end = null
        extend(item)
    }

    fun extend(item: K, items: List<K> = range): Boolean {
        if (item == end && items === range) return false
        range = items
        val from = range.indexOf(anchor ?: return false)
        val to = range.indexOf(item)
        if (from < 0 || to < 0) return false
        end = item
        val span = if (from <= to) range.subList(from, to + 1) else range.subList(to, from + 1).asReversed()
        write(before + span)
        return true
    }

    private fun add(item: K) { places.putIfAbsent(item, places.size + 1) }

    private fun write(items: List<K>) {
        places.clear()
        items.forEach(::add)
    }
}
