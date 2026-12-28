package local.androidrelay.companion.messages

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.*
import org.json.JSONObject

internal data class MessagePreview(val text: String, val kind: String = "text") {
    companion object {
        fun generated(label: String) = MessagePreview(label, when (label) {
            UiText.text("사진") -> "photo"
            UiText.text("동영상") -> "video"
            UiText.text("오디오") -> "audio"
            UiText.text("파일") -> "file"
            else -> "message"
        })
    }
}

object MessageProviderReader {
    private var registered = false
    @Synchronized fun install() {
        if (registered) return
        for (action in listOf("threads", "messages", "search")) RelayPagedSources.register(action, object : RelayPagedSources.Reader {
            override val domain = V2Domain.MESSAGES
            override fun authorize(context: Context, query: Map<String, Any?>) {
                check(context.checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED) { "permission" }
                check(query.keys.all { it in setOf("id", "text") }) { "invalid" }
                if (action == "messages") numeric(query["id"] as? String ?: error("invalid"))
                if (action == "search") check((query["text"] as? String)?.length in 1..200) { "invalid" }
            }
            override fun freeze(context: Context, query: Map<String, Any?>, read: RelayPageRead) = freezeRows(action) {
                val result = if (action == "threads") threads(context, read) else messages(context, query["id"] as? String, query["text"] as? String, read)
                if (action == "search") authorize(context, query)
                result
            }
        })
        registered = true
    }
    internal inline fun freezeRows(action: String, load: () -> List<JSONObject>): List<Map<String, Any?>> {
        val revision = if (action == "threads") ProductSignals.messageRevision() else null
        val result = load()
        if (revision != null) check(revision == ProductSignals.messageRevision()) { "source_changed" }
        return result.map { V2JSON.parse(it.toString().toByteArray(Charsets.UTF_8)) }
    }
    private val threadNumber = Regex("[0-9]{1,18}")
    private fun numeric(value: String) { require(value.matches(threadNumber)) { "invalid" } }
    fun participants(context: Context, thread: String, read: RelayPageRead? = null): List<String> {
        numeric(thread)
        val recipientIDs = context.contentResolver.query(Uri.parse("content://mms-sms/conversations?simple=true"),
            arrayOf("recipient_ids"), "_id = ?", arrayOf(thread), null, read?.cancellation)?.use {
            if (it.moveToFirst()) it.getString(0)?.takeIf(String::isNotBlank) else null
        } ?: MessageProviderQuery.from(context).let { if (it.chats()) ChatStoreReader.recipients(thread, read, it) else null }
            ?: error("unavailable")
        return addresses(context, recipientIDs, read)
    }
    private fun addresses(context: Context, ids: String, read: RelayPageRead?,
                          provider: MessageProviderQuery = MessageProviderQuery.from(context)): List<String> {
        return MessageParticipantResolution.strict(ids, read, provider)
    }
    fun fields(box: Int, status: Int, providerID: String, subscription: Int?, participants: List<String>, mms: Boolean = false): V2MessageFields {
        val b = providerBox(box)
        return V2MessageFields(box = b, status = providerStatus(b, status, mms), participants = participants.map { V2Participant(address = it, isSelf = false) },
            group = participants.size > 1, providerID = providerID, subscriptionID = subscription?.takeIf { it >= 0 }?.toLong())
    }
    private fun providerBox(box: Int) = when (box) { 1 -> V2MessageBox.INBOX; 2 -> V2MessageBox.SENT; 3 -> V2MessageBox.DRAFT
        4 -> V2MessageBox.OUTBOX; 5 -> V2MessageBox.FAILED; 6 -> V2MessageBox.QUEUED; else -> V2MessageBox.UNKNOWN }
    private fun providerStatus(b: V2MessageBox, status: Int, mms: Boolean) = when {
        b == V2MessageBox.INBOX -> V2MessageStatus.RECEIVED
        b == V2MessageBox.DRAFT -> V2MessageStatus.PENDING
        b == V2MessageBox.FAILED -> V2MessageStatus.FAILED
        b == V2MessageBox.OUTBOX || b == V2MessageBox.QUEUED -> V2MessageStatus.SENDING
        b == V2MessageBox.SENT && !mms && status == 0 -> V2MessageStatus.DELIVERED
        b == V2MessageBox.SENT -> V2MessageStatus.SENT
        else -> V2MessageStatus.UNKNOWN
    }
    private fun metadata(value: JSONObject, box: Int, status: Int, providerID: String,
                         subscription: Int?, people: List<String>?, mms: Boolean = false): JSONObject {
        if (people != null) value.put("fieldsV2", JSONObject(fields(box, status, providerID, subscription, people, mms).toMap()))
        else {
            val b = providerBox(box)
            value.remove("fieldsV2")
            value.put("participantsResolved", false)
                .put("providerBox", b.wire).put("providerStatus", providerStatus(b, status, mms).wire)
            subscription?.takeIf { it >= 0 }?.let { value.put("subscriptionID", it) }
        }
        return value
    }
    internal fun displayName(people: List<String>, lookup: (String) -> String?): String =
        people.joinToString(", ") { number -> lookup(number)?.takeIf { it.isNotBlank() } ?: number }
    private val names = linkedMapOf<Pair<Long, String>, String?>()
    private fun name(context: Context, address: String): String? {
        if (context.checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            synchronized(names) { names.clear() }; return null
        }
        val key = ProductSignals.contactsRevision() to address
        synchronized(names) { if (names.containsKey(key)) return names[key] }
        val result = MessageStoreReader.contactName(context, address)
        synchronized(names) {
            if (names.size >= 2048) names.remove(names.keys.first())
            names[key] = result
        }
        return result
    }
    fun threads(context: Context, read: RelayPageRead, limit: Int? = null, previewBudget: Int? = null): List<JSONObject> =
        threads(context, read, limit, previewBudget, MessageProviderQuery.from(context), permission = {
            context.checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED
        })

    internal fun threads(context: Context, read: RelayPageRead, limit: Int?, previewBudget: Int?,
                         provider: MessageProviderQuery, revision: () -> Long = ProductSignals::messageRevision,
                         permission: () -> Boolean = { true }): List<JSONObject> {
        val started = android.os.SystemClock.elapsedRealtime()
        var previewThreads = 0L; var candidateRows = 0L; var partRows = 0L
        var failureStage = MessageProviderDiagnostics.Stage.SMS_METADATA
        try {
            val initialRevision = revision()
            fun checkRead() {
                read.check()
                if (!permission()) throw SecurityException("permission")
                check(initialRevision == revision()) { "source_changed" }
            }
            val canonical = MessageParticipantResolution.Batch(read, provider, ::checkRead)
            val result = mutableListOf<JSONObject>(); var bytes = 0L
            data class Candidate(val id: String, val recipients: String, val state: MessageThreadInventoryReader.Thread)
            var inventoryComplete = true
            val chats = if (provider.chats()) ChatStoreReader.inventory(provider, read, ::checkRead) { inventoryComplete = false } else emptyMap()
            val waiting = ArrayDeque(chats.values.sortedByDescending { it.latest!!.date })
            val listed = mutableSetOf<String>()
            failureStage = MessageProviderDiagnostics.Stage.CONVERSATIONS
            checkRead()
            provider.query("content://mms-sms/conversations?simple=true",
                arrayOf("_id", "date", "recipient_ids"), null, null, "date DESC, _id DESC", read)?.use { c ->
                var ended = false
                var ahead: Triple<String, String, Long>? = null
                fun conversation(): Triple<String, String, Long>? {
                    while (true) {
                        val found = c.moveToNext(); checkRead()
                        if (!found) return null
                        val rawID = c.getLong(0)
                        if (rawID !in 0..999_999_999_999_999_999L) continue
                        val id = MessageThreadInventoryReader.id(rawID)
                        if (id !in listed) return Triple(id, c.getString(2).orEmpty(), if (chats.isEmpty()) 0 else c.getLong(1))
                    }
                }
                fun next(): Pair<String, String>? {
                    if (ahead?.first in listed) ahead = null
                    val row = ahead ?: conversation().also { ahead = it }
                    while (waiting.firstOrNull()?.id in listed) waiting.removeFirst()
                    val chat = waiting.firstOrNull()?.takeIf { row == null || it.latest!!.date > row.third }
                    if (chat != null) {
                        waiting.removeFirst()
                        listed += chat.id
                        return chat.id to chat.recipients.ifBlank {
                            when {
                                row == null -> ""
                                row.first == chat.id -> row.second
                                else -> MessageParticipantResolution.conversationRecipients(chat.id, read, provider).orEmpty()
                            }
                        }
                    }
                    ahead = null
                    if (row != null && row.first in chats) listed += row.first
                    return row?.let { it.first to it.second.ifBlank { chats[it.first]?.recipients.orEmpty() } }
                }
                while (!ended && (limit == null || result.size < limit)) {
                    val candidates = mutableListOf<Pair<String, String>>()
                    val count = minOf(MessageThreadInventoryReader.BATCH_SIZE, limit?.minus(result.size) ?: MessageThreadInventoryReader.BATCH_SIZE)
                    while (candidates.size < count) {
                        val row = next()
                        if (row == null) { ended = true; break }
                        candidates += row
                    }
                    val inventory = MessageThreadInventoryReader.metadata(provider, read, ::checkRead, candidates.map { it.first }) { failureStage = it }
                    val window = candidates.mapNotNull { (id, recipients) ->
                        val chat = chats[id]
                        (inventory[id] ?: chat?.let { MessageThreadInventoryReader.Thread() })?.let { state ->
                            chat?.let(state::add)
                            Candidate(id, recipients, state)
                        }
                    }
                    if (window.isEmpty()) continue
                    failureStage = MessageProviderDiagnostics.Stage.SMS_PREVIEW
                    val previews = MessageThreadInventoryReader.smsPreviews(window.filter { it.state.smsWins }.map { it.state.sms!!.id },
                        provider, read, ::checkRead)
                    val chatPreviews = ChatStoreReader.previews(window.filter { it.state.chatWins }.map { it.state.chat!! }, provider, read, ::checkRead)
                    failureStage = MessageProviderDiagnostics.Stage.CANONICAL_ADDRESS
                    canonical.prepare(window.map { it.recipients })
                    for (candidate in window) {
                        checkRead(); previewThreads++
                        val state = candidate.state
                        candidateRows += (if (state.sms != null) 1 else 0) + (if (state.mms != null) 1 else 0) + (if (state.chat != null) 1 else 0)
                        failureStage = MessageProviderDiagnostics.Stage.MMS_PARTS
                        val sms = if (state.smsWins) previews.getValue(checkNotNull(state.sms).id) else null
                        val latest = if (state.chatWins) {
                            val chat = checkNotNull(state.chat)
                            chat.date to chatPreviews.getValue(chat)
                        } else if (sms == null) {
                            val mms = checkNotNull(state.mms)
                            mms.date to MmsStoreReader.preview(context, MmsStoreReader.Latest(mms.id, mms.date, mms.subject), read, provider) { partRows++ }
                        } else state.sms!!.date to if (sms.text.isBlank()) MessagePreview.generated(UiText.text("메시지")) else MessagePreview(sms.text)
                        failureStage = MessageProviderDiagnostics.Stage.CANONICAL_ADDRESS
                        val people = canonical.resolve(candidate.recipients)
                        val address = people?.joinToString(", ").orEmpty()
                        failureStage = MessageProviderDiagnostics.Stage.CONTACT_NAME
                        val displayName = when {
                            people == null -> sms?.address?.let { name(context, it) ?: it }
                                ?: local.androidrelay.companion.UiText.text("알 수 없는 발신자")
                            else -> displayName(people) { name(context, it) }
                        }
                        failureStage = MessageProviderDiagnostics.Stage.THREAD_ENCODING
                        val item = JSONObject().put("id", candidate.id).put("displayName", displayName)
                            .put("address", address).put("lastMessage", latest.second.text).put("lastMessageKind", latest.second.kind)
                            .put("updatedAtEpochMilliseconds", latest.first).put("unreadCount", state.unread)
                            .put("newestIncomingAtEpochMilliseconds", state.incoming)
                        if (state.outgoing > 0) item.put("newestOutgoingAtEpochMilliseconds", state.outgoing)
                        val box = if (state.chatWins) state.chat!!.box else if (state.smsWins) state.sms!!.box else state.mms!!.box
                        metadata(item, box.takeIf { people != null || it in 3..6 } ?: 0, -1, "thread-${candidate.id}", null, people, !state.smsWins)
                        if (!inventoryComplete && limit == null && result.isEmpty()) item.put("inventoryComplete", false)
                        val itemBytes = item.toString().toByteArray(Charsets.UTF_8).size
                        checkRead()
                        if (previewBudget != null && bytes + itemBytes > previewBudget) { ended = true; break }
                        bytes += itemBytes; check(bytes <= 32 * 1024 * 1024) { "size" }
                        result += item
                    }
                    failureStage = MessageProviderDiagnostics.Stage.CONVERSATIONS
                }
                checkRead()
            } ?: error("unavailable")
            checkRead()
            if (!inventoryComplete && limit == null && result.isEmpty()) error("unavailable")
            return result
        } catch (error: Exception) {
            val failure = try { read.check(); error } catch (cancelled: Exception) { cancelled }
            MessageProviderDiagnostics.failed(failureStage, failure)
            MessageProviderDiagnostics.failed(if (limit == null) MessageProviderDiagnostics.Stage.THREAD_INVENTORY
                else MessageProviderDiagnostics.Stage.THREAD_SUMMARY, failure)
            throw failure
        } finally {
            local.androidrelay.companion.product.ProductReadMetrics.threadPreviewsRead(previewThreads, candidateRows, partRows,
                android.os.SystemClock.elapsedRealtime() - started)
        }
    }
    fun messages(context: Context, thread: String?, text: String?, read: RelayPageRead): List<JSONObject> =
        messages(context, thread, text, read, MessageProviderQuery.from(context))

    internal fun messages(context: Context, thread: String?, text: String?, read: RelayPageRead,
                          provider: MessageProviderQuery,
                          mmsMessages: (((MmsStoreReader.Row, JSONObject) -> Unit) -> Unit)? = null): List<JSONObject> {
        thread?.let(::numeric)
        val result = mutableListOf<JSONObject>(); val participants = mutableMapOf<String, List<String>?>()
        fun people(threadID: String): List<String>? {
            if (!participants.containsKey(threadID)) participants[threadID] =
                if (threadID.matches(threadNumber)) MessageParticipantResolution.thread(threadID, read, provider) else null
            return participants[threadID]
        }
        var bytes = 0
        fun append(value: JSONObject) {
            read.check(); bytes += value.toString().toByteArray().size
            check(bytes <= 32 * 1024 * 1024) { "size" }; result += value
        }
        val selection = listOfNotNull(thread?.let { "thread_id = ?" }, text?.let { "body LIKE ? ESCAPE '\\'" }).joinToString(" AND ")
        val args = listOfNotNull(thread, text?.let { "%" + it.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%" })
        provider.query("content://sms", arrayOf("_id", "thread_id", "address", "body", "date", "type", "status", "sub_id", "read"),
            selection.ifBlank { null }, args.takeIf { it.isNotEmpty() }?.toTypedArray(), "date ASC, _id ASC", read)?.use { c ->
            while (c.moveToNext()) {
                read.check(); val id = c.getLong(0).toString(); val tid = c.getLong(1).toString()
                val resolved = people(tid)
                val value = JSONObject().put("id", id).put("threadID", tid).put("address", c.getString(2).orEmpty())
                    .put("body", c.getString(3).orEmpty()).put("sentAtEpochMilliseconds", c.getLong(4)).put("isOutgoing", c.getInt(5) != 1)
                    .put("isUnread", c.getInt(5) == 1 && c.getInt(8) == 0)
                val subscription = if (c.isNull(7)) null else c.getInt(7)
                append(metadata(value, c.getInt(5), c.getInt(6), id, subscription, resolved))
            }
        } ?: error("unavailable")
        fun appendMms(row: MmsStoreReader.Row, value: JSONObject) {
            read.check()
            metadata(value, row.box, -1, "mms-${row.id}", row.subscription, people(row.thread), true)
            append(value)
        }
        if (mmsMessages == null) MmsStoreReader.forEachMessage(context, thread, text, read, provider, ::people, ::appendMms)
        else mmsMessages { row, value ->
            read.check()
            if (text == null || value.getString("body").contains(text, ignoreCase = true)) appendMms(row, value)
        }
        val unavailableRCS = if (provider.chats()) {
            ChatStoreReader.forEach(provider, thread, text, read) { id, tid, box, subscription, value ->
                append(metadata(value, box, -1, id, subscription, people(tid), true))
            }
        } else emptyList()
        result.sortWith(compareBy<JSONObject> { it.getLong("sentAtEpochMilliseconds") }
            .thenBy(MessageThreadInventoryReader.messageIDOrder) { it.getString("id") })
        if (thread != null && unavailableRCS.isNotEmpty()) {
            check(result.isNotEmpty()) { "unavailable" }
            result.first().put("unavailableRCS", org.json.JSONArray(unavailableRCS))
        }
        return result
    }
}
