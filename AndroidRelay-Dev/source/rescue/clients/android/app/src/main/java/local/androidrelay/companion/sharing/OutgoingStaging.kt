package local.androidrelay.companion.sharing

import java.io.File
import org.json.JSONObject
import local.androidrelay.companion.product.TransferFailure

class OutgoingStaging(private val root: File, private val now: () -> Long = System::currentTimeMillis,
                      private val budget: Long = 2L * 1024 * 1024 * 1024, private val limit: Int = 4096) {
    fun manifest(id: String): SharedFileManifest {
        val directory = File(root, SharingValidation.id(id))
        if (!File(directory, "manifest.json").isFile) throw TransferFailure("not_found")
        if (now() - directory.lastModified() > 86_400_000) throw TransferFailure("expired")
        return SharedFileManifest.parse(JSONObject(File(directory, "manifest.json").readText()))
    }
    fun touch(id: String) = synchronized(lock) {
        val directory = File(root, SharingValidation.id(id))
        val time = now()
        if (time < directory.lastModified() || time - directory.lastModified() >= 60_000) {
            if (!directory.setLastModified(time)) throw TransferFailure("unavailable")
        }
    }
    fun admit() = synchronized(lock) {
        sweep()
        if (root.listFiles().orEmpty().count { it.isDirectory } >= limit) throw TransferFailure("busy")
        checkBytes(null, 0)
    }
    fun checkBytes(directory: File?, next: Long) = synchronized(lock) {
        val used = root.listFiles().orEmpty().filter { it.isDirectory && it != directory }.sumOf { File(it, "body").length() }
        if (next > budget - used || next > 2L * 1024 * 1024 * 1024) throw TransferFailure("space")
    }
    fun sweep() = synchronized(lock) {
        root.listFiles().orEmpty().filter { it.isDirectory && now() - it.lastModified() > 86_400_000 &&
            !local.androidrelay.companion.product.TransferStagingBudget.isOutgoingReserved(it) }
            .forEach { if (!it.deleteRecursively()) throw TransferFailure("space") }
    }
    companion object { private val lock = Any() }
}
