package local.androidrelay.companion.device

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.provider.CallLog
import org.json.JSONArray
import org.json.JSONObject

data class CallHistoryEntry(
    val id: String,
    val number: String,
    val displayName: String?,
    val direction: String,
    val startedAtEpochMilliseconds: Long,
    val durationSeconds: Int,
)

object CallHistoryReader {
    fun latestTimestamp(context: Context): Long = latestValue(
        context = context,
        permission = Manifest.permission.READ_CALL_LOG,
        uri = CallLog.Calls.CONTENT_URI,
        column = CallLog.Calls.DATE,
    )

    fun snapshot(context: Context, limit: Int = 100): JSONObject {
        val granted = hasAccess(context)
        val result = JSONObject().put("permissionGranted", granted)
        if (!granted) return result.put("requiredPermission", "READ_CALL_LOG").put("calls", JSONArray())

        val values = JSONArray()
        read(context, limit).forEach { entry -> values.put(entry.toJSON()) }
        return result.put("calls", values)
    }

    fun read(context: Context, limit: Int = 50): List<CallHistoryEntry> = read(context, limit) { columns, order ->
        context.contentResolver.query(CallLog.Calls.CONTENT_URI, columns, null, null, order)
    }

    internal fun read(context: Context, limit: Int,
                      contactName: (String) -> String? = { local.androidrelay.companion.messages.MessageStoreReader.contactName(context, it) },
                      query: (Array<String>, String) -> android.database.Cursor?): List<CallHistoryEntry> {
        if (!hasAccess(context)) return emptyList()
        val canReadContacts = context.checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED
        val names = mutableMapOf<String, String?>()

        val columns = arrayOf(
            CallLog.Calls._ID,
            CallLog.Calls.NUMBER,
            CallLog.Calls.CACHED_NAME,
            CallLog.Calls.TYPE,
            CallLog.Calls.DATE,
            CallLog.Calls.DURATION,
        )
        return query(columns, "${CallLog.Calls.DATE} DESC, ${CallLog.Calls._ID} DESC")?.use { cursor ->
            val entries = mutableListOf<CallHistoryEntry>()
            val idIndex = cursor.getColumnIndexOrThrow(CallLog.Calls._ID)
            val numberIndex = cursor.getColumnIndexOrThrow(CallLog.Calls.NUMBER)
            val nameIndex = cursor.getColumnIndexOrThrow(CallLog.Calls.CACHED_NAME)
            val typeIndex = cursor.getColumnIndexOrThrow(CallLog.Calls.TYPE)
            val dateIndex = cursor.getColumnIndexOrThrow(CallLog.Calls.DATE)
            val durationIndex = cursor.getColumnIndexOrThrow(CallLog.Calls.DURATION)
            while (cursor.moveToNext() && entries.size < limit.coerceIn(1, 200)) {
                val number = cursor.getString(numberIndex).orEmpty()
                if (canReadContacts && !names.containsKey(number)) {
                    names[number] = contactName(number)?.takeIf(String::isNotBlank)
                }
                entries += CallHistoryEntry(
                    id = cursor.getLong(idIndex).toString(),
                    number = number,
                    displayName = names[number] ?: cursor.getString(nameIndex)?.takeIf(String::isNotBlank),
                    direction = typeLabel(cursor.getInt(typeIndex)),
                    startedAtEpochMilliseconds = cursor.getLong(dateIndex).coerceAtLeast(0),
                    durationSeconds = cursor.getInt(durationIndex).coerceAtLeast(0),
                )
            }
            entries
        } ?: error("unavailable")
    }

    private fun CallHistoryEntry.toJSON(): JSONObject = JSONObject().apply {
        put("id", id)
        put("number", number)
        put("displayName", displayName)
        put("direction", direction)
        put("startedAtEpochMilliseconds", startedAtEpochMilliseconds)
        put("durationSeconds", durationSeconds)
    }

    private fun hasAccess(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED

    private fun latestValue(
        context: Context,
        permission: String,
        uri: android.net.Uri,
        column: String,
    ): Long {
        if (context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) return 0
        return context.contentResolver.query(uri, arrayOf(column), null, null, "$column DESC")?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getLong(0).coerceAtLeast(0) else 0
        } ?: 0
    }

    private fun typeLabel(type: Int): String = when (type) {
        CallLog.Calls.INCOMING_TYPE -> "incoming"
        CallLog.Calls.OUTGOING_TYPE -> "outgoing"
        CallLog.Calls.MISSED_TYPE -> "missed"
        CallLog.Calls.REJECTED_TYPE -> "rejected"
        else -> "unknown"
    }
}
