package local.androidrelay.companion.messages

import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteException
import android.graphics.BitmapFactory
import android.net.Uri
import android.webkit.MimeTypeMap
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.FileManifest
import local.androidrelay.companion.product.SafeTransferStore
import local.androidrelay.companion.relay.RelayPageRead
import org.json.JSONArray
import org.json.JSONObject

internal object ChatStoreReader {
    const val AUTHORITY = "im"
    const val TEXTS = "content://im/chat"
    const val FILES = "content://im/ft"
    const val THREADS = "content://mms-sms/im-threads"
    const val TEXT_ID = "rcs-"
    const val FILE_ID = "rcsfile-"
    private const val OWNER = "com.android.providers.telephony"
    private const val MAX_BYTES = 32L * 1024 * 1024
    private const val SHOWN = 6
    private val EVENTS = setOf(1, 2, 3, 4, 8, 9, 10, 11, 12, 13)
    private val FLAGS = arrayOf("message_type", "hidden", "reserved", "secret_message")
    val readFilterColumns = setOf("type") + FLAGS
    val shownSelection = FLAGS.mapIndexed { index, column ->
        val test = if (index == 0) "NOT IN (${EVENTS.joinToString()})" else "= 0"
        "($column IS NULL OR $column $test)"
    }.joinToString(" AND ")
    val inventoryColumns = arrayOf("_id", "thread_id", "date", "type", "read") + FLAGS

    data class Latest(val id: String, val date: Long, val box: Int, val file: Boolean) {
        val messageID get() = (if (file) FILE_ID else TEXT_ID) + id
    }
    class Thread(val id: String, var recipients: String = "") {
        var latest: Latest? = null
        var unread = 0
        var incoming = 0L
        var outgoing = 0L
    }

    fun installed(context: Context): Boolean =
        context.packageManager.resolveContentProvider(AUTHORITY, 0)?.let { it.exported && it.packageName == OWNER } == true

    private fun open(provider: MessageProviderQuery, uri: String, columns: Array<String>, selection: String?,
                     args: Array<String>?, sort: String?, read: RelayPageRead?): Cursor? = try {
        provider.query(uri, columns, selection, args, sort, read)
    } catch (_: SQLiteException) { null } catch (_: IllegalArgumentException) { null }
      catch (_: UnsupportedOperationException) { null } catch (_: SecurityException) { null }

    private fun shown(cursor: Cursor, first: Int): Boolean = cursor.getInt(first) !in EVENTS &&
        (1 until FLAGS.size).all { cursor.getInt(first + it) == 0 }

    fun inventory(provider: MessageProviderQuery, read: RelayPageRead, checkRead: () -> Unit,
                  incomplete: () -> Unit): Map<String, Thread> {
        val threads = linkedMapOf<String, Thread>()
        for (file in listOf(false, true)) {
            checkRead()
            open(provider, if (file) FILES else TEXTS, inventoryColumns,
                null, null, null, read)?.use { c ->
                while (c.moveToNext()) {
                    checkRead()
                    val message = c.getLong(0); val thread = c.getLong(1); val date = c.getLong(2); val box = c.getInt(3)
                    if (message < 0 || thread !in 1..999_999_999_999_999_999L || date < 0 || box !in 1..2 || !shown(c, 5)) continue
                    val item = threads.getOrPut(thread.toString()) {
                        check((threads.size + 1) * 160L <= MAX_BYTES) { "size" }
                        Thread(thread.toString())
                    }
                    val previous = item.latest
                    if (previous == null || date >= previous.date) {
                        val next = Latest(message.toString(), date, box, file)
                        if (previous == null || date > previous.date ||
                            MessageThreadInventoryReader.messageIDOrder.compare(next.messageID, previous.messageID) > 0) item.latest = next
                    }
                    if (box == 1) {
                        if (c.getInt(4) == 0) item.unread++
                        item.incoming = maxOf(item.incoming, date)
                    } else item.outgoing = maxOf(item.outgoing, date)
                }
            } ?: incomplete()
        }
        if (threads.isEmpty()) return threads
        checkRead()
        open(provider, THREADS, arrayOf("normal_thread_id", "recipient_ids"), null, null, null, read)?.use { c ->
            while (c.moveToNext()) { checkRead(); threads[c.getLong(0).toString()]?.recipients = c.getString(1).orEmpty() }
        }
        return threads
    }

    fun recipients(thread: String, read: RelayPageRead?, provider: MessageProviderQuery): String? =
        open(provider, THREADS, arrayOf("recipient_ids"), "normal_thread_id = ?", arrayOf(thread), null, read)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }

    fun previews(latest: List<Latest>, provider: MessageProviderQuery, read: RelayPageRead, checkRead: () -> Unit): Map<Latest, MessagePreview> {
        val found = mutableMapOf<Latest, MessagePreview>()
        for ((file, items) in latest.groupBy { it.file }) for (batch in items.chunked(MessageThreadInventoryReader.BATCH_SIZE)) {
            checkRead()
            val byID = batch.associateBy { it.id }
            open(provider, if (file) FILES else TEXTS, arrayOf("_id", "content_type") + if (file) emptyArray() else arrayOf("body"),
                "_id IN (${batch.joinToString(",") { "?" }})", byID.keys.toTypedArray(), null, read)?.use { c ->
                while (c.moveToNext()) {
                    checkRead(); val item = byID[c.getLong(0).toString()] ?: continue
                    val mime = c.getString(1).orEmpty()
                    if (file) found[item] = MessagePreview.generated(messageAttachmentLabel(messageMediaType(mime)))
                    else {
                        val text = MmsStoreReader.excerpt(ChatCardText.read(mime, c.getString(2).orEmpty()), limit = 2000)
                        if (text.isNotBlank()) found[item] = MessagePreview(text)
                    }
                }
            }
        }
        return latest.associateWith { found[it] ?: MessagePreview.generated(UiText.text("메시지")) }
    }

    fun forEach(provider: MessageProviderQuery, thread: String?, text: String?, read: RelayPageRead,
                consume: (id: String, thread: String, box: Int, subscription: Int?, value: JSONObject) -> Unit): List<String> {
        val columns = arrayOf("_id", "thread_id", "address", "date", "type", "sub_id") + FLAGS + "read"
        val chosen = thread?.let { "thread_id = ?" }
        val pattern = text?.let { "%" + it.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%" }
        val words = pattern?.let { "(body LIKE ? ESCAPE '\\' OR content_type LIKE ?)" }
        fun value(c: Cursor, id: String, body: String, attachments: JSONArray, partial: Boolean = false) = JSONObject().put("id", id)
            .put("threadID", c.getLong(1).toString()).put("address", c.getString(2).orEmpty()).put("body", body)
            .put("sentAtEpochMilliseconds", c.getLong(3)).put("isOutgoing", c.getInt(4) != 1).put("kind", "rcs")
            .put("isUnread", c.getInt(4) == 1 && c.getInt(10) == 0)
            .put("partial", partial).put("attachments", attachments)
        val texts = open(provider, TEXTS, columns + arrayOf("content_type", "body"), listOfNotNull(chosen, words).joinToString(" AND ").ifBlank { null },
            (listOfNotNull(thread) + listOfNotNull(pattern, pattern?.let { "%json%" })).takeIf { it.isNotEmpty() }?.toTypedArray(),
            "date ASC", read)?.use { c ->
            while (c.moveToNext()) {
                read.check()
                if (c.getInt(4) !in 1..2 || !shown(c, SHOWN)) continue
                val body = ChatCardText.read(c.getString(11).orEmpty(), c.getString(12).orEmpty())
                if (text != null && !body.contains(text, ignoreCase = true)) continue
                val id = TEXT_ID + c.getLong(0)
                val excerpt = MmsStoreReader.excerpt(body, text)
                consume(id, c.getLong(1).toString(), c.getInt(4), if (c.isNull(5)) null else c.getInt(5),
                    value(c, id, excerpt.ifBlank { UiText.text("메시지") }, JSONArray(), partial = excerpt.length < body.length))
            }
        }
        if (text != null) return emptyList()
        val files = open(provider, FILES, columns + arrayOf("content_type", "file_name", "file_size"), chosen,
            thread?.let { arrayOf(it) }, "date ASC", read)?.use { c ->
            while (c.moveToNext()) {
                read.check()
                if (c.getInt(4) !in 1..2 || !shown(c, SHOWN)) continue
                val id = FILE_ID + c.getLong(0); val mime = c.getString(11).orEmpty()
                val file = JSONObject().put("id", id).put("name", name(c.getString(12), c.getLong(0), mime)).put("mime", messageMediaType(mime).take(128))
                if (c.getLong(13) > MmsTransferStore.MAX_BYTES) {
                    if (messageMediaType(mime).startsWith("image/")) file.put("thumbnailOnly", true)
                    else file.put("unavailable", true).put("unavailableReason", "size").put("fileTransfer", true)
                }
                consume(id, c.getLong(1).toString(), c.getInt(4), if (c.isNull(5)) null else c.getInt(5),
                    value(c, id, "", JSONArray().put(file)))
            }
        }
        return buildList {
            if (texts == null) add("text")
            if (files == null) add("file")
        }
    }

    private fun name(value: String?, id: Long, mime: String): String = MmsStoreReader.safeName(value, id.toString(), mime)

    fun stageAttachment(context: Context, id: String, store: SafeTransferStore): FileManifest {
        val row = id.removePrefix(FILE_ID)
        require(id.startsWith(FILE_ID) && row.matches(Regex("[0-9]{1,18}"))) { "invalid" }
        val resolver = context.contentResolver
        return resolver.query(Uri.parse(FILES), arrayOf("content_type", "file_name", "file_size") + FLAGS, "_id = ?", arrayOf(row), null)?.use { c ->
            check(c.moveToFirst() && shown(c, 3)) { "unavailable" }
            val mime = c.getString(0).orEmpty()
            val type = messageMediaType(mime)
            check(type.isNotEmpty()) { "unavailable" }
            val large = c.getLong(2) > MmsTransferStore.MAX_BYTES
            val filename = name(c.getString(1), row.toLong(), mime)
            if (large && !type.startsWith("image/")) {
                val original = Uri.parse("content://$AUTHORITY/ft_original/$row")
                return@use resolver.openInputStream(original)?.use { store.stage(filename, type, it) } ?: error("unavailable")
            }
            val source = Uri.parse("content://$AUTHORITY/${if (large) "ft_thumbnail" else "ft_original"}/$row")
            val bytes = resolver.openInputStream(source)?.use { MmsStoreReader.readBounded(it, MmsTransferStore.MAX_BYTES) } ?: error("unavailable")
            check(bytes.isNotEmpty()) { "unavailable" }
            if (!large) return@use store.stage(filename, type, bytes.inputStream())
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            val previewMime = bounds.outMimeType ?: "application/octet-stream"
            val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(previewMime) ?: "bin"
            store.stage(filename.substringBeforeLast('.') + "." + extension, previewMime, bytes.inputStream())
        } ?: error("unavailable")
    }
}
