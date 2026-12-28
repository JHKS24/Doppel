package local.androidrelay.companion.messages

import local.androidrelay.companion.relay.RelayPageRead

internal object MessageThreadInventoryReader {
    const val BATCH_SIZE = 100
    private const val MAX_BYTES = 32 * 1024 * 1024
    val messageIDOrder = compareByDescending<String> { it.startsWith("mms-") }.thenBy { it.length }.thenBy { it }
    data class Latest(val id: String, val date: Long, val box: Int, val subject: String = "")
    class Thread {
        var sms: Latest? = null
        var mms: Latest? = null
        var unread = 0
        var incoming = 0L
        var outgoing = 0L
        var chat: ChatStoreReader.Latest? = null
        val chatWins: Boolean get() {
            val latest = chat ?: return false
            if (latest.date < (mms?.date ?: -1)) return false
            val text = sms ?: return true
            return latest.date > text.date || latest.date == text.date && messageIDOrder.compare(latest.messageID, text.id) > 0
        }
        val smsWins get() = sms != null && !chatWins && (mms == null || sms!!.date >= mms!!.date)
        fun add(other: ChatStoreReader.Thread) {
            chat = other.latest
            check(unread <= Int.MAX_VALUE - other.unread) { "size" }
            unread += other.unread
            incoming = maxOf(incoming, other.incoming)
            outgoing = maxOf(outgoing, other.outgoing)
        }
    }
    fun id(value: Long): String {
        require(value in 0..999_999_999_999_999_999L) { "invalid" }
        return value.toString()
    }
    fun metadata(provider: MessageProviderQuery, read: RelayPageRead, checkRead: () -> Unit,
                 ids: List<String>, stage: (MessageProviderDiagnostics.Stage) -> Unit): Map<String, Thread> {
        val threads = linkedMapOf<String, Thread>()
        if (ids.isEmpty()) return threads
        require(ids.size <= BATCH_SIZE)
        for (mms in listOf(false, true)) {
            stage(if (mms) MessageProviderDiagnostics.Stage.MMS_METADATA else MessageProviderDiagnostics.Stage.SMS_METADATA)
            checkRead()
            val uri = if (mms) "content://mms" else "content://sms"
            val columns = if (mms) arrayOf("_id", "thread_id", "date", "msg_box", "read", "sub", "sub_cs")
                else arrayOf("_id", "thread_id", "date", "type", "read")
            val cursor = provider.query(uri, columns,
                "thread_id IN (${ids.joinToString(",") { "?" }})", ids.toTypedArray(), "date DESC, _id DESC", read) ?: error("unavailable")
            cursor.use { c ->
                while (c.moveToNext()) {
                    checkRead()
                    val messageID = c.getLong(0); val threadID = c.getLong(1)
                    val sourceDate = c.getLong(2); val kind = c.getInt(3)
                    if (messageID !in 0..999_999_999_999_999_999L || threadID !in 0..999_999_999_999_999_999L ||
                        sourceDate < 0 || (mms && sourceDate > Long.MAX_VALUE / 1000) || kind !in 1..(if (mms) 5 else 6)) continue
                    val message = id(messageID); val thread = id(threadID)
                    require(thread in ids) { "invalid" }
                    val date = if (mms) sourceDate * 1000 else sourceDate
                    val item = threads.getOrPut(thread) {
                        check((threads.size.toLong() + 1) * 128 <= MAX_BYTES) { "size" }
                        Thread()
                    }
                    val old = if (mms) item.mms else item.sms
                    if (old == null || date > old.date || (date == old.date && message.toLong() > old.id.toLong())) {
                        if (mms) item.mms = Latest(message, date, kind, MmsStoreReader.subject(c.getString(5), if (c.isNull(6)) 0 else c.getInt(6)))
                        else item.sms = Latest(message, date, kind)
                    }
                    if (kind == 1) {
                        if (c.getInt(4) == 0) { check(item.unread < Int.MAX_VALUE) { "size" }; item.unread++ }
                        item.incoming = maxOf(item.incoming, date)
                    } else if (kind == 2) {
                        item.outgoing = maxOf(item.outgoing, date)
                    }
                }
                checkRead()
            }
        }
        return threads
    }
    data class SmsPreview(val text: String, val address: String?)
    fun smsPreviews(ids: List<String>, provider: MessageProviderQuery, read: RelayPageRead,
                  checkRead: () -> Unit): Map<String, SmsPreview> {
        val bodies = linkedMapOf<String, SmsPreview>()
        for (batch in ids.distinct().chunked(BATCH_SIZE)) {
            checkRead()
            val cursor = provider.query("content://sms", arrayOf("_id", "body", "address"),
                "_id IN (${batch.joinToString(",") { "?" }})", batch.toTypedArray(), null, read) ?: error("unavailable")
            cursor.use { c ->
                while (c.moveToNext()) {
                    checkRead(); val key = id(c.getLong(0))
                    require(key in batch && !bodies.containsKey(key)) { "invalid" }
                    val address = c.getString(2)?.trim()?.takeIf { it.isNotEmpty() && it.toByteArray().size <= 320 }
                    bodies[key] = SmsPreview(c.getString(1).orEmpty().take(2000), address)
                }
                checkRead()
            }
            check(batch.all(bodies::containsKey)) { "source_changed" }
        }
        return bodies
    }
}
