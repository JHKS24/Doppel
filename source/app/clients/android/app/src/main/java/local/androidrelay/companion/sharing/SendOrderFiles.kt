package local.androidrelay.companion.sharing

import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

internal enum class SendEnd(val mark: Char) { RECEIVED('r'), FAILED('f'), WITHDRAWN('w'), STALE('s'), CUT('c') }

internal class SendOrder(val id: String, val feature: String, val destination: String, val mac: String?, val items: List<String>,
    val held: List<String> = emptyList(), val at: Long = 0, val given: Boolean = false, val type: String? = null) {
    fun copy(index: Int, turn: Int = 0): String = UUID.nameUUIDFromBytes((if (turn == 0) "$id/$index" else "$id/$index/$turn").toByteArray()).toString()

    fun json(): JSONObject = JSONObject().put("id", id).put("feature", feature).put("to", destination).put("mac", mac).put("at", at)
        .put("items", JSONArray(items)).put("held", JSONArray(held)).put("given", given).put("type", type)

    companion object {
        fun parse(row: JSONObject): SendOrder {
            fun strings(key: String) = row.getJSONArray(key).let { list -> List(list.length()) { list.getString(it) } }
            return SendOrder(SharingValidation.id(row.getString("id")), row.getString("feature"), row.getString("to"),
                row.optString("mac").ifEmpty { null }, strings("items"), strings("held"), row.getLong("at"),
                row.optBoolean("given"), row.optString("type").ifEmpty { null })
        }
    }
}

internal class SendOrderFiles(private val root: File) {
    class Saved(val order: SendOrder, val marks: List<Pair<Int, SendEnd>>, val stopped: Boolean)

    fun add(order: SendOrder) = replace(body(order.id), order.json().toString())

    fun note(id: String, index: Int, end: SendEnd) = append(id, "$index ${end.mark}\n")

    fun stop(id: String) {
        if (body(id).isFile && !body(id).renameTo(stopped(id))) append(id, "$STOP\n")
    }

    fun remove(id: String) {
        body(id).delete()
        stopped(id).delete()
        log(id).delete()
    }

    fun all(): List<Saved> {
        val files = root.listFiles().orEmpty()
        val bodies = files.filter { it.extension == "json" || it.extension == STOP }
        val orders = bodies.mapNotNull { file ->
            val text = runCatching(file::readText).getOrNull() ?: return@mapNotNull null
            runCatching { SendOrder.parse(JSONObject(text)) }.onFailure { file.delete() }.getOrNull()
        }
        val known = bodies.map { it.nameWithoutExtension }.toSet()
        files.filter { it.nameWithoutExtension !in known }.forEach(File::delete)
        return orders.sortedBy { it.at }.map(::read)
    }

    private fun read(order: SendOrder): Saved {
        val file = log(order.id)
        val text = if (file.isFile) file.readText() else ""
        if (text.isNotEmpty() && !text.endsWith('\n')) append(order.id, "\n")
        val rows = text.lines()
        val marks = rows.mapNotNull { row ->
            val index = row.substringBefore(' ').toIntOrNull()?.takeIf { it in order.items.indices } ?: return@mapNotNull null
            val mark = row.substringAfter(' ', "").singleOrNull()
            SendEnd.entries.firstOrNull { it.mark == mark }?.let { index to it }
        }
        return Saved(order, marks, STOP in rows || stopped(order.id).isFile)
    }

    private fun append(id: String, row: String) {
        if (body(id).isFile) FileOutputStream(log(id), true).use { it.write(row.toByteArray()) }
    }

    private fun body(id: String) = File(root, "$id.json")
    private fun stopped(id: String) = File(root, "$id.$STOP")
    private fun log(id: String) = File(root, "$id.log")

    companion object {
        private const val STOP = "stop"

        fun replace(file: File, text: String) {
            file.parentFile?.mkdirs()
            val next = File(file.path + ".new")
            try {
                FileOutputStream(next).use { it.write(text.toByteArray()); it.fd.sync() }
                check(next.renameTo(file)) { "unavailable" }
            } catch (error: Exception) { next.delete(); throw error }
        }
    }
}
