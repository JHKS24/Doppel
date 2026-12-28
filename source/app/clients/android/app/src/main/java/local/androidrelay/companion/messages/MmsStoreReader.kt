package local.androidrelay.companion.messages

import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.OperationCanceledException
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayPageRead
import local.androidrelay.companion.relay.RelayRefusal
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.nio.charset.Charset
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ExecutionException
import java.util.concurrent.Future
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal fun messageMediaType(mime: String) = mime.substringBefore(';').trim().lowercase()

internal fun messageAttachmentLabel(type: String): String = local.androidrelay.companion.UiText.text(when {
    type.startsWith("image/") -> "사진"
    type.startsWith("video/") -> "동영상"
    type.startsWith("audio/") -> "오디오"
    else -> "파일"
})

object MmsStoreReader {
    data class Row(val id: String, val thread: String, val date: Long, val outgoing: Boolean, val read: Boolean,
                   val subscription: Int?, val box: Int = if (outgoing) 2 else 1, val subject: String = "") {
        internal val addressUri get() = "content://mms/$id/addr"
        internal val addressType get() = if (outgoing) "151" else "137"
    }
    internal data class Latest(val id: String, val date: Long, val subject: String = "")
    private val previews = MmsDecodeCache<Latest, MessagePreview>(1024 * 1024) { it.text }
    private val messages = MmsDecodeCache<Row, String>(8 * 1024 * 1024) { it }
    private val partColumns = arrayOf("_id", "ct", "name", "cl", "text", "chset", "_data", "cd")
    internal const val MESSAGE_BATCH_SIZE = 100
    private const val ADDRESS_BATCH_SIZE = 20
    private const val ADDRESS_READERS = 8
    private val addressReaders = ThreadPoolExecutor(ADDRESS_READERS, ADDRESS_READERS, 30, TimeUnit.SECONDS,
        ArrayBlockingQueue(32), { task -> Thread(task, "mms-address").apply { isDaemon = true } },
        ThreadPoolExecutor.CallerRunsPolicy()).apply { allowCoreThreadTimeOut(true) }

    internal fun latest(thread: String, read: local.androidrelay.companion.relay.RelayPageRead,
                        provider: MessageProviderQuery, rowRead: () -> Unit): Latest? {
        numeric(thread)
        val cursor = provider.query("content://mms", arrayOf("_id", "date", "sub", "sub_cs"), "thread_id = ?", arrayOf(thread),
            "date DESC, _id DESC", read) ?: error("unavailable")
        return cursor.use { c ->
            if (!c.moveToFirst()) null else {
                read.check(); rowRead()
                val seconds = c.getLong(1)
                require(seconds in 0..Long.MAX_VALUE / 1000) { "invalid" }
                Latest(c.getLong(0).toString(), seconds * 1000, subject(c.getString(2), if (c.isNull(3)) 0 else c.getInt(3)))
            }
        }
    }

    internal fun preview(context: Context, latest: Latest, read: local.androidrelay.companion.relay.RelayPageRead,
                         provider: MessageProviderQuery, rowRead: () -> Unit): MessagePreview {
        val revision = local.androidrelay.companion.product.ProductSignals.messageRevision()
        previews.get(latest, revision)?.let { return it }
        val text = StringBuilder()
        var partial = false
        var attachment: String? = null
        provider.query("content://mms/part", arrayOf("_id", "ct", "text", "chset", "_data", "cd"), "mid = ?",
            arrayOf(latest.id), "seq ASC, _id ASC", read)?.use { c ->
            var count = 0
            while (count < 32 && c.moveToNext()) {
                read.check(); rowRead(); count++
                val type = messageMediaType(c.getString(1).orEmpty())
                val bodyText = isBodyText(type, c.getString(5))
                if (bodyText && text.length < 2000) {
                    try {
                    val decoded = if (!c.isNull(2)) c.getString(2).orEmpty() else {
                        provider.openPart(context, c.getLong(0).toString())?.use {
                            val prefix = it.let { stream ->
                                val bytes = ByteArrayOutputStream(); val buffer = ByteArray(4096)
                                while (bytes.size() < 32_768) {
                                    read.check()
                                    val count = stream.read(buffer, 0, minOf(buffer.size, 32_768 - bytes.size()))
                                    if (count < 0) break
                                    bytes.write(buffer, 0, count)
                                }
                                if (bytes.size() == 32_768) partial = true
                                bytes.toByteArray()
                            }
                            decodedBytes(prefix, c.getInt(3))
                        } ?: error("unavailable")
                    }
                    val body = repairUtf8Latin1(decoded, c.getInt(3))
                    if (text.isNotEmpty()) text.append('\n')
                    text.append(body.take((2000 - text.length).coerceAtLeast(0)))
                    } catch (error: Exception) {
                        read.check()
                        if (error is SecurityException || error is android.os.OperationCanceledException ||
                            error is local.androidrelay.companion.relay.RelayRefusal) throw error
                        partial = true
                    }
                } else if (type.isNotEmpty() && type != "application/smil" && !bodyText && attachment == null) {
                    attachment = messageAttachmentLabel(type)
                }
            }
        } ?: error("unavailable")
        read.check()
        val body = excerpt(withSubject(latest.subject, text.toString()), limit = 2000)
        val result = if (body.isNotBlank()) MessagePreview(body)
            else MessagePreview.generated(attachment ?: local.androidrelay.companion.UiText.text("메시지"))
        if (!partial) previews.put(latest, result, revision)
        return result
    }

    fun rows(context: Context, thread: String? = null, limit: Int? = 500, read: local.androidrelay.companion.relay.RelayPageRead? = null): List<Row> {
        val result = mutableListOf<Row>()
        forEachRow(MessageProviderQuery.from(context), thread, limit, read) { result += it }
        return result
    }

    private fun forEachRow(provider: MessageProviderQuery, thread: String?, limit: Int?, read: RelayPageRead?, consume: (Row) -> Unit) {
        if (thread != null) numeric(thread)
        provider.query("content://mms",
            arrayOf("_id", "thread_id", "date", "msg_box", "read", "sub_id", "sub", "sub_cs"),
            if (thread == null) null else "thread_id = ?", thread?.let { arrayOf(it) }, "date DESC", read)?.use { c ->
            var count = 0
            while (c.moveToNext() && (limit == null || count++ < limit)) { read?.check(); consume(Row(c.getLong(0).toString(), c.getLong(1).toString(),
                c.getLong(2) * 1000, c.getInt(3) != 1, c.getInt(4) != 0, if (c.isNull(5)) null else c.getInt(5), c.getInt(3),
                subject(c.getString(6), c.getInt(7)))) }
        } ?: error("unavailable")
    }

    private data class Decoded(val row: Row, val value: JSONObject, val needsAddress: Boolean)
    private data class Pending(val items: List<Decoded>, val revision: Long, val addresses: Future<Map<String, String>>?) {
        fun confirmed(): Map<String, String> = try {
            addresses?.get().orEmpty()
        } catch (error: ExecutionException) {
            throw error.cause ?: error
        }
    }

    internal fun forEachMessage(context: Context, thread: String?, search: String?, read: RelayPageRead,
                                provider: MessageProviderQuery, people: (String) -> List<String>?, consume: (Row, JSONObject) -> Unit) {
        val window = ArrayList<Row>(MESSAGE_BATCH_SIZE)
        val pending = ArrayDeque<Pending>()
        fun emit() {
            read.check()
            val batch = pending.removeFirst()
            val confirmed = batch.confirmed()
            for ((row, value, needsAddress) in batch.items) {
                read.check()
                if (needsAddress) finish(row, value, confirmed[row.id] ?: address(provider, row, read), batch.revision)
                consume(row, value)
            }
        }
        fun flush() {
            if (window.isEmpty()) return
            read.check()
            val revision = ProductSignals.messageRevision()
            val decoded = decodeWindow(context, window, search, read, provider, revision)
            for (group in decoded.chunked(ADDRESS_BATCH_SIZE)) {
                read.check()
                val job = confirmAddresses(group, people, provider, read)
                pending += Pending(group, revision, job)
                if (pending.size > ADDRESS_READERS || pending.first().addresses == null) emit()
            }
            window.clear()
        }
        try {
            forEachRow(provider, thread, null, read) { row ->
                window += row
                if (window.size == MESSAGE_BATCH_SIZE) flush()
            }
            read.check()
            flush()
            while (pending.isNotEmpty()) emit()
        } finally {
            pending.forEach { it.addresses?.cancel(false) }
        }
    }

    private fun decodeWindow(context: Context, rows: List<Row>, search: String?, read: RelayPageRead,
                             provider: MessageProviderQuery, revision: Long): List<Decoded> {
        val cached = rows.map { messages.get(it, revision) }
        val missing = rows.filterIndexed { index, _ -> cached[index] == null }
        val parts = if (missing.isEmpty()) emptyMap() else batchParts(context, missing, search, read, provider)
        return rows.mapIndexedNotNull { index, row ->
            read.check()
            val stored = cached[index]
            val value = if (stored != null) JSONObject(stored) else
                (parts?.getValue(row.id) ?: singleParts(context, row, search, read, provider)).message(row, search)
            if (search != null && !value.getString("body").contains(search, ignoreCase = true)) return@mapIndexedNotNull null
            if (stored == null && parts == null) finish(row, value, address(provider, row, read), revision)
            Decoded(row, value, stored == null && parts != null)
        }
    }

    private fun confirmAddresses(group: List<Decoded>, people: (String) -> List<String>?,
                                 provider: MessageProviderQuery, read: RelayPageRead): Future<Map<String, String>>? {
        val expected = group.mapNotNull { item ->
            if (!item.needsAddress) return@mapNotNull null
            val peer = people(item.row.thread)?.singleOrNull() ?: return@mapNotNull null
            if (peer == "insert-address-token") null else item.row to peer
        }
        if (expected.isEmpty()) return null
        return addressReaders.submit<Map<String, String>> {
            read.check()
            try {
                provider.confirmMmsAddresses(expected, read)
            } catch (error: Exception) {
                rethrowReadFailure(error)
                emptyMap()
            }
        }
    }

    fun message(context: Context, row: Row, read: RelayPageRead? = null, search: String? = null): JSONObject {
        val revision = ProductSignals.messageRevision()
        messages.get(row, revision)?.let { return JSONObject(it) }
        val provider = MessageProviderQuery.from(context)
        val value = singleParts(context, row, search, read, provider).message(row, search)
        finish(row, value, address(provider, row, read), revision)
        return value
    }

    private fun finish(row: Row, value: JSONObject, address: String?, revision: Long) {
        value.put("address", address.orEmpty())
        if (address != null && !value.getBoolean("partial")) messages.put(row, value.toString(), revision)
    }

    private fun batchParts(context: Context, rows: List<Row>, search: String?, read: RelayPageRead,
                           provider: MessageProviderQuery): Map<String, Parts>? {
        val parts = rows.associate { it.id to Parts() }
        return try {
            provider.query("content://mms/part", partColumns + "mid", "mid IN (${parts.keys.joinToString(",") { "?" }})",
                parts.keys.toTypedArray(), "seq ASC", read)?.use { c ->
                while (c.moveToNext()) {
                    read.check()
                    val mid = c.getLong(partColumns.size).toString()
                    parts.getValue(mid).add(context, provider, c, mid, search, read)
                }
                parts
            }
        } catch (error: Exception) {
            rethrowReadFailure(error)
            null
        }
    }

    private fun singleParts(context: Context, row: Row, search: String?, read: RelayPageRead?,
                            provider: MessageProviderQuery): Parts {
        val parts = Parts()
        try {
            provider.query("content://mms/part", partColumns, "mid = ?", arrayOf(row.id), "seq ASC", read)?.use { c ->
                while (c.moveToNext()) {
                    read?.check()
                    if (!parts.add(context, provider, c, row.id, search, read)) break
                }
            } ?: run { parts.partial = true }
        } catch (error: Exception) {
            rethrowReadFailure(error)
            parts.partial = true
        }
        return parts
    }

    private fun rethrowReadFailure(error: Exception) {
        if (error is SecurityException || error is OperationCanceledException || error is RelayRefusal) throw error
    }

    private class Parts {
        private val text = StringBuilder()
        private val attachments = JSONArray()
        private var remainingParts = 32
        var partial = false

        fun add(context: Context, provider: MessageProviderQuery, c: Cursor, mid: String, search: String?, read: RelayPageRead?): Boolean {
            if (remainingParts == 0) {
                partial = true
                return false
            }
            remainingParts--
            val id: String
            val mime: String
            try {
                id = c.getLong(0).toString()
                mime = c.getString(1).orEmpty()
            } catch (error: Exception) {
                rethrowReadFailure(error)
                remainingParts = 0
                partial = true
                return false
            }
            try {
                val type = messageMediaType(mime)
                if (isBodyText(type, c.getString(7))) {
                    val decoded = if (!c.isNull(4)) c.getString(4).orEmpty() else {
                        provider.openPart(context, id)?.use {
                            decodedBytes(readBounded(it, MmsTransferStore.MAX_BYTES) { read?.check() }, c.getInt(5))
                        } ?: error("unavailable")
                    }
                    val body = repairUtf8Latin1(decoded, c.getInt(5))
                    if (text.isNotEmpty()) text.append('\n')
                    val remaining = (10_000 - text.length).coerceAtLeast(0)
                    if (body.length > remaining) partial = true
                    if (search != null && body.length > remaining) {
                        val hit = body.indexOf(search, ignoreCase = true)
                        if (hit >= 0 && hit + search.length > remaining) {
                            text.clear().append(body, hit, minOf(body.length, hit + 10_000))
                            return true
                        }
                    }
                    text.append(body.take(remaining))
                } else if (type.isNotEmpty() && type != "application/smil") {
                    attachments.put(JSONObject().put("id", "mms-$mid-$id")
                        .put("name", safeName(c.getString(2) ?: c.getString(3), id, mime)).put("mime", type.take(128)))
                }
            } catch (error: Exception) {
                rethrowReadFailure(error)
                partial = true
                attachments.put(JSONObject().put("id", "mms-$mid-$id").put("name", "MMS-$id").put("mime", messageMediaType(mime).take(128)).put("unavailable", true))
            }
            return true
        }

        fun message(row: Row, search: String?): JSONObject {
            val body = withSubject(row.subject, text.toString())
            if (body.length > 10_000) partial = true
            return JSONObject().put("partial", partial).put("id", "mms-${row.id}").put("threadID", row.thread)
                .put("address", "").put("body", excerpt(body, search))
                .put("sentAtEpochMilliseconds", row.date).put("isOutgoing", row.outgoing)
                .put("isUnread", !row.outgoing && !row.read)
                .put("kind", "mms").put("subscriptionID", row.subscription).put("attachments", attachments)
        }
    }

    internal fun excerpt(text: String, search: String? = null, limit: Int = 10_000): String {
        val start = if (text.length > limit && search != null)
            text.indexOf(search, ignoreCase = true).takeIf { it >= 0 && it + search.length > limit } ?: 0 else 0
        return text.substring(start, minOf(text.length, start + limit)).dropLastWhile { it.isHighSurrogate() }
    }

    internal fun subject(value: String?, mib: Int): String {
        val text = value ?: return ""
        if (text.any { it.code > 255 } || text.none { it.code >= 128 }) return text.trim()
        return (runCatching { strictText(text.toByteArray(Charsets.ISO_8859_1), charset(mib)) }.getOrNull() ?: text).trim()
    }

    internal fun withSubject(subject: String, body: String): String = when {
        subject.isBlank() || body.startsWith(subject) -> body
        body.isBlank() -> subject
        else -> "$subject\n$body"
    }

    private fun address(provider: MessageProviderQuery, row: Row, read: RelayPageRead?): String? = try {
        provider.query(row.addressUri, arrayOf("address", "type"), "type = ?", arrayOf(row.addressType), null, read)?.use { c ->
            val addresses = mutableListOf<String>()
            while (c.moveToNext() && addresses.size < 20) {
                read?.check()
                val address = c.getString(0).orEmpty()
                if (address.isNotBlank() && address != "insert-address-token") addresses += address.take(120)
            }
            addresses.joinToString(", ")
        }
    } catch (error: Exception) {
        rethrowReadFailure(error)
        null
    }

    private fun isBodyText(type: String, disposition: String?) =
        type == "text/plain" && !disposition?.substringBefore(';')?.trim().equals("attachment", ignoreCase = true)

    fun attachment(context: Context, id: String): Triple<ByteArray, String, String> {
        val parts = id.split('-'); require(parts.size == 3 && parts[0] == "mms")
        numeric(parts[1]); numeric(parts[2])
        return context.contentResolver.query(Uri.parse("content://mms/part"), arrayOf("ct", "name", "cl", "text", "chset", "_data"),
            "_id = ? AND mid = ?", arrayOf(parts[2], parts[1]), null)?.use { c ->
            check(c.moveToFirst()) { "unavailable" }
            val mime = c.getString(0).orEmpty()
            val type = messageMediaType(mime)
            check(type.isNotEmpty() && type != "application/smil")
            val bytes = if (type == "text/plain" && !c.isNull(3) && c.isNull(5)) {
                repairUtf8Latin1(c.getString(3), c.getInt(4)).toByteArray()
                    .also { check(it.size <= MmsTransferStore.MAX_BYTES) { "size" } }
            } else context.contentResolver.openInputStream(partURI(parts[2]))?.use { readBounded(it, MmsTransferStore.MAX_BYTES) }
                ?: error("unavailable")
            Triple(bytes, safeName(c.getString(1) ?: c.getString(2), parts[2], mime), type)
        } ?: error("unavailable")
    }

    fun readBounded(input: InputStream, limit: Int, checkRead: () -> Unit = {}): ByteArray {
        val output = ByteArrayOutputStream()
        val bytes = ByteArray(32_768)
        while (true) {
            checkRead()
            val count = input.read(bytes); if (count < 0) break
            check(output.size().toLong() + count <= limit) { "size" }
            output.write(bytes, 0, count)
        }
        return output.toByteArray()
    }
    private fun partURI(id: String) = Uri.parse("content://mms/part/$id")
    private fun numeric(value: String) { require(value.matches(Regex("[0-9]{1,18}"))) }
    private fun charset(value: Int): Charset = when (value) {
        3 -> Charsets.US_ASCII
        in 4..13 -> Charset.forName("ISO-8859-${value - 3}")
        17 -> Charset.forName("Shift_JIS")
        18 -> Charset.forName("EUC-JP")
        36, 38 -> Charset.forName("EUC-KR")
        37 -> Charset.forName("ISO-2022-KR")
        39 -> Charset.forName("ISO-2022-JP")
        40 -> Charset.forName("ISO-2022-JP-2")
        104 -> Charset.forName("ISO-2022-CN")
        105 -> Charset.forName("ISO-2022-CN-EXT")
        106 -> Charsets.UTF_8
        in 109..112 -> Charset.forName("ISO-8859-${value - 96}")
        113 -> Charset.forName("GBK")
        114 -> Charset.forName("GB18030")
        1000, 1013 -> Charsets.UTF_16BE
        1011 -> Charset.forName("SCSU")
        1012 -> Charset.forName("UTF-7")
        1014 -> Charsets.UTF_16LE
        1015 -> Charsets.UTF_16
        1016 -> Charset.forName("CESU-8")
        1017 -> Charset.forName("UTF-32")
        1018 -> Charset.forName("UTF-32BE")
        1019 -> Charset.forName("UTF-32LE")
        1020 -> Charset.forName("BOCU-1")
        2025 -> Charset.forName("GB2312")
        2026 -> Charset.forName("Big5")
        2027 -> Charset.forName("macintosh")
        2051 -> Charset.forName("cp864")
        2084 -> Charset.forName("KOI8-R")
        2085 -> Charset.forName("HZ-GB-2312")
        2088 -> Charset.forName("KOI8-U")
        2101 -> Charset.forName("Big5-HKSCS")
        in 2250..2258 -> Charset.forName("windows-${value - 1000}")
        2259 -> Charset.forName("TIS-620")
        else -> Charsets.UTF_8
    }
    private fun strictText(bytes: ByteArray, charset: Charset): String? = try {
        charset.newDecoder().onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
            .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
            .decode(java.nio.ByteBuffer.wrap(bytes)).toString()
    } catch (_: java.nio.charset.CharacterCodingException) { null }

    private fun decodedBytes(bytes: ByteArray, mib: Int): String {
        val declared = if (mib == 1000 && bytes.size >= 2 &&
            ((bytes[0] == (-2).toByte() && bytes[1] == (-1).toByte()) ||
                (bytes[0] == (-1).toByte() && bytes[1] == (-2).toByte()))) Charsets.UTF_16 else charset(mib)
        val utf8 = strictText(bytes, Charsets.UTF_8)
        return strictText(bytes, declared) ?: utf8 ?: String(bytes, declared)
    }

    private fun repairUtf8Latin1(text: String, mib: Int): String {
        if (mib !in listOf(0, 4, 106) || text.any { it.code > 255 } || text.none { it.code >= 128 }) return text
        val recovered = strictText(text.toByteArray(Charsets.ISO_8859_1), Charsets.UTF_8) ?: return text
        return recovered.takeIf { '\ufffd' !in it && it.any { char -> char in '\uac00'..'\ud7a3' } } ?: text
    }
    internal fun safeName(value: String?, id: String, mime: String): String {
        val clean = value.orEmpty().filter { it.code >= 32 && it.code != 127 && it !in "/\\:" }
        val name = if (clean.length <= 60) clean else
            clean.take(39).dropLastWhile { it.isHighSurrogate() } + "_" + clean.takeLast(20).dropWhile { it.isLowSurrogate() }
        return name.takeIf { it.isNotBlank() && it !in listOf(".", "..") }
            ?: "MMS-$id.${when (messageMediaType(mime)) { "image/jpeg" -> "jpg"; "image/png" -> "png"; "video/mp4" -> "mp4"; "text/plain" -> "txt"; else -> "bin" }}"
    }
}
