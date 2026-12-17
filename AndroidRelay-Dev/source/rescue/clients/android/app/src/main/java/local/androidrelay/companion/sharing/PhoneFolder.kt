package local.androidrelay.companion.sharing

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardOpenOption
import java.security.MessageDigest
import local.androidrelay.companion.product.FileManifest
import local.androidrelay.companion.product.PublicationCoordinator
import local.androidrelay.companion.product.PublicationTarget
import local.androidrelay.companion.product.SafeTransferStore
import local.androidrelay.companion.product.TransferFailure
import local.androidrelay.companion.relay.RelayPagedSources

internal class PhoneFolder(private val context: Context, private val token: String) {
    private val parent = RecentShareCatalog.writeTarget(context, token)
    private val resolver get() = context.contentResolver
    private val local = if (parent.scheme == "file") File(requireNotNull(parent.path)) else null

    private fun child(name: String): Uri? {
        if (local != null) {
            val file = File(local, name)
            if (Files.isSymbolicLink(file.toPath())) throw TransferFailure("permission")
            return if (file.exists()) Uri.fromFile(file) else null
        }
        var match: Uri? = null
        RecentDocumentChildren.forEach(context, parent, DocumentsContract.getDocumentId(parent), null) {
            if (it.name == name) match = it.uri
        }
        return match
    }

    private fun createDocument(name: String, mime: String): Uri =
        DocumentsContract.createDocument(resolver, parent, mime, name) ?: throw TransferFailure("unavailable")

    private fun displayName(uri: Uri): String =
        resolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: throw TransferFailure("not_found")

    fun createDirectory(name: String): String {
        val created = if (local != null) PhoneFolderNames.createDirectory(local, name).name else {
            SafeTransferStore.validName(name)
            if (child(name) != null) throw TransferFailure("name_taken")
            displayName(createDocument(name, DocumentsContract.Document.MIME_TYPE_DIR))
        }
        RelayPagedSources.invalidate("recent")
        return created
    }

    fun receive(manifest: FileManifest, source: File): String {
        val destination = object : PublicationTarget {
            override fun findPending(token: String): String? = null
            override fun createPending(token: String, manifest: FileManifest): String {
                if (child(manifest.name) != null) throw TransferFailure("name_taken")
                return if (local != null) Uri.fromFile(File.createTempFile(".doppel-", ".part", local)).toString()
                    else createDocument(token, manifest.mime).toString()
            }

            override fun isPublished(uri: String): Boolean {
                if (child(manifest.name) != null) return true
                if (local != null && !File(requireNotNull(Uri.parse(uri).path)).exists()) throw TransferFailure("not_found")
                return false
            }

            override fun writeAndVerify(uri: String, manifest: FileManifest, source: File) {
                val target = Uri.parse(uri)
                val stream = if (local == null) resolver.openOutputStream(target, "wt") else {
                    val pending = File(requireNotNull(target.path))
                    if (pending.parentFile != local) throw TransferFailure("permission")
                    Files.newOutputStream(pending.toPath(), StandardOpenOption.WRITE, StandardOpenOption.TRUNCATE_EXISTING,
                        LinkOption.NOFOLLOW_LINKS)
                }
                (stream ?: throw TransferFailure("space")).use { out -> source.inputStream().use { it.copyTo(out, 128 * 1024) } }
                verifyBytes(target, manifest)
            }

            override fun publish(uri: String, manifest: FileManifest) {
                RecentShareCatalog.writeTarget(context, token)
                val pending = Uri.parse(uri)
                if (child(manifest.name) != null) throw TransferFailure("name_taken")
                if (local != null) {
                    Files.move(File(requireNotNull(pending.path)).toPath(), File(local, manifest.name).toPath())
                } else {
                    val final = DocumentsContract.renameDocument(resolver, pending, manifest.name)
                        ?: throw TransferFailure("unavailable")
                    if (displayName(final) != manifest.name) throw TransferFailure("name_taken")
                }
            }

            override fun verify(uri: String, manifest: FileManifest) {
                verifyBytes(child(manifest.name) ?: throw TransferFailure("not_found"), manifest)
            }
        }
        PublicationCoordinator(File(context.filesDir, "file-publications.v2"), destination).publish(manifest, source)
        if (local != null && (manifest.mime.startsWith("image/") || manifest.mime.startsWith("video/"))) {
            android.media.MediaScannerConnection.scanFile(context, arrayOf(File(local, manifest.name).path), arrayOf(manifest.mime), null)
        }
        RelayPagedSources.invalidate("recent")
        return (child(manifest.name) ?: throw TransferFailure("not_found")).toString()
    }

    private fun verifyBytes(uri: Uri, manifest: FileManifest) {
        val digest = MessageDigest.getInstance("SHA-256")
        val stream = if (local == null) resolver.openInputStream(uri) else
            Files.newInputStream(File(requireNotNull(uri.path)).toPath(), LinkOption.NOFOLLOW_LINKS)
        var count = 0L
        (stream ?: throw TransferFailure("not_found")).use { input ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                count += n
                if (count > manifest.size) throw TransferFailure("corrupt")
                digest.update(buffer, 0, n)
            }
        }
        if (count != manifest.size || digest.digest().joinToString("") { "%02x".format(it) } != manifest.sha256)
            throw TransferFailure("corrupt")
    }
}
