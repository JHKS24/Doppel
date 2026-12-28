package local.androidrelay.companion.messages

import android.Manifest
import android.app.AppOpsManager
import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteException
import android.net.Uri
import android.os.Process
import local.androidrelay.companion.product.ProductDevice
import org.json.JSONObject

internal object MessageReadMark {
    data class Range(val thread: Long, val through: Long)
    private data class Store(val uri: String, val seconds: Boolean = false, val seen: Boolean = false, val chat: Boolean = false) {
        private val box = if (seconds) "msg_box" else "type"
        val selection = "$SELECTION AND $box = 1" + if (chat) " AND ${ChatStoreReader.shownSelection}" else ""
        val required = if (chat) ChatStoreReader.readFilterColumns else setOf(box)
    }

    private const val OP = "android:write_sms"
    private const val SELECTION = "thread_id = ? AND read = 0 AND date <= ?"
    private val missingColumn = Regex("""(?i)\b(no such|unknown|invalid) column\b""")
    private val stores = listOf(Store("content://sms", seen = true), Store("content://mms", seconds = true, seen = true),
        Store(ChatStoreReader.TEXTS, chat = true), Store(ChatStoreReader.FILES, chat = true))

    fun allowed(context: Context): Boolean = try {
        context.getSystemService(AppOpsManager::class.java)
            .unsafeCheckOpNoThrow(OP, Process.myUid(), context.packageName) == AppOpsManager.MODE_ALLOWED
    } catch (_: RuntimeException) { false }

    fun ranges(items: String): List<Range> = items.split(',').map { item ->
        val parts = item.split(':')
        val thread = parts.first().toLongOrNull(); val through = parts.last().toLongOrNull()
        require(parts.size == 2 && thread != null && thread >= 0 && through != null && through > 0) { "invalid" }
        Range(thread, through)
    }

    fun apply(ranges: List<Range>, chats: Boolean, columns: (String) -> Set<String>? = { null },
              update: (String, Boolean, String, Array<String>) -> Int): Int = ranges.sumOf { range ->
        stores.filter { chats || !it.chat }.sumOf { store ->
            val through = if (store.seconds) range.through / 1_000 else range.through
            val args = arrayOf(range.thread.toString(), through.toString())
            try {
                try { update(store.uri, store.seen, store.selection, args) }
                catch (failure: RuntimeException) {
                    if (failure !is SQLiteException && failure !is IllegalArgumentException && failure !is UnsupportedOperationException) throw failure
                    if (!missingColumn.containsMatchIn(failure.message.orEmpty()) &&
                        columns(store.uri)?.containsAll(store.required) != false) throw failure
                    update(store.uri, store.seen, SELECTION, args)
                }
            } catch (failure: RuntimeException) {
                if (!store.chat) throw failure
                MessageProviderDiagnostics.failed(MessageProviderDiagnostics.Stage.OTHER, failure)
                0
            }
        }
    }

    fun mark(context: Context, items: String): JSONObject {
        check(ProductDevice.granted(context, Manifest.permission.READ_SMS)) { "permission" }
        val ranges = ranges(items)
        if (!allowed(context)) return JSONObject().put("allowed", false).put("changed", 0)
        val changed = apply(ranges, ChatStoreReader.installed(context), columns = { uri ->
            context.contentResolver.query(Uri.parse(uri), null, "1 = 0", null, null)?.use { it.columnNames.toSet() }
        }) { uri, seen, selection, args ->
            context.contentResolver.update(Uri.parse(uri), ContentValues().apply {
                put("read", 1); if (seen) put("seen", 1)
            }, selection, args)
        }
        return JSONObject().put("allowed", true).put("changed", changed)
    }
}
