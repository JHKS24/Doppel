package local.androidrelay.companion.sharing

data class RecentOrderKey(val id: String, val name: String, val modified: Long, val created: Long?, val directory: Boolean)

object RecentSort {
    fun compare(a: RecentOrderKey, b: RecentOrderKey, field: String, descending: Boolean): Int {
        require(field in setOf("name", "modified", "created")) { "unsupported" }
        if (a.directory != b.directory) return if (a.directory) -1 else 1
        val difference = when (field) {
            "name" -> compareNames(a.name, b.name)
            "modified" -> a.modified.compareTo(b.modified)
            else -> {
                if ((a.created == null) != (b.created == null)) return if (a.created == null) 1 else -1
                (a.created ?: 0).compareTo(b.created ?: 0)
            }
        }
        if (difference != 0) return if (descending) -difference else difference
        return a.id.compareTo(b.id)
    }

    private fun compareNames(a: String, b: String): Int {
        var i = 0
        var j = 0
        while (i < a.length && j < b.length) {
            if (a[i] in '0'..'9' && b[j] in '0'..'9') {
                while (i < a.length && a[i] == '0') i++
                while (j < b.length && b[j] == '0') j++
                val left = i
                val right = j
                while (i < a.length && a[i] in '0'..'9') i++
                while (j < b.length && b[j] in '0'..'9') j++
                val length = (i - left).compareTo(j - right)
                if (length != 0) return length
                for (k in 0 until i - left) {
                    val digit = a[left + k].compareTo(b[right + k])
                    if (digit != 0) return digit
                }
            } else {
                val letter = a[i++].uppercaseChar().lowercaseChar().compareTo(b[j++].uppercaseChar().lowercaseChar())
                if (letter != 0) return letter
            }
        }
        return (a.length - i).compareTo(b.length - j)
    }
}
