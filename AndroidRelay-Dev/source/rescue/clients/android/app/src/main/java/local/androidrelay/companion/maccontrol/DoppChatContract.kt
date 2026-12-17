package local.androidrelay.companion.maccontrol

import java.util.UUID

data class DoppChatQuery(val cursor: String? = null, val question: String? = null) {
    fun valid(): Boolean {
        if (cursor != null && runCatching { UUID.fromString(cursor) }.isFailure) return false
        return question == null || (cursor != null && question.isNotBlank() && question.toByteArray().size <= 16_384)
    }
}

data class DoppChatLine(val speaker: String, val text: String)
data class DoppChatPage(val cursor: String, val provider: String, val working: Boolean, val lines: List<DoppChatLine>?)
