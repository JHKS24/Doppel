package local.androidrelay.companion.relay

import java.security.MessageDigest
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import local.androidrelay.companion.messages.MessageProviderQuery
import local.androidrelay.companion.protocolv2.V2Domain

internal class RelayContentChanges(private val watched: () -> Boolean, private val token: (V2Domain) -> String,
    private val raise: (V2Domain) -> Unit, private val schedule: (Runnable) -> Unit) {
    private val tokens = mutableMapOf<V2Domain, Pair<Long, String>>()
    private val waiting = mutableSetOf<V2Domain>()
    private var gaps = 0
    private var closed = false

    fun changed(domain: V2Domain) {
        if (!watched()) {
            synchronized(this) { tokens.clear(); gaps++ }
            raise(domain)
        } else if (synchronized(this) { !closed && waiting.add(domain) }) schedule(Runnable { compare(domain) })
    }

    fun close() {
        val left = synchronized(this) { closed = true; waiting.toList().also { waiting.clear() } }
        left.forEach(raise)
    }

    private fun compare(domain: V2Domain) {
        val gap = synchronized(this) { if (!waiting.remove(domain)) return; gaps }
        val next = if (!watched()) null else try { RelayObserverHealth.providerGeneration(domain) to token(domain) } catch (_: Exception) { null }
        val same = synchronized(this) {
            val previous = tokens.remove(domain)
            if (next != null && gap == gaps) tokens[domain] = next
            next != null && gap == gaps && next == previous
        }
        if (!same) raise(domain)
    }

    companion object {
        const val COLLECT_MILLISECONDS = 150L
        fun worker(): ScheduledExecutorService = ScheduledThreadPoolExecutor(1,
            { task -> Thread(task, "relay-content-changes").apply { isDaemon = true } }, ThreadPoolExecutor.DiscardPolicy())
        fun schedule(worker: ScheduledExecutorService): (Runnable) -> Unit =
            { worker.schedule(it, COLLECT_MILLISECONDS, TimeUnit.MILLISECONDS) }
    }
}

internal class RelayContentToken(private val messages: MessageProviderQuery, private val others: MessageProviderQuery = messages) {
    fun read(domain: V2Domain): String {
        val digest = MessageDigest.getInstance("SHA-256")
        when (domain) {
            V2Domain.MESSAGES -> {
                digest.add(messages, "content://sms", arrayOf("_id", "thread_id", "date", "type", "read", "status", "sub_id"))
                digest.add(messages, "content://sms", TEXT, sort = "date DESC, _id DESC", limit = 200)
                digest.add(messages, "content://sms", TEXT, selection = "type NOT IN (1, 2)")
                digest.add(messages, "content://mms", arrayOf("_id", "thread_id", "date", "msg_box", "read", "m_type"))
                digest.add(messages, "content://mms/part", arrayOf("_id", "mid", "ct"))
                digest.add(messages, "content://mms-sms/conversations?simple=true", arrayOf("_id", "recipient_ids"))
            }
            V2Domain.CALLS -> digest.add(others, "content://call_log/calls",
                arrayOf("_id", "number", "name", "type", "date", "duration"), sort = "date DESC, _id DESC", limit = 200)
            V2Domain.CONTACTS -> digest.add(others, "content://com.android.contacts/data/phones",
                arrayOf("_id", "display_name", "data1", "starred", "photo_id", "photo_file_id"))
            else -> error("unsupported")
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun MessageDigest.add(source: MessageProviderQuery, uri: String, columns: Array<String>, selection: String? = null,
        sort: String = "_id ASC", limit: Int = Int.MAX_VALUE) {
        val cursor = checkNotNull(source.query(uri, columns, selection, null, sort, null)) { "unavailable" }
        cursor.use {
            var rows = 0
            val row = StringBuilder()
            while (rows < limit && cursor.moveToNext()) {
                row.setLength(0)
                for (index in columns.indices) {
                    val value = if (cursor.isNull(index)) null else cursor.getString(index)
                    row.append(value?.length ?: -1).append(':').append(value.orEmpty())
                }
                update(row.toString().toByteArray())
                rows++
            }
            update("$uri/$rows;".toByteArray())
        }
    }
    private companion object { val TEXT = arrayOf("_id", "address", "body") }
}
