package local.androidrelay.companion.notifications

internal object NotificationMessageRevision {
    data class Message(val text: String, val timestamp: Long, val senderName: String?,
        val senderKey: String?, val senderUri: String?)

    fun appendTo(content: StringBuilder, messages: List<Message>, postedAt: Long,
        body: String, systemRedactedText: String?, bigText: CharSequence? = null, lines: Array<out CharSequence?>? = null) {
        if (messages.isEmpty()) {
            bigText?.takeIf { it.toString() != body }?.let { content.append('\u0000').append(NotificationMetadata.text(it, 20_000)) }
            lines?.forEach { content.append('\u0000').append(NotificationMetadata.text(it, 4096)) }
            return
        }
        val only = messages.singleOrNull()
        val systemPlaceholder = !systemRedactedText.isNullOrEmpty() && body == systemRedactedText &&
            only?.text == systemRedactedText && only.senderName.isNullOrEmpty() &&
            only.senderKey.isNullOrEmpty() && only.senderUri.isNullOrEmpty()
        messages.forEach {
            content.append('\u0000')
            content.append(if (systemPlaceholder) postedAt else it.timestamp)
            content.append(':').append(it.text)
        }
    }
}
