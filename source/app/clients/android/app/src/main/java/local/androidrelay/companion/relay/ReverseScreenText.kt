package local.androidrelay.companion.relay

internal object ReverseScreenText {
    const val CAPABILITY = "reverseScreenTextV1"
    const val MAX_UTF16 = 256
    const val MAX_UTF8 = 1024
    const val MAX_GRAPHEME_UTF16 = 20
    private val grapheme = java.util.regex.Pattern.compile("\\X")
    data class Admission(val wire: ReverseScreenInputDraft, val rejected: Boolean)
    fun committedParts(text: String): List<String>? {
        if (text.isEmpty() || text.length > MAX_UTF16 || text.toByteArray(Charsets.UTF_8).size > MAX_UTF8) return null
        val parts = mutableListOf<String>()
        var start = 0; var index = 0
        while (index < text.length) {
            if (text[index] in "\r\n\t") {
                if (index > start) parts.add(text.substring(start, index))
                val end = index + if (text[index] == '\r' && index + 1 < text.length && text[index + 1] == '\n') 2 else 1
                parts.add(text.substring(index, end)); index = end; start = end
            } else index++
        }
        if (start < text.length) parts.add(text.substring(start))
        return parts.takeIf { values -> values.all { it in listOf("\r", "\n", "\r\n", "\t") || valid(it) } }
    }
    fun admit(draft: ReverseScreenInputDraft, supported: Boolean): Admission {
        val rejected = draft.action == "text" && (!supported || draft.fields.keys != setOf("text") ||
            !valid(draft.fields["text"] as? String ?: ""))
        return Admission(if (rejected) ReverseScreenInputDraft(draft.generation, "cancel") else draft, rejected)
    }
    fun valid(text: String): Boolean {
        if (text.isEmpty() || text.length > MAX_UTF16) return false
        var index = 0
        while (index < text.length) {
            val unit = text[index]
            if (unit.code < 0x20 || unit.code in 0x7f..0x9f || Character.isLowSurrogate(unit)) return false
            if (Character.isHighSurrogate(unit)) {
                if (index + 1 == text.length || !Character.isLowSurrogate(text[index + 1])) return false
                index++
            }
            index++
        }
        if (text.toByteArray(Charsets.UTF_8).size > MAX_UTF8) return false
        val matches = grapheme.matcher(text)
        while (matches.find()) if (matches.end() - matches.start() > MAX_GRAPHEME_UTF16) return false
        return true
    }
}
