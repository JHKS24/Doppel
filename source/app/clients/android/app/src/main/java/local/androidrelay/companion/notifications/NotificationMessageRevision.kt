package local.androidrelay.companion.notifications

internal object NotificationMessageRevision {
    data class Message(val text: String, val timestamp: Long, val senderName: String?,
        val senderKey: String?, val senderUri: String?, val own: Boolean = senderName.isNullOrEmpty())

    fun own(name: CharSequence?, key: String?, uri: String?, myKey: String?, myUri: String?): Boolean =
        name.isNullOrEmpty() || !myKey.isNullOrEmpty() && key == myKey || !myUri.isNullOrEmpty() && uri == myUri

    fun incoming(messages: List<Message>): String? = messages.lastOrNull { !it.own }?.let {
        listOf(it.timestamp, it.senderKey.orEmpty(), it.senderName.orEmpty(), it.text).joinToString("\u0000")
    }

    fun appendTo(content: StringBuilder, messages: List<Message>, postedAt: Long,
        body: String, systemRedactedText: String?, bigText: CharSequence? = null, lines: Array<out CharSequence?>? = null) {
        val expanded = NotificationDetails.expandedBody(body, messages, bigText, lines)
        if (messages.isEmpty()) {
            if (!bigText.isNullOrBlank() || !lines.isNullOrEmpty()) {
                val summary = NotificationMetadata.text(body, 4096)
                if (summary != expanded) content.append(summary).append('\u0000')
            }
            content.append(expanded)
            return
        }
        content.append(NotificationMetadata.text(body, 4096))
        val only = messages.singleOrNull()
        val systemPlaceholder = !systemRedactedText.isNullOrEmpty() && body == systemRedactedText &&
            only?.text == systemRedactedText && only.senderName.isNullOrEmpty() &&
            only.senderKey.isNullOrEmpty() && only.senderUri.isNullOrEmpty()
        messages.forEach {
            content.append('\u0000')
            content.append(if (systemPlaceholder) postedAt else it.timestamp)
            content.append(':')
        }
        content.append(expanded)
    }
}
