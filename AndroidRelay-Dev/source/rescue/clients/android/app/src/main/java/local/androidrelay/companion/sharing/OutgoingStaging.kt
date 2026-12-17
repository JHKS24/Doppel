package local.androidrelay.companion.sharing

import java.io.File
import org.json.JSONObject
import local.androidrelay.companion.product.TransferFailure

class OutgoingStaging(private val root: File) {
    fun manifest(id: String): SharedFileManifest {
        val directory = File(root, SharingValidation.id(id))
        if (!File(directory, "manifest.json").isFile) throw TransferFailure("not_found")
        return SharedFileManifest.parse(JSONObject(File(directory, "manifest.json").readText()))
    }
}
