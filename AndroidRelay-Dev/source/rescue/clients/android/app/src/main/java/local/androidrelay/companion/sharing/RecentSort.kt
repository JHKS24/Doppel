package local.androidrelay.companion.sharing

data class RecentOrderKey(val id: String, val name: String, val modified: Long, val created: Long?, val directory: Boolean)

object RecentSort {
    fun compare(a: RecentOrderKey, b: RecentOrderKey, field: String, descending: Boolean): Int {
        require(field in setOf("name", "modified", "created")) { "unsupported" }
        if (a.directory != b.directory) return if (a.directory) -1 else 1
        val difference = when (field) {
            "name" -> a.name.compareTo(b.name, ignoreCase = true)
            "modified" -> a.modified.compareTo(b.modified)
            else -> {
                if ((a.created == null) != (b.created == null)) return if (a.created == null) 1 else -1
                (a.created ?: 0).compareTo(b.created ?: 0)
            }
        }
        if (difference != 0) return if (descending) -difference else difference
        return a.id.compareTo(b.id)
    }
}
