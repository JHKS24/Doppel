package local.androidrelay.companion.messages

import android.content.Context
import android.net.Uri
import android.provider.Telephony
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.nio.charset.Charset

object MmsStoreReader {
    data class Row(val id: String, val thread: String, val date: Long, val outgoing: Boolean, val read: Boolean, val subscription: Int?, val box: Int = if (outgoing) 2 else 1, val subject: String = "")
    internal data class Latest(val id: String, val date: Long, val subject: String = "")
    private val previews = MmsDecodeCache<Latest>(1024 * 1024)
    private val messages = MmsDecodeCache<Row>(8 * 1024 * 1024)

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
                         provider: MessageProviderQuery, rowRead: () -> Unit): String {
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
                val mime = c.getString(1).orEmpty()
                val bodyText = isBodyText(mime, c.getString(5))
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
                } else if (mime.isNotBlank() && mime != "application/smil" && !bodyText && attachment == null) {
                    attachment = local.androidrelay.companion.UiText.text(when {
                        mime.startsWith("image/") -> "사진"
                        mime.startsWith("video/") -> "동영상"
                        mime.startsWith("audio/") -> "오디오"
                        else -> "파일"
                    })
                }
            }
        } ?: error("unavailable")
        read.check()
        val result = excerpt(withSubject(latest.subject, text.toString()), limit = 2000).takeIf { it.isNotBlank() } ?: attachment ?: local.androidrelay.companion.UiText.text("메시지")
        if (!partial) previews.put(latest, result, revision)
        return result
    }

    fun rows(context: Context, thread: String? = null, limit: Int? = 500, read: local.androidrelay.companion.relay.RelayPageRead? = null): List<Row> {
        val result = mutableListOf<Row>()
        forEachRow(context, thread, limit, read) { result += it }
        return result
    }

    internal fun forEachRow(context: Context, thread: String?, limit: Int?, read: local.androidrelay.companion.relay.RelayPageRead?, consume: (Row) -> Unit) {
        if (thread != null) numeric(thread)
        context.contentResolver.query(Telephony.Mms.CONTENT_URI,
            arrayOf("_id", "thread_id", "date", "msg_box", "read", "sub_id", "sub", "sub_cs"),
            if (thread == null) null else "thread_id = ?", thread?.let { arrayOf(it) }, "date DESC", read?.cancellation)?.use { c ->
            var count = 0
            while (c.moveToNext() && (limit == null || count++ < limit)) { read?.check(); consume(Row(c.getLong(0).toString(), c.getLong(1).toString(),
                c.getLong(2) * 1000, c.getInt(3) != 1, c.getInt(4) != 0, if (c.isNull(5)) null else c.getInt(5), c.getInt(3),
                subject(c.getString(6), c.getInt(7)))) }
        } ?: error("unavailable")
    }

    fun message(context: Context, row: Row, read: local.androidrelay.companion.relay.RelayPageRead? = null, search: String? = null): JSONObject {
        val revision = local.androidrelay.companion.product.ProductSignals.messageRevision()
        messages.get(row, revision)?.let { return JSONObject(it) }
        val text = StringBuilder()
        val attachments = JSONArray()
        var partial = false
        try {
        context.contentResolver.query(Uri.parse("content://mms/part"),
            arrayOf("_id", "ct", "name", "cl", "text", "chset", "_data", "cd"), "mid = ?", arrayOf(row.id), "seq ASC", read?.cancellation)?.use { c ->
            var count = 0
            while (c.moveToNext() && count++ < 32) {
                read?.check()
                val id = c.getLong(0).toString()
                val mime = c.getString(1).orEmpty()
                try {
                if (isBodyText(mime, c.getString(7))) {
                    val decoded = if (!c.isNull(4)) c.getString(4).orEmpty() else {
                        context.contentResolver.openInputStream(partURI(id))?.use {
                            decodedBytes(readBounded(it, 32_768) { read?.check() }, c.getInt(5))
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
                            continue
                        }
                    }
                    text.append(body.take(remaining))
                } else if (mime.isNotBlank() && mime != "application/smil") {
                    attachments.put(JSONObject().put("id", "mms-${row.id}-$id")
                        .put("name", safeName(c.getString(2) ?: c.getString(3), id, mime)).put("mime", mime.take(128)))
                }
                } catch (error: Exception) {
                    if (error is SecurityException || error is android.os.OperationCanceledException) throw error
                    partial = true
                    attachments.put(JSONObject().put("id", "mms-${row.id}-$id").put("name", "MMS-$id").put("mime", mime.take(128)).put("unavailable", true))
                }
            }
            if (count > 32) partial = true
        } ?: run { partial = true }
        } catch (error: Exception) { if (error is SecurityException || error is android.os.OperationCanceledException) throw error; partial = true }
        val body = withSubject(row.subject, text.toString())
        if (body.length > 10_000) partial = true
        val result = JSONObject().put("partial", partial).put("id", "mms-${row.id}").put("threadID", row.thread)
            .put("address", runCatching { address(context, row, read) }.getOrElse { if (it is SecurityException || it is android.os.OperationCanceledException) throw it; "" }).put("body", excerpt(body, search))
            .put("sentAtEpochMilliseconds", row.date).put("isOutgoing", row.outgoing)
            .put("kind", "mms").put("subscriptionID", row.subscription).put("attachments", attachments)
        if (!partial) messages.put(row, result.toString(), revision)
        return result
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

    private fun address(context: Context, row: Row, read: local.androidrelay.companion.relay.RelayPageRead?): String {
        val addresses = mutableListOf<String>()
        context.contentResolver.query(Uri.parse("content://mms/${row.id}/addr"), arrayOf("address", "type"),
            "type = ?", arrayOf(if (row.outgoing) "151" else "137"), null, read?.cancellation)?.use { c ->
            while (c.moveToNext() && addresses.size < 20) {
                read?.check()
                val address = c.getString(0).orEmpty()
                if (address.isNotBlank() && address != "insert-address-token") addresses += address.take(120)
            }
        }
        return addresses.joinToString(", ")
    }

    private fun isBodyText(mime: String, disposition: String?) =
        mime == "text/plain" && !disposition?.substringBefore(';')?.trim().equals("attachment", ignoreCase = true)

    fun attachment(context: Context, id: String): Triple<ByteArray, String, String> {
        val parts = id.split('-'); require(parts.size == 3 && parts[0] == "mms")
        numeric(parts[1]); numeric(parts[2])
        return context.contentResolver.query(Uri.parse("content://mms/part"), arrayOf("ct", "name", "cl", "text", "chset", "_data"),
            "_id = ? AND mid = ?", arrayOf(parts[2], parts[1]), null)?.use { c ->
            check(c.moveToFirst()) { "unavailable" }
            val mime = c.getString(0).orEmpty(); check(mime.isNotBlank() && mime != "application/smil")
            val bytes = if (mime == "text/plain" && !c.isNull(3) && c.isNull(5)) {
                repairUtf8Latin1(c.getString(3), c.getInt(4)).toByteArray()
                    .also { check(it.size <= MmsTransferStore.MAX_BYTES) { "size" } }
            } else context.contentResolver.openInputStream(partURI(parts[2]))?.use { readBounded(it, MmsTransferStore.MAX_BYTES) }
                ?: error("unavailable")
            Triple(bytes, safeName(c.getString(1) ?: c.getString(2), parts[2], mime), mime)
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
            ?: "MMS-$id.${when(mime) { "image/jpeg" -> "jpg"; "image/png" -> "png"; "video/mp4" -> "mp4"; "text/plain" -> "txt"; else -> "bin" }}"
    }
}
