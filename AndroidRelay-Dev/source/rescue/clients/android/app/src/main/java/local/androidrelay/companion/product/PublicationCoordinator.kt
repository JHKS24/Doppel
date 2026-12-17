package local.androidrelay.companion.product

import java.io.File
import local.androidrelay.companion.protocolv2.V2JSON

interface PublicationTarget {
    fun findPending(token: String): String?
    fun createPending(token: String, manifest: FileManifest): String
    fun isPublished(uri: String): Boolean
    fun writeAndVerify(uri: String, manifest: FileManifest, source: File)
    fun verify(uri: String, manifest: FileManifest)
    fun publish(uri: String, manifest: FileManifest)
}

class PublicationCoordinator(private val root: File, private val target: PublicationTarget) {
    fun publish(manifest: FileManifest, source: File): String = synchronized(lock) {
        SafeTransferStore.validate(manifest)
        check(root.mkdirs() || root.isDirectory)
        val journal = File(root, manifest.id + ".json")
        val existing = if (journal.exists()) V2JSON.parse(journal.readBytes()) else null
        if (existing != null && (existing["hash"] != manifest.sha256 || (existing["size"] as Number).toLong() != manifest.size)) throw TransferFailure("source_changed")
        if (existing != null && existing["folderToken"] != manifest.folderToken) throw TransferFailure("conflict")
        fun save(uri: String?, completed: Boolean) = TransferDisk.atomic(journal, V2JSON.encodeObject(mapOf(
            "hash" to manifest.sha256, "size" to manifest.size, "uri" to uri, "completed" to completed, "folderToken" to manifest.folderToken)))
        if (existing == null) save(null, false)
        val token = ".android-relay-" + manifest.id
        var uri = existing?.get("uri") as? String ?: target.findPending(token)
            ?: target.createPending(token, manifest)
        if (existing?.get("completed") == true) {
            target.verify(uri, manifest)
            return@synchronized uri
        }
        save(uri, false)
        val published = try { target.isPublished(uri) }
        catch (error: TransferFailure) {
            if (error.reason != "not_found") throw error
            save(null, false)
            uri = target.findPending(token)?.takeIf { it != uri } ?: target.createPending(token, manifest)
            save(uri, false)
            false
        }
        if (published) target.verify(uri, manifest)
        else {
            target.writeAndVerify(uri, manifest, source)
            target.publish(uri, manifest)
        }
        save(uri, true)
        uri
    }
    companion object { private val lock = Any() }
}
