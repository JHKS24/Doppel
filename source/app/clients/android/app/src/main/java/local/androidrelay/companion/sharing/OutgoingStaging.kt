package local.androidrelay.companion.sharing

import java.io.File
import org.json.JSONObject
import local.androidrelay.companion.product.TransferFailure

data class OutgoingOwner(val pairingID: String, val macID: String?, val main: Boolean) {
    val key get() = macID ?: pairingID
    fun owns(file: SharedFileManifest) = file.requestedBy == pairingID || (macID != null && file.requestedMac == macID) ||
        (main && file.requestedBy == null)
}

class OutgoingStaging(private val root: File, private val owners: () -> List<OutgoingOwner> = { emptyList() }) {
    fun reclaimUnpublished() {
        for (directory in root.listFiles().orEmpty()) {
            if (!directory.isDirectory || java.nio.file.Files.isSymbolicLink(directory.toPath()) ||
                !java.nio.file.Files.notExists(File(directory, "manifest.json").toPath()) ||
                runCatching { SharingValidation.id(directory.name) }.isFailure) continue
            if (!directory.deleteRecursively()) throw TransferFailure("space")
        }
    }

    fun receiver(requestedBy: String?, requested: Boolean): OutgoingOwner? = owners().firstOrNull {
        if (requestedBy == null) !requested && it.main else it.pairingID == requestedBy
    }

    fun visible(file: SharedFileManifest, owners: List<OutgoingOwner> = owners()) = file.requestedBy == null || owners.any { it.main && it.owns(file) }

    fun accepts(file: SharedFileManifest) = file.requestedBy == null || owners().any { it.owns(file) }

    fun held(id: String): SharedFileManifest {
        val directory = File(root, SharingValidation.id(id))
        if (!File(directory, "manifest.json").isFile) throw TransferFailure("not_found")
        return SharedFileManifest.parse(JSONObject(File(directory, "manifest.json").readText()))
    }

    fun manifest(id: String): SharedFileManifest {
        val file = held(id)
        if (!visible(file)) throw TransferFailure("permission")
        return file
    }

    fun shared(): List<SharedFileManifest> = root.listFiles().orEmpty()
        .filter { File(it, "manifest.json").isFile && !File(it, "requested").exists() }
        .map { directory -> JSONObject(File(directory, "manifest.json").readText()).let { it.optLong("staged", directory.lastModified()) to it } }
        .sortedBy { it.first }
        .map { SharedFileManifest.parse(it.second) }

    fun waiting(owner: OutgoingOwner): List<SharedFileManifest> = shared().filter(owner::owns)
}
