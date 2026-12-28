package local.androidrelay.companion.maccontrol

import java.io.ByteArrayOutputStream
import java.util.UUID
import org.json.JSONArray
import org.json.JSONException

data class DoppChatQuery(val cursor: String? = null, val question: String? = null, val offset: Int? = null, val undo: String? = null) {
    fun valid(): Boolean {
        if (cursor != null && runCatching { UUID.fromString(cursor) }.isFailure) return false
        if (undo != null) return cursor != null && question == null && (offset ?: 0) == 0 && runCatching { UUID.fromString(undo) }.isSuccess
        if (offset != null && offset != 0) return offset > 0 && cursor != null && question == null
        return question == null || (cursor != null && question.isNotBlank() && question.toByteArray().size <= 16_384)
    }
}

data class DoppChatLine(val speaker: String, val text: String, val needsDecision: Boolean = false, val undo: String? = null)
data class DoppChatPage(val cursor: String, val provider: String, val working: Boolean, val lines: List<DoppChatLine>?,
    val fragment: ByteArray? = null, val more: Boolean = false)

internal fun doppLines(rows: JSONArray) = List(rows.length()) { index ->
    val line = rows.getJSONObject(index)
    DoppChatLine(line.getString("speaker"), line.getString("text"), line.optBoolean("needsDecision"),
        if (line.isNull("undo")) null else line.getString("undo"))
}

internal fun readDoppChat(query: DoppChatQuery, reply: (MacControlReply?) -> Unit,
    send: (DoppChatQuery, (MacControlReply?) -> Unit) -> Unit) {
    val bytes = ByteArrayOutputStream()
    fun read(request: DoppChatQuery) {
        send(request) { response ->
            val page = response?.dopp
            if (page?.fragment == null) {
                reply(response)
            } else if (bytes.size() > 0 && request.cursor != page.cursor) {
                reply(MacControlReply(false, MacControlRemoteError.STALE, null))
            } else {
                bytes.write(page.fragment)
                if (page.more) read(DoppChatQuery(cursor = page.cursor, offset = bytes.size()))
                else {
                    val lines = try { doppLines(JSONArray(bytes.toString("UTF-8"))) }
                    catch (_: JSONException) { null }
                    if (lines == null) reply(MacControlReply(false, MacControlRemoteError.INVALID_REQUEST, null))
                    else reply(response.copy(dopp = page.copy(lines = lines, fragment = null)))
                }
            }
        }
    }
    read(query.copy(offset = 0))
}
