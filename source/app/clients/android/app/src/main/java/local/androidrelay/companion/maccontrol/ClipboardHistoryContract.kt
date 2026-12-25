package local.androidrelay.companion.maccontrol

import java.io.ByteArrayOutputStream
import java.util.Base64
import java.util.UUID
import org.json.JSONObject

data class ClipboardHistoryQuery(val operation: Operation, val cursor: String? = null, val id: String? = null,
    val offset: Int? = null, val pixels: Int? = null) {
    enum class Operation(val wire: String) {
        LIST("list"), TEXT("text"), IMAGE("image"), TO_PHONE("toPhone"), TO_MAC("toMac"), PIN("pin"), UNPIN("unpin"), DELETE("delete")
    }

    fun valid(): Boolean {
        if (offset != null && offset < 0 || pixels != null && operation != Operation.IMAGE) return false
        return when (operation) {
            Operation.LIST -> id == null && (offset ?: 0) < MAX_ROWS && (if (cursor == null) (offset ?: 0) == 0 else isID(cursor))
            Operation.TEXT -> cursor == null && isID(id)
            Operation.IMAGE -> cursor == null && isID(id) && pixels in PREVIEW_PIXELS
            else -> cursor == null && offset == null && isID(id)
        }
    }

    fun json(): JSONObject = JSONObject().put("operation", operation.wire).apply {
        cursor?.let { put("cursor", it) }
        id?.let { put("id", it) }
        offset?.let { put("offset", it) }
        pixels?.let { put("pixels", it) }
    }

    companion object {
        const val CAPABILITY = "clipboardHistoryV1"
        const val MAX_ROWS = 50
        const val MAX_LETTERS = 300
        const val MAX_ROW_TEXT_BYTES = 1_200
        const val MAX_PIECE_BYTES = 32_740
        const val MAX_ITEM_BYTES = 4 * 1024 * 1024
        val PREVIEW_PIXELS = 64..1_600
        internal fun isID(value: String?) = value != null && runCatching { UUID.fromString(value) }.isSuccess
    }
}

data class ClipboardHistoryRow(val id: String, val image: Boolean, val fromPhone: Boolean, val at: Long, val pinned: Boolean,
    val size: Int, val text: String?)

class ClipboardHistoryPage(val cursor: String, val rows: List<ClipboardHistoryRow>? = null, val onPhone: String? = null,
    val piece: ByteArray? = null, val more: Boolean = false) {
    fun valid(): Boolean = ClipboardHistoryQuery.isID(cursor) && (rows == null || piece == null) &&
        (piece == null || piece.size in 1..ClipboardHistoryQuery.MAX_PIECE_BYTES) &&
        (rows == null || rows.size <= ClipboardHistoryQuery.MAX_ROWS && rows.map { it.id }.toSet().size == rows.size &&
            rows.all { ClipboardHistoryQuery.isID(it.id) && it.image == (it.text == null) && it.size > 0 &&
                (it.text?.toByteArray()?.size ?: 0) <= ClipboardHistoryQuery.MAX_ROW_TEXT_BYTES })

    companion object {
        fun decode(value: JSONObject): ClipboardHistoryPage {
            require(value.keys().asSequence().all { it in setOf("cursor", "rows", "onPhone", "piece", "more") })
            return ClipboardHistoryPage(value.getString("cursor").lowercase(),
                value.optJSONArray("rows")?.let { rows -> List(rows.length()) { row(rows.getJSONObject(it)) } },
                if (value.isNull("onPhone")) null else value.getString("onPhone"),
                if (value.isNull("piece")) null else Base64.getDecoder().decode(value.getString("piece")),
                value.optBoolean("more"))
        }

        private fun row(value: JSONObject): ClipboardHistoryRow {
            require(value.keys().asSequence().all { it in setOf("id", "kind", "origin", "at", "pinned", "size", "text") })
            val kind = value.getString("kind")
            require(kind == "text" || kind == "image")
            return ClipboardHistoryRow(value.getString("id"), kind == "image", value.getString("origin") == "phone", value.getLong("at"),
                value.getBoolean("pinned"), value.getInt("size"), if (value.isNull("text")) null else value.getString("text"))
        }
    }
}

internal object ClipboardHistoryReading {
    fun list(cursor: String?, reply: (MacControlReply?) -> Unit, send: (ClipboardHistoryQuery, (MacControlReply?) -> Unit) -> Unit) {
        val rows = mutableListOf<ClipboardHistoryRow>()
        fun read(query: ClipboardHistoryQuery) {
            send(query) { response ->
                val page = response?.clipboard
                when {
                    page?.rows == null -> reply(response)
                    rows.isNotEmpty() && query.cursor != page.cursor -> reply(MacControlReply(false, MacControlRemoteError.STALE, null))
                    else -> {
                        rows += page.rows
                        val whole = ClipboardHistoryPage(page.cursor, rows.toList(), page.onPhone)
                        when {
                            !whole.valid() || page.more && page.rows.isEmpty() -> reply(null)
                            page.more -> read(ClipboardHistoryQuery(ClipboardHistoryQuery.Operation.LIST, page.cursor, offset = rows.size))
                            else -> reply(response.copy(clipboard = whole))
                        }
                    }
                }
            }
        }
        read(ClipboardHistoryQuery(ClipboardHistoryQuery.Operation.LIST, cursor))
    }

    fun item(query: ClipboardHistoryQuery, reply: (ByteArray?, MacControlReply?) -> Unit,
        active: () -> Boolean = { true }, send: (ClipboardHistoryQuery, (MacControlReply?) -> Unit) -> Unit) {
        val bytes = ByteArrayOutputStream()
        fun read(offset: Int) {
            send(query.copy(offset = offset)) { response ->
                val page = response?.clipboard
                if (page?.piece == null || bytes.size() + page.piece.size > ClipboardHistoryQuery.MAX_ITEM_BYTES) reply(null, response)
                else if (active()) {
                    bytes.write(page.piece)
                    if (page.more) read(bytes.size()) else reply(bytes.toByteArray(), response)
                }
            }
        }
        read(0)
    }
}
