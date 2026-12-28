package local.androidrelay.companion.relay

import java.security.MessageDigest
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import local.androidrelay.companion.messages.ChatStoreReader
import local.androidrelay.companion.messages.MessageProviderQuery
import local.androidrelay.companion.protocolv2.V2Domain

internal enum class RelayContentSource { SMS, MMS, THREADS, CHAT, FILES, CALLS, CONTACTS }

internal class RelayContentChanges(private val watched: () -> Boolean, private val token: (RelayContentSource) -> String,
    private val raise: (V2Domain) -> Unit, private val schedule: (Runnable) -> Unit) {
    private val tokens = mutableMapOf<V2Domain, Pair<Long, Map<RelayContentSource, String>>>()
    private val waiting = mutableMapOf<V2Domain, MutableSet<RelayContentSource>>()
    private var gaps = 0
    private var closed = false

    fun changed(domain: V2Domain, source: String = "") {
        if (!watched()) {
            synchronized(this) { tokens.clear(); gaps++ }
            raise(domain)
        } else {
            synchronized(this) {
                if (closed) return
                val first = domain !in waiting
                waiting.getOrPut(domain) { mutableSetOf() }.addAll(sources(domain, source))
                if (!first) return
            }
            schedule(Runnable { compare(domain) })
        }
    }

    fun close() {
        val left = synchronized(this) { closed = true; waiting.keys.toList().also { waiting.clear() } }
        left.forEach(raise)
    }

    private fun sources(domain: V2Domain, source: String) = when (domain) {
        V2Domain.MESSAGES -> when (source) {
            "sms" -> setOf(RelayContentSource.SMS)
            "mms" -> setOf(RelayContentSource.MMS)
            "chat" -> setOf(RelayContentSource.CHAT)
            "ft" -> setOf(RelayContentSource.FILES)
            "chats" -> setOf(RelayContentSource.CHAT, RelayContentSource.FILES)
            else -> allMessages
        }
        V2Domain.CALLS -> setOf(RelayContentSource.CALLS)
        V2Domain.CONTACTS -> setOf(RelayContentSource.CONTACTS)
        else -> error("unsupported")
    }

    private fun compare(domain: V2Domain) {
        val (pending, gap, previous) = synchronized(this) {
            Triple(waiting.remove(domain) ?: return, gaps, tokens.remove(domain))
        }
        if (!watched()) return raise(domain)
        val generation = RelayObserverHealth.providerGeneration(domain)
        val baseline = previous?.takeIf { it.first == generation }?.second
        val next = baseline.orEmpty().toMutableMap()
        var failed = false
        for (source in if (baseline == null) sources(domain, "") else pending) {
            try { next[source] = token(source) } catch (_: Exception) {
                failed = true
                next.remove(source)
            }
        }
        val stable = generation == RelayObserverHealth.providerGeneration(domain)
        val same = synchronized(this) {
            if (stable && gap == gaps) tokens[domain] = generation to next
            stable && gap == gaps && !failed && next == baseline
        }
        if (!same) raise(domain)
    }

    companion object {
        private val allMessages = setOf(RelayContentSource.SMS, RelayContentSource.MMS, RelayContentSource.THREADS,
            RelayContentSource.CHAT, RelayContentSource.FILES)
        const val COLLECT_MILLISECONDS = 150L
        fun worker(): ScheduledExecutorService = ScheduledThreadPoolExecutor(1,
            { task -> Thread(task, "relay-content-changes").apply { isDaemon = true } }, ThreadPoolExecutor.DiscardPolicy())
        fun schedule(worker: ScheduledExecutorService): (Runnable) -> Unit =
            { worker.schedule(it, COLLECT_MILLISECONDS, TimeUnit.MILLISECONDS) }
    }
}

internal class RelayContentToken(private val messages: MessageProviderQuery, private val others: MessageProviderQuery = messages) {
    fun read(source: RelayContentSource): String {
        val digest = MessageDigest.getInstance("SHA-256")
        when (source) {
            RelayContentSource.SMS -> {
                digest.add(messages, "content://sms", arrayOf("_id", "thread_id", "date", "type", "read", "status", "sub_id"))
                digest.add(messages, "content://sms", TEXT, sort = "date DESC, _id DESC", limit = 200)
                digest.add(messages, "content://sms", TEXT, selection = "type NOT IN (1, 2)")
            }
            RelayContentSource.MMS -> {
                digest.add(messages, "content://mms", arrayOf("_id", "thread_id", "date", "msg_box", "read", "m_type"))
                digest.add(messages, "content://mms/part", arrayOf("_id", "mid", "ct"))
            }
            RelayContentSource.THREADS -> digest.add(messages, "content://mms-sms/conversations?simple=true", arrayOf("_id", "recipient_ids"))
            RelayContentSource.CHAT, RelayContentSource.FILES -> if (messages.chats()) {
                val uri = if (source == RelayContentSource.CHAT) ChatStoreReader.TEXTS else ChatStoreReader.FILES
                digest.add(messages, uri, ChatStoreReader.inventoryColumns)
                val content = if (uri == ChatStoreReader.TEXTS) TEXT + "content_type"
                    else arrayOf("_id", "content_type", "file_name", "file_size")
                digest.add(messages, uri, content, sort = "date DESC, _id DESC", limit = 200)
            }
            RelayContentSource.CALLS -> digest.add(others, "content://call_log/calls",
                arrayOf("_id", "number", "name", "type", "date", "duration"), sort = "date DESC, _id DESC", limit = 200)
            RelayContentSource.CONTACTS -> digest.add(others, "content://com.android.contacts/data/phones",
                arrayOf("_id", "display_name", "data1", "starred", "photo_id", "photo_file_id"))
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
