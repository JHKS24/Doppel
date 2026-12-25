package local.androidrelay.companion.notifications

object NotificationExpansion {
    private val whitespace = Regex("\\s+")

    fun hasAdditionalContent(summary: String, expanded: String, hasImage: Boolean): Boolean {
        fun normalized(value: String) = value.trim().replace(whitespace, " ")
        val detail = normalized(expanded)
        return hasImage || (detail.isNotEmpty() && detail != normalized(summary))
    }
}
