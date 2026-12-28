package local.androidrelay.companion.messages

import local.androidrelay.companion.relay.RelayPageRead

internal object MessageParticipantResolution {
    fun canonical(ids: String, read: RelayPageRead?, provider: MessageProviderQuery): List<String>? {
        val recipientKeys = readKeys(ids) ?: return null
        var resolved = true
        val people = mutableListOf<String>()
        for (id in recipientKeys) {
            read?.check()
            val cursor = provider.query("content://mms-sms/canonical-address/$id", arrayOf("address"),
                null, null, null, read) ?: error("unavailable")
            val address = cursor.use { if (it.moveToFirst()) it.getString(0) else null }
            read?.check()
            if (address == null || address.isBlank() || address.toByteArray(Charsets.UTF_8).size > 320) resolved = false
            else people += address
        }
        return if (resolved) people.distinct() else null
    }
    private fun keys(ids: String): List<String> {
        val result = ids.trim().split(Regex("""\s+"""))
        check(result.size in 1..100) { "size" }
        result.forEach { require(it.matches(Regex("[0-9]{1,18}"))) { "invalid" } }
        return result
    }
    private fun readKeys(ids: String): List<String>? = try { keys(ids) } catch (_: IllegalArgumentException) { null } catch (_: IllegalStateException) { null }
    class Batch(private val read: RelayPageRead, private val provider: MessageProviderQuery,
                private val checkRead: () -> Unit) {
        private val addresses = linkedMapOf<String, String?>()
        private var supported = true
        private var bytes = 0L
        fun prepare(recipientIDs: List<String>) {
            val needed = recipientIDs.flatMap { MessageParticipantResolution.readKeys(it).orEmpty() }.map { it.toLong().toString() }.distinct().filterNot(addresses::containsKey)
            for (batch in needed.chunked(MessageThreadInventoryReader.BATCH_SIZE)) {
                checkRead()
                if (!supported) { individual(batch); continue }
                val cursor = try {
                    provider.query("content://mms-sms/canonical-addresses", arrayOf("_id", "address"),
                        "_id IN (${batch.joinToString(",") { "?" }})", batch.toTypedArray(), null, read)
                } catch (error: UnsupportedOperationException) {
                    checkRead(); supported = false; individual(batch); continue
                } catch (error: IllegalArgumentException) {
                    checkRead(); supported = false; individual(batch); continue
                } ?: error("unavailable")
                val found = linkedMapOf<String, String?>()
                cursor.use { c ->
                    while (c.moveToNext()) {
                        checkRead(); val id = MessageThreadInventoryReader.id(c.getLong(0))
                        require(id in batch && !found.containsKey(id)) { "invalid" }
                        found[id] = valid(c.getString(1))
                    }
                    checkRead()
                }
                for (id in batch) remember(id, found[id])
            }
        }
        private fun individual(batch: List<String>) {
            for (id in batch) {
                checkRead()
                remember(id, MessageParticipantResolution.canonical(id, read, provider)?.singleOrNull())
                checkRead()
            }
        }
        private fun remember(id: String, address: String?) {
            bytes += 128 + id.length + (address?.toByteArray(Charsets.UTF_8)?.size ?: 0)
            check(bytes <= 32 * 1024 * 1024) { "size" }
            addresses[id] = address
        }
        fun resolve(ids: String): List<String>? {
            val values = (MessageParticipantResolution.readKeys(ids) ?: return null).map { key -> val id = key.toLong().toString(); check(addresses.containsKey(id)) { "invalid" }; addresses[id] }
            return if (values.any { it == null }) null else values.filterNotNull().distinct()
        }
        private fun valid(address: String?): String? = address?.takeIf {
            it.isNotBlank() && it.toByteArray(Charsets.UTF_8).size <= 320
        }
    }
    fun strict(ids: String, read: RelayPageRead?, provider: MessageProviderQuery): List<String> {
        keys(ids)
        return canonical(ids, read, provider) ?: error("unavailable")
    }

    fun conversationRecipients(thread: String, read: RelayPageRead?, provider: MessageProviderQuery): String? {
        val cursor = provider.query("content://mms-sms/conversations?simple=true", arrayOf("recipient_ids"),
            "_id = ?", arrayOf(thread), null, read) ?: error("unavailable")
        return cursor.use { if (it.moveToFirst()) it.getString(0) else null }
    }

    fun thread(thread: String, read: RelayPageRead?, provider: MessageProviderQuery): List<String>? {
        require(thread.matches(Regex("[0-9]{1,18}"))) { "invalid" }
        read?.check()
        val ids = conversationRecipients(thread, read, provider)?.takeIf(String::isNotBlank)
            ?: if (provider.chats()) ChatStoreReader.recipients(thread, read, provider) else null
        read?.check()
        return ids?.let { canonical(it, read, provider) }
    }
}
