package local.androidrelay.companion.product

import android.database.sqlite.SQLiteDatabase
import java.io.File
import local.androidrelay.companion.protocolv2.V2JSON

internal fun bulkPublicationID(pairing: String, id: String) =
    java.util.UUID.nameUUIDFromBytes((pairing + ":" + id).toByteArray(Charsets.UTF_8)).toString()

internal fun pendingBulkPublications(files: File): Set<String> = buildSet {
    for (store in File(files, "bulk-transfers.v2").listFiles().orEmpty()) {
        for (part in store.list { _, name -> name.endsWith(".part") }.orEmpty())
            add(bulkPublicationID(store.name, part.removeSuffix(".part")))
    }
}

internal interface PublicationRecords {
    fun read(id: String): ByteArray?
    fun write(id: String, value: ByteArray)
}

private class SavedPublications(private val root: File) : PublicationRecords {
    private fun <T> access(action: (SQLiteDatabase) -> T): T = synchronized(lock) {
        SQLiteDatabase.openOrCreateDatabase(File(root, "publications.db"), null).use { db ->
            db.execSQL("CREATE TABLE IF NOT EXISTS publications (id TEXT PRIMARY KEY, receipt BLOB NOT NULL)")
            action(db)
        }
    }

    override fun read(id: String): ByteArray? = access { db ->
        db.rawQuery("SELECT receipt FROM publications WHERE id = ?", arrayOf(id)).use {
            if (it.moveToFirst()) it.getBlob(0) else null
        }
    }

    override fun write(id: String, value: ByteArray) = access { db ->
        db.execSQL("INSERT OR REPLACE INTO publications (rowid, id, receipt) VALUES ((SELECT rowid FROM publications WHERE id = ?), ?, ?)", arrayOf(id, id, value))
        db.rawQuery("SELECT id FROM publications WHERE rowid <= (SELECT MAX(rowid) FROM publications) - 5000", null).use { old ->
            if (!old.moveToFirst()) return@use
            val files = root.parentFile ?: return@use
            val pending = pendingBulkPublications(files)
            do {
                val key = old.getString(0)
                if (key !in pending && !File(files, "product-transfers.v1/$key.part").exists() && !File(files, "sharing/incoming/$key/body.part").exists())
                    db.delete("publications", "id = ?", arrayOf(key))
            } while (old.moveToNext())
        }
    }

    private companion object { val lock = Any() }
}

interface PublicationTarget {
    fun findPending(token: String): String?
    fun createPending(token: String, manifest: FileManifest): String
    fun publishedUri(uri: String, name: String): String?
    fun writeAndVerify(uri: String, manifest: FileManifest, source: File)
    fun discardPending(uri: String)
    fun verify(uri: String, manifest: FileManifest)
    fun publish(uri: String, manifest: FileManifest, rememberName: (String) -> Unit): String
}

internal class PublicationCoordinator(private val root: File, private val target: PublicationTarget,
    private val records: PublicationRecords = SavedPublications(root)) {
    fun publish(manifest: FileManifest, source: File): String = synchronized(File(root, manifest.id).absolutePath.intern()) {
        SafeTransferStore.validate(manifest)
        check(root.mkdirs() || root.isDirectory)
        val legacy = File(root, manifest.id + ".json")
        val receipt = records.read(manifest.id) ?: if (legacy.exists()) legacy.readBytes().also { records.write(manifest.id, it) } else null
        if (legacy.exists()) java.nio.file.Files.delete(legacy.toPath())
        val existing = receipt?.let { V2JSON.parse(it) }
        if (existing != null && (existing["hash"] != manifest.sha256 || (existing["size"] as Number).toLong() != manifest.size)) throw TransferFailure("source_changed")
        if (existing != null && existing["folderToken"] != manifest.folderToken) throw TransferFailure("conflict")
        var name = existing?.get("name") as? String ?: manifest.name
        var written = existing?.get("written") == true
        fun save(uri: String?, completed: Boolean) = records.write(manifest.id, V2JSON.encodeObject(mapOf(
            "hash" to manifest.sha256, "size" to manifest.size, "uri" to uri, "name" to name,
            "written" to (uri != null && written), "completed" to completed, "folderToken" to manifest.folderToken)))
        if (existing == null) save(null, false)
        val token = ".android-relay-" + manifest.id
        fun <T> beforePublication(action: () -> T): T = try {
            action()
        } catch (error: Exception) {
            if (!error.isStorageFull()) throw error
            throw UnpublishedFile("space")
        }
        var uri = existing?.get("uri") as? String ?: target.findPending(token)
            ?: beforePublication { target.createPending(token, manifest) }
        if (existing?.get("completed") == true) {
            if (manifest.folderToken != null && existing["name"] == null) {
                uri = target.publishedUri(uri, name) ?: throw TransferFailure("not_found")
            }
            target.verify(uri, manifest)
            return@synchronized uri
        }
        if (existing?.get("uri") == null) save(uri, false)
        val published = try { target.publishedUri(uri, name) }
        catch (error: TransferFailure) {
            if (written || error.reason != "not_found") throw error
            save(null, false)
            uri = target.findPending(token)?.takeIf { it != uri } ?: beforePublication { target.createPending(token, manifest) }
            save(uri, false)
            null
        }
        if (published != null) {
            target.verify(published, manifest)
            uri = published
        } else {
            if (written) target.verify(uri, manifest)
            try {
                if (!written) {
                    beforePublication { target.writeAndVerify(uri, manifest, source) }
                    written = true
                    save(uri, false)
                }
                uri = target.publish(uri, manifest) { chosen ->
                    if (name != chosen) {
                        name = chosen
                        save(uri, false)
                    }
                }
            } catch (failure: Exception) {
                var discarded = false
                runCatching {
                    if (!written || failure is UnpublishedFile || target.publishedUri(uri, name) == null) { target.discardPending(uri); save(null, false); discarded = true }
                }
                if (written && discarded) throw UnpublishedFile((failure as? TransferFailure)?.reason ?: "unavailable")
                throw failure
            }
        }
        save(uri, true)
        uri
    }
}
