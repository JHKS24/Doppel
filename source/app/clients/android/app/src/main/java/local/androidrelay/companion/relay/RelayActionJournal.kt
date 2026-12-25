package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.product.ProductActionNotExecuted

enum class RelayActionOutcome { IN_FLIGHT, REPLY_AVAILABLE, UNKNOWN }
data class RelayActionReceipt(val requestID: String, val action: String, val state: RelayActionOutcome,
    val reply: V2ProductReply? = null)

internal class RelayActionJournalFailure(val reason: Reason, cause: Exception? = null) :
    IllegalStateException(reason.name.lowercase(), cause) {
    enum class Reason { UPDATE_REQUIRED, CORRUPT_FORMAT }
}

internal class RelayActionJournal(private val read: () -> String?, private val write: (String) -> Unit,
    private val now: () -> Long = System::currentTimeMillis, private val archive: RelayActionArchive? = null) {
    private data class Entry(val action: String, val digest: String, val at: Long,
        var state: RelayActionOutcome, var reply: Map<String, Any?>? = null)
    private val entries = linkedMapOf<String, Entry>()
    @Volatile private var retired = false
    fun retire() { retired = true }
    @Synchronized fun awaitWrites() { check(retired) { "receipt_journal_active" } }
    init {
        read()?.let { raw ->
            decode {
                val root = V2JSON.parse(raw.toByteArray(Charsets.UTF_8))
                if (root["entries"] == "archive_required")
                    throw RelayActionJournalFailure(RelayActionJournalFailure.Reason.UPDATE_REQUIRED)
                val rows = root["entries"] as? List<*> ?: error("entries")
                for (value in rows) {
                    val row = value as? Map<*, *> ?: error("entry")
                    val id = row["id"] as? String ?: error("id")
                    check(id.isNotEmpty() && id !in entries) { "duplicate_id" }
                    entries[id] = restore(row, id)
                }
            }
        }
    }
    @Synchronized fun receipt(id: String): RelayActionReceipt? {
        check(!retired) { "unavailable" }
        return find(id)?.let { RelayActionReceipt(id, it.action, it.state, it.reply?.let(V2ProductReply::fromMap)) }
    }
    fun execute(request: V2ProductRequest, action: () -> V2ProductReply): V2ProductReply {
        begin(request)?.let { return it }
        return finish(request, runCatching(action)).getOrThrow()
    }
    fun executeAsync(request: V2ProductRequest, action: ((Result<V2ProductReply>) -> Unit) -> Unit,
        completed: (Result<V2ProductReply>) -> Unit) {
        val previous = try { begin(request) } catch (error: Exception) { completed(Result.failure(error)); return }
        if (previous != null) { completed(Result.success(previous)); return }
        action { completed(finish(request, it)) }
    }
    private fun begin(request: V2ProductRequest): V2ProductReply? {
        val digest = V2Bytes.hex(V2KeySchedule.hash(V2JSON.encodeObject(mapOf("action" to request.action, "parameters" to request.parameters))))
        synchronized(this) {
            check(!retired) { "unavailable" }
            find(request.requestID)?.let { existing ->
                require(existing.digest == digest) { "invalid" }
                return existing.reply?.let(V2ProductReply::fromMap)
                    ?: V2ProductReply(requestID = request.requestID, ok = false,
                        code = if (existing.state == RelayActionOutcome.IN_FLIGHT) V2ErrorCode.BUSY else V2ErrorCode.UNAVAILABLE)
            }
            if (entries.size >= 4096) compact(request.requestID)
            check(entries.size < 4096) { "busy" }
            entries[request.requestID] = Entry(request.action, digest, now(), RelayActionOutcome.IN_FLIGHT)
            try { persist(request.requestID) } catch (error: Exception) { entries.remove(request.requestID); throw error }
        }
        return null
    }
    private fun finish(request: V2ProductRequest, result: Result<V2ProductReply>): Result<V2ProductReply> = runCatching {
        synchronized(this) {
            check(!retired) { "unavailable" }
            val entry = entries.getValue(request.requestID)
            if (result.exceptionOrNull() is ProductActionNotExecuted) {
                entries.remove(request.requestID)
            } else {
                entry.state = if (result.isSuccess) RelayActionOutcome.REPLY_AVAILABLE else RelayActionOutcome.UNKNOWN
                entry.reply = result.getOrNull()?.toMap()
            }
            try { persist(request.requestID) } catch (error: Exception) {
                entry.state = RelayActionOutcome.UNKNOWN; entry.reply = null
                entries[request.requestID] = entry
                throw error
            }
        }
        result.getOrThrow()
    }
    private fun find(id: String): Entry? = entries[id] ?: archive?.read(id)?.let { raw ->
        decode {
            val row = V2JSON.parse(raw.toByteArray(Charsets.UTF_8))
            check(row["id"] == id) { "receipt_archive_identity" }
            restore(row, id)
        }
    }
    @Suppress("UNCHECKED_CAST")
    private fun restore(row: Map<*, *>, id: String): Entry {
        val action = row["action"] as? String ?: error("action")
        val digest = row["digest"] as? String ?: error("digest")
        val at = row["at"] as? Number ?: error("at")
        val state = row["state"]
        check(state in setOf("in_flight", "unknown", "reply_available")) { "state" }
        val reply = row["reply"]?.let { value ->
            val map = value as? Map<String, Any?> ?: error("reply")
            check(V2ProductReply.fromMap(map).requestID == id) { "reply_identity" }
            map
        }
        check((state == "reply_available") == (reply != null)) { "reply_state" }
        return Entry(action, digest, at.toLong(),
            if (state == "reply_available") RelayActionOutcome.REPLY_AVAILABLE else RelayActionOutcome.UNKNOWN, reply)
    }
    private inline fun <T> decode(body: () -> T): T = try { body() }
        catch (error: RelayActionJournalFailure) { throw error }
        catch (error: Exception) { throw RelayActionJournalFailure(RelayActionJournalFailure.Reason.CORRUPT_FORMAT, error) }
    private fun row(id: String, entry: Entry) = mapOf("id" to id, "action" to entry.action,
        "digest" to entry.digest, "at" to entry.at, "state" to entry.state.name.lowercase(), "reply" to entry.reply)

    private fun compact(protectedID: String): Boolean {
        val store = archive ?: return false
        val batch = entries.entries.asSequence()
            .filter { it.key != protectedID && it.value.state != RelayActionOutcome.IN_FLIGHT }
            .take(64).associate { (id, entry) -> id to String(V2JSON.encodeObject(row(id, entry)), Charsets.UTF_8) }
        if (batch.isEmpty()) return false
        store.write(batch)
        batch.keys.forEach(entries::remove)
        return true
    }
    private fun persist(protectedID: String) {
        if (entries.size > 32) compact(protectedID)
        while (true) {
            val bytes = try { V2JSON.encodeObject(mapOf("entries" to entries.map { (id, e) -> row(id, e) })) }
                catch (error: IllegalArgumentException) {
                    if (compact(protectedID)) continue
                    throw IllegalStateException("busy", error)
                }
            write(String(bytes, Charsets.UTF_8))
            return
        }
    }
}
