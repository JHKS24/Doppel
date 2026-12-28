package local.androidrelay.companion.messages

import local.androidrelay.companion.UiText

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract
import android.provider.Telephony
import org.json.JSONArray
import org.json.JSONObject

object MessageStoreReader {
    fun latestTimestamp(context: Context): Long {
        if (!canReadMessages(context)) return 0
        return context.contentResolver.query(
            Telephony.Sms.CONTENT_URI,
            arrayOf(Telephony.Sms.DATE),
            null,
            null,
            "${Telephony.Sms.DATE} DESC",
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getLong(0).coerceAtLeast(0) else 0
        } ?: 0
    }

    fun threads(context: Context): JSONObject {
        if (!canReadMessages(context)) return denied("READ_SMS")

        data class MutableThread(
            val id: String,
            var address: String,
            var lastMessage: MessagePreview,
            var updatedAt: Long,
            var unreadCount: Int,
        )

        val threads = linkedMapOf<String, MutableThread>()
        (context.contentResolver.query(
            Telephony.Sms.CONTENT_URI,
            arrayOf(
                Telephony.Sms.THREAD_ID,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.TYPE,
                Telephony.Sms.READ,
            ),
            null,
            null,
            "${Telephony.Sms.DATE} DESC",
        ) ?: error("unavailable")).use { cursor ->
            val threadIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.THREAD_ID)
            val addressIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.ADDRESS)
            val bodyIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.BODY)
            val dateIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.DATE)
            val typeIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.TYPE)
            val readIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.READ)
            var scanned = 0
            while (cursor.moveToNext() && scanned++ < MAX_MESSAGES) {
                val threadID = cursor.getLong(threadIndex).toString()
                val type = cursor.getInt(typeIndex)
                val unread = type == Telephony.Sms.MESSAGE_TYPE_INBOX && cursor.getInt(readIndex) == 0
                val existing = threads[threadID]
                if (existing == null) {
                    threads[threadID] = MutableThread(
                        id = threadID,
                        address = cursor.getString(addressIndex).orEmpty(),
                        lastMessage = MessagePreview(cursor.getString(bodyIndex).orEmpty()),
                        updatedAt = cursor.getLong(dateIndex),
                        unreadCount = if (unread) 1 else 0,
                    )
                } else if (unread) {
                    existing.unreadCount += 1
                }
            }
        }

        for (row in MmsStoreReader.rows(context)) {
            val existing = threads[row.thread]
            if (existing == null || row.date > existing.updatedAt) {
                val message = MmsStoreReader.message(context, row)
                val body = message.getString("body")
                val preview = if (body.isNotBlank()) MessagePreview(body)
                    else MessagePreview(UiText.format("첨부 {0}개", message.getJSONArray("attachments").length()), "attachments")
                if (existing == null) threads[row.thread] = MutableThread(row.thread, message.getString("address"), preview, row.date,
                    if (!row.outgoing && !row.read) 1 else 0)
                else { existing.address = message.getString("address"); existing.lastMessage = preview; existing.updatedAt = row.date
                    if (!row.outgoing && !row.read) existing.unreadCount++ }
            } else if (!row.outgoing && !row.read) existing.unreadCount++
        }

        val nameCache = mutableMapOf<String, String?>()
        val values = JSONArray()
        threads.values.sortedByDescending { it.updatedAt }.take(MAX_THREADS).forEach { thread ->
            val name = nameCache.getOrPut(thread.address) { contactName(context, thread.address) }
            values.put(JSONObject().apply {
                put("id", thread.id)
                put("displayName", (name ?: thread.address.ifBlank { UiText.text("알 수 없는 발신자") }).take(MAX_NAME_CHARACTERS))
                put("address", thread.address.take(MAX_ADDRESS_CHARACTERS))
                put("lastMessage", thread.lastMessage.text.take(MAX_PREVIEW_CHARACTERS))
                put("lastMessageKind", thread.lastMessage.kind)
                put("updatedAtEpochMilliseconds", thread.updatedAt)
                put("unreadCount", thread.unreadCount)
            })
        }
        return JSONObject().put("permissionGranted", true).put("threads", values)
    }

    fun messages(context: Context, threadID: String): JSONObject {
        if (!canReadMessages(context)) return denied("READ_SMS")
        val values = JSONArray()
        (context.contentResolver.query(
            Telephony.Sms.CONTENT_URI,
            arrayOf(
                Telephony.Sms._ID,
                Telephony.Sms.THREAD_ID,
                Telephony.Sms.ADDRESS,
                Telephony.Sms.BODY,
                Telephony.Sms.DATE,
                Telephony.Sms.TYPE,
                Telephony.Sms.READ,
            ),
            "${Telephony.Sms.THREAD_ID} = ?",
            arrayOf(threadID),
            "${Telephony.Sms.DATE} DESC",
        ) ?: error("unavailable")).use { cursor ->
            val idIndex = cursor.getColumnIndexOrThrow(Telephony.Sms._ID)
            val addressIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.ADDRESS)
            val bodyIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.BODY)
            val dateIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.DATE)
            val typeIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.TYPE)
            val readIndex = cursor.getColumnIndexOrThrow(Telephony.Sms.READ)
            var scanned = 0
            while (cursor.moveToNext() && scanned++ < MAX_THREAD_MESSAGES) {
                val type = cursor.getInt(typeIndex)
                val body = cursor.getString(bodyIndex).orEmpty()
                values.put(JSONObject().apply {
                    put("id", cursor.getLong(idIndex).toString())
                    put("threadID", threadID)
                    put("address", cursor.getString(addressIndex).orEmpty().take(MAX_ADDRESS_CHARACTERS))
                    put("body", body.take(MAX_BODY_CHARACTERS))
                    if (body.length > MAX_BODY_CHARACTERS) put("partial", true)
                    put("sentAtEpochMilliseconds", cursor.getLong(dateIndex))
                    put("isOutgoing", type != Telephony.Sms.MESSAGE_TYPE_INBOX)
                    put("isUnread", type == Telephony.Sms.MESSAGE_TYPE_INBOX && cursor.getInt(readIndex) == 0)
                })
            }
        }
        MmsStoreReader.rows(context, threadID).forEach { values.put(MmsStoreReader.message(context, it)) }
        val recent = (0 until values.length()).map { values.getJSONObject(it) }
            .sortedByDescending { it.getLong("sentAtEpochMilliseconds") }.take(MAX_THREAD_MESSAGES)
            .sortedBy { it.getLong("sentAtEpochMilliseconds") }
        return JSONObject().put("permissionGranted", true).put("messages", JSONArray(recent))
    }

    fun requireReplyAllowed(context: Context, p: JSONObject, mms: Boolean = false) {
        val thread = p.optString("threadID")
        val participants = if (thread.isNotEmpty()) {
            check(canReadMessages(context)) { "permission" }
            MessageProviderReader.participants(context, thread)
        } else null
        MessageReplyRecipients.validate(p.getString("number"), participants, mms, PhoneNumberIdentity.country(context))
    }

    private fun canReadMessages(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

    internal fun contactName(context: Context, address: String): String? {
        if (context.checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) return null
        val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(address))
        return context.contentResolver.query(
            uri,
            arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
    }

    private fun denied(permission: String): JSONObject = JSONObject()
        .put("permissionGranted", false)
        .put("requiredPermission", permission)
        .put("threads", JSONArray())
        .put("messages", JSONArray())

    private const val MAX_MESSAGES = 1_500
    private const val MAX_THREADS = 250
    private const val MAX_THREAD_MESSAGES = 500
    private const val MAX_NAME_CHARACTERS = 200
    private const val MAX_ADDRESS_CHARACTERS = 200
    private const val MAX_PREVIEW_CHARACTERS = 2_000
    private const val MAX_BODY_CHARACTERS = 10_000
}
