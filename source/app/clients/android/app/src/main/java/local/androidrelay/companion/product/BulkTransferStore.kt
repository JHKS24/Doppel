package local.androidrelay.companion.product

import local.androidrelay.companion.protocolv2.*
import java.io.File
import java.io.RandomAccessFile
import java.util.UUID

class BulkTransferStore(
    private val root: File,
    private val now: () -> Long = System::currentTimeMillis,
    private val free: (File) -> Long = File::getUsableSpace,
) {
    data class Entry(val offer: V2TransferOffer, var state: V2TransferState, var offset: Long,
                     var touched: Long, val outgoing: Boolean, var binding: String? = null,
                     var sent: Long = offset, val pending: java.util.TreeMap<Long, Int> = java.util.TreeMap())
    private val committing = mutableSetOf<String>()
    private val entries = mutableMapOf<String, Entry>()
    private val receivingFiles = mutableMapOf<String, RandomAccessFile>()
    init {
        check(root.mkdirs() || root.isDirectory)
        root.listFiles().orEmpty().filter { it.extension == "json" }.forEach { file ->
            try {
            val m = V2JSON.parse(file.readBytes())
            @Suppress("UNCHECKED_CAST")
            val offer = V2TransferOffer.fromMap(m["offer"] as Map<String, Any?>)
            val entry = Entry(offer, V2TransferState.fromWire(m["state"] as String), (m["offset"] as Number).toLong(),
                (m["touched"] as Number).toLong(), m["outgoing"] == true)
            require(file.nameWithoutExtension == offer.transferID)
            if (entry.state in listOf(V2TransferState.RECEIVING, V2TransferState.OFFERED)) entry.state = V2TransferState.PAUSED
            if (!entry.outgoing && !terminal(entry.state)) {
                val part = body(offer.transferID)
                if (!part.isFile || part.length() < entry.offset) {
                    entry.state = V2TransferState.FAILED
                    entry.touched = now()
                    persist(entry)
                } else RandomAccessFile(part, "rw").use { it.setLength(entry.offset); it.fd.sync() }
            }
            entries[offer.transferID] = entry
            } catch (error: Exception) {
                check(file.renameTo(File(root, file.name + ".corrupt"))) { "transfer_quarantine_failed" }
            }
        }
        sweep()
    }
    @Synchronized fun offer(offer: V2TransferOffer, outgoing: Boolean = false, beforeCreate: () -> Boolean = { true }): V2TransferStatus {
        offer.validate(); SafeTransferStore.validName(offer.name ?: "file")
        require(offer.windowBytes % CHUNK == 0L)
        sweep()
        entries[offer.transferID]?.let {
            if (it.offer.copy(transport = offer.transport) != offer || it.outgoing != outgoing) throw TransferFailure("source_changed")
            return status(offer.transferID)
        }
        val sameStorage = beforeCreate()
        return synchronized(TransferStagingBudget.lock) {
            if (!outgoing && free(root) < offer.size * (if (sameStorage) 2 else 1) + SPARE) throw TransferFailure("space")
            val entry = Entry(offer, V2TransferState.OFFERED, 0, now(), outgoing)
            if (!outgoing) java.io.FileOutputStream(body(offer.transferID)).use { it.fd.sync() }
            persist(entry); entries[offer.transferID] = entry
            status(offer.transferID)
        }
    }
    @Synchronized fun bind(id: String, size: Long, hash: String, restart: Boolean = false): V2TransferStatus {
        sweep()
        val e = entry(id)
        if (e.offer.size != size || e.offer.sha256 != hash) throw TransferFailure("source_changed")
        if (terminal(e.state) || e.state == V2TransferState.COMMITTING) return status(id)
        if (entries.values.count { it.binding != null && it.offer.transferID != id && !(it.outgoing && it.offset == it.offer.size) } >= 4) throw TransferFailure("busy")
        closeBody(id)
        if (e.outgoing && restart) e.offset = 0
        if (!e.outgoing) RandomAccessFile(body(id), "rw").use { it.setLength(e.offset); it.fd.sync() }
        e.pending.clear(); e.sent = e.offset
        e.binding = UUID.randomUUID().toString().replace("-", "")
        e.state = V2TransferState.RECEIVING
        persist(e)
        return status(id)
    }
    @Synchronized fun receive(id: String, offset: Long, bytes: ByteArray): V2TransferAck? {
        val e = entry(id)
        if (e.outgoing || e.binding == null || e.state != V2TransferState.RECEIVING) throw TransferFailure("busy")
        val size = e.offer.size
        if (offset < 0 || offset % CHUNK != 0L || offset > size || bytes.isEmpty() ||
            bytes.size != minOf(CHUNK.toLong(), size - offset).toInt()) throw TransferFailure("range")
        if (offset >= e.offset + e.offer.windowBytes) throw TransferFailure("size")
        val file = receivingFiles.getOrPut(id) { RandomAccessFile(body(id), "rw") }
        try {
            if (offset < e.offset || e.pending.containsKey(offset)) {
                if (offset + bytes.size > file.length()) throw TransferFailure("corrupt")
                val previous = ByteArray(bytes.size); file.seek(offset); file.readFully(previous)
                if (!previous.contentEquals(bytes)) throw TransferFailure("corrupt")
            } else {
                file.seek(offset); file.write(bytes); e.pending[offset] = bytes.size
            }
        } catch (error: Exception) { closeBody(id); throw error }
        return if (e.pending.size >= e.offer.windowBytes / CHUNK || contiguous(e) == size) flush(id) else null
    }
    @Synchronized fun close() = receivingFiles.keys.toList().forEach(::closeBody)
    @Synchronized fun flush(id: String): V2TransferAck? {
        val e = entry(id)
        if (e.binding == null || e.outgoing || e.state != V2TransferState.RECEIVING) return null
        val next = contiguous(e)
        if (next > e.offset) {
            (receivingFiles.remove(id) ?: RandomAccessFile(body(id), "rw")).use { it.fd.sync() }
            val previous = e.offset
            e.offset = next; e.touched = now()
            try { persist(e) } catch (error: Exception) { e.offset = previous; throw error }
            e.pending.keys.removeAll { it < next }
        }
        return ack(e)
    }
    @Synchronized fun sourceWindow(id: String, read: (Long, Int) -> ByteArray): List<ByteArray> {
        val e = entry(id)
        if (!e.outgoing || e.binding == null || e.state != V2TransferState.RECEIVING) throw TransferFailure("busy")
        val records = mutableListOf<ByteArray>()
        val end = minOf(e.offer.size, e.offset + e.offer.windowBytes)
        var sent = e.sent
        while (sent < end) {
            val length = minOf(CHUNK.toLong(), end - sent).toInt()
            val bytes = read(sent, length)
            if (bytes.size != length) throw TransferFailure("source_changed")
            records += V2BulkHeader(id, sent.toULong(), length, java.security.MessageDigest.getInstance("SHA-256").digest(bytes)).encodeRecord(bytes)
            sent += length
        }
        e.sent = sent
        return records
    }
    @Synchronized fun acknowledge(value: V2TransferAck) {
        val e = entry(value.transferID)
        if (!e.outgoing || value.bindingID != e.binding || value.windowBytes != e.offer.windowBytes ||
            value.durableOffset < e.offset || value.durableOffset > e.sent ||
            (value.durableOffset != e.offer.size && value.durableOffset % CHUNK != 0L)) throw TransferFailure("range")
        if (value.durableOffset == e.offset) return
        val previous = e.offset
        e.offset = value.durableOffset; e.touched = now()
        try { persist(e) } catch (error: Exception) { e.offset = previous; throw error }
    }
    fun commit(id: String, binding: String, publish: (V2TransferOffer, File) -> Unit): V2TransferStatus = publishReserved(id, binding, publish)
    private fun publishReserved(id: String, binding: String?, publish: (V2TransferOffer, File) -> Unit): V2TransferStatus {
        val e = synchronized(this) {
            val value = entry(id)
            if (value.state == V2TransferState.COMPLETED) return status(id)
            if (id in committing) throw TransferFailure("busy")
            if (binding == null && value.state != V2TransferState.COMMITTING) return status(id)
            if (binding != null && (value.binding != binding || value.offset != value.offer.size || terminal(value.state))) throw TransferFailure("range")
            closeBody(id)
            val old = value.state
            value.state = V2TransferState.COMMITTING
            try { persist(value) } catch(error: Exception) { value.state = old; throw error }
            committing.add(id)
            value
        }
        try {
            if (!e.outgoing && SafeTransferStore.hash(body(id)) != e.offer.sha256) {
                synchronized(this) { e.state = V2TransferState.FAILED; e.touched = now(); persist(e); e.binding = null; e.pending.clear(); body(id).delete() }
                throw TransferFailure("corrupt")
            }
            try {
                publish(e.offer, body(id))
            } catch (failure: UnpublishedFile) {
                synchronized(this) {
                    e.state = V2TransferState.FAILED
                    e.touched = now()
                    body(id).delete()
                    persist(e)
                }
                throw failure
            }
            return synchronized(this) {
                check(entries[id] === e && e.state == V2TransferState.COMMITTING) { "source_changed" }
                e.state = V2TransferState.COMPLETED; e.touched = now()
                try { persist(e) } catch (error: Exception) { e.state = V2TransferState.COMMITTING; throw error }
                e.binding = null; e.pending.clear(); body(id).delete()
                status(id)
            }
        } finally { synchronized(this) {
            e.binding = null; e.pending.clear()
            committing.remove(id)
        } }
    }
    fun reconcile(id: String, publish: (V2TransferOffer, File) -> Unit): V2TransferStatus {
        synchronized(this) { if (id in committing) return status(id) }
        return publishReserved(id, null, publish)
    }
    @Synchronized fun cancel(id: String): V2TransferStatus {
        val e = entry(id)
        if (id in committing) return status(id)
        closeBody(id)
        if (!terminal(e.state)) {
            val previous = e.state
            e.state = V2TransferState.CANCELLED; e.touched = now()
            try { persist(e) } catch (error: Exception) { e.state = previous; throw error }
            e.binding = null; e.pending.clear(); body(id).delete()
        }
        return status(id)
    }
    @Synchronized fun pause(id: String) {
        val e = entry(id)
        closeBody(id)
        if (e.state == V2TransferState.RECEIVING) { e.state = V2TransferState.PAUSED; persist(e) }
        e.binding = null; e.pending.clear()
    }
    @Synchronized fun fail(id: String) {
        val e = entry(id)
        closeBody(id)
        if (e.outgoing || id in committing || terminal(e.state)) return
        e.state = V2TransferState.FAILED; e.touched = now()
        e.binding = null; e.pending.clear(); body(id).delete()
        persist(e)
    }
    @Synchronized fun cleanupUpdate(id: String) {
        val e = entries[id] ?: return
        if (id in committing) throw TransferFailure("busy")
        check(!e.outgoing && e.offer.purpose == V2TransferPurpose.COMPANIONUPDATE) { "permission" }
        closeBody(id)
        val previous = e.state
        e.state = V2TransferState.CANCELLED; e.touched = now()
        try { persist(e) } catch (error: Exception) { e.state = previous; throw error }
        e.binding = null; e.pending.clear()
        check(!body(id).exists() || body(id).delete()) { "space" }
    }
    @Synchronized fun status(id: String): V2TransferStatus {
        val e = entry(id)
        return V2TransferStatus(transferID = id, state = e.state, durableOffset = e.offset, size = e.offer.size,
            sha256 = e.offer.sha256, windowBytes = e.offer.windowBytes, bindingID = e.binding,
            retentionSeconds = expiry(e)?.let { (it - now()).coerceIn(0, 86_400_000) / 1000 })
    }
    @Synchronized fun releaseWithdrawn(withdrawn: (String) -> Boolean) {
        outgoingIDs().filter { entry(it).state == V2TransferState.PAUSED && withdrawn(it) }.forEach(::releaseOutgoing)
    }
    @Synchronized fun outgoingIDs(): List<String> = entries.values.filter { it.outgoing }.map { it.offer.transferID }
    @Synchronized fun releaseOutgoing(id: String) {
        if (id in committing) return
        if (entries[id]?.outgoing != true) return
        val file = File(root, "$id.json")
        if (file.exists() && !file.delete()) throw TransferFailure("space")
        entries.remove(id)
    }
    @Synchronized fun isOutgoing(id: String) = entry(id).outgoing
    @Synchronized fun manifest(id: String) = entry(id).offer
    @Synchronized fun companionUpdateStatus(): V2TransferStatus? =
        entries.values.filter { !it.outgoing && it.offer.purpose == V2TransferPurpose.COMPANIONUPDATE }
            .maxByOrNull { it.touched }?.let { status(it.offer.transferID) }
    @Synchronized fun sweep() {
        entries.values.toList().forEach { e ->
            val expired = expiry(e)?.let { now() >= it } == true
            if (terminal(e.state) || expired && e.offer.transferID !in committing) closeBody(e.offer.transferID)
            if (terminal(e.state) && body(e.offer.transferID).exists() && !body(e.offer.transferID).delete()) throw TransferFailure("space")
            if (expired && e.offer.transferID !in committing) {
                if (terminal(e.state)) { File(root, e.offer.transferID + ".json").delete(); entries.remove(e.offer.transferID) }
                else { e.state = V2TransferState.EXPIRED; e.touched = now(); e.binding = null; e.pending.clear(); persist(e) }
                body(e.offer.transferID).delete()
            }
        }
        root.listFiles().orEmpty().filter { it.extension in listOf("part", "tmp") && it.nameWithoutExtension !in entries }
            .forEach { it.delete() }
    }
    private fun expiry(e: Entry): Long? =
        if (e.outgoing && e.offer.purpose == V2TransferPurpose.FILE && !terminal(e.state)) null
        else e.touched + if (terminal(e.state)) 7 * 86_400_000L else
            if (e.offer.purpose == V2TransferPurpose.CLIPBOARDIMAGE) 600_000L else 86_400_000L
    private fun entry(id: String): Entry { SafeTransferStore.validID(id); return entries[id] ?: throw TransferFailure("not_found") }
    private fun body(id: String) = File(root, "$id.part")
    private fun closeBody(id: String) { receivingFiles.remove(id)?.close() }
    private fun contiguous(e: Entry): Long { var offset = e.offset; while (e.pending.containsKey(offset)) offset += e.pending.getValue(offset); return offset }
    private fun ack(e: Entry) = V2TransferAck(transferID = e.offer.transferID, bindingID = checkNotNull(e.binding), durableOffset = e.offset, windowBytes = e.offer.windowBytes)
    private fun persist(e: Entry) = TransferDisk.atomic(File(root, e.offer.transferID + ".json"), V2JSON.encodeObject(mapOf(
        "offer" to e.offer.toMap(), "state" to e.state.wire, "offset" to e.offset, "touched" to e.touched, "outgoing" to e.outgoing)))
    companion object {
        const val CHUNK = 32_768
        private const val SPARE = 16L * 1024 * 1024
        fun terminal(s: V2TransferState) = s in listOf(V2TransferState.COMPLETED, V2TransferState.CANCELLED, V2TransferState.EXPIRED, V2TransferState.FAILED)
    }
}
