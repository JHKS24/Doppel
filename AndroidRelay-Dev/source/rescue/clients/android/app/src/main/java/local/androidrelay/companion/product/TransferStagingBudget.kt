package local.androidrelay.companion.product

import java.io.DataInputStream
import java.io.File
import local.androidrelay.companion.protocolv2.V2JSON
import org.json.JSONObject

object TransferStagingBudget {
    val lock = Any()
    const val LIMIT = 2L * 1024 * 1024 * 1024
    private val outgoing = java.util.concurrent.ConcurrentHashMap<File, Long>()
    fun isOutgoingReserved(directory: File) = outgoing.containsKey(directory.absoluteFile)
    fun reserveOutgoing(app: File, directory: File, bytes: Long, limit: Long = LIMIT, blockBytes: Long = 1): Long = synchronized(lock) {
        require(bytes >= 0 && blockBytes in 1..LIMIT)
        val key = directory.absoluteFile
        val accounted = maxOf(outgoing[key] ?: 0, File(directory, "body").length())
        val capacity = minOf(LIMIT, limit - (reserved(app) - accounted))
        if (bytes > capacity) throw TransferFailure("space")
        val reservation = minOf(capacity, ((bytes + blockBytes - 1) / blockBytes) * blockBytes)
        outgoing[key] = reservation
        reservation
    }
    fun releaseOutgoing(directory: File) = synchronized(lock) { outgoing.remove(directory.absoluteFile); Unit }
    fun reserved(app: File, excludingBulk: File? = null): Long {
        var total = 0L
        File(app, "gateway-updates").listFiles().orEmpty().forEach { pairing ->
            pairing.listFiles().orEmpty().forEach { total += it.length() }
        }
        File(app, "sharing/outgoing").listFiles().orEmpty().forEach {
            total += maxOf(File(it, "body").length(), outgoing[it.absoluteFile] ?: 0)
        }
        File(app, "sharing/incoming").listFiles().orEmpty().filter { !File(it, "receipt.json").exists() }.forEach {
            val m = File(it, "manifest.json")
            if (m.isFile) total += JSONObject(m.readText()).getLong("byteCount")
        }
        val legacy = File(app, "product-transfers.v1")
        legacy.listFiles().orEmpty().filter { it.extension in listOf("in", "out") }.forEach {
            if (it.extension == "out" || (!File(legacy, it.nameWithoutExtension + ".done").exists() && !File(legacy, it.nameWithoutExtension + ".cancel").exists())) {
                total += DataInputStream(it.inputStream()).use { input -> check(input.readInt() == 1); input.readUTF(); input.readLong() }
            }
        }
        File(app, "bulk-transfers.v2").listFiles().orEmpty().filter { it != excludingBulk }.forEach { pairing ->
            pairing.listFiles().orEmpty().filter { it.extension == "json" }.forEach {
                val m = V2JSON.parse(it.readBytes())
                if (m["outgoing"] != true && m["state"] !in listOf("completed", "cancelled", "expired", "failed")) {
                    total += ((m["offer"] as Map<*, *>)["size"] as Number).toLong()
                }
            }
        }
        return total
    }
}
