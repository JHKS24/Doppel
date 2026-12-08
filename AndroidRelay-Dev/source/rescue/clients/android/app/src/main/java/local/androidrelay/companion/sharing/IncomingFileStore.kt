package local.androidrelay.companion.sharing

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import local.androidrelay.companion.product.TransferStagingBudget
import local.androidrelay.companion.product.TransferFailure

class IncomingFileStore(private val context: Context) {
    private val root = File(context.filesDir, "sharing/incoming").apply { check(mkdirs() || isDirectory) }

    init { IncomingStaging(root).sweep() }

    @Synchronized
    fun prepare(manifest: SharedFileManifest) = synchronized(TransferStagingBudget.lock) {
        enabled()
        val reserved = TransferStagingBudget.reserved(context.filesDir)
        if (manifest.byteCount > TransferStagingBudget.LIMIT - reserved || manifest.byteCount > (root.usableSpace - reserved).coerceAtLeast(0) / 2) throw TransferFailure("space")
        if (root.listFiles().orEmpty().size >= 4096) throw TransferFailure("busy")
        val directory = directory(manifest.transferID)
        check(directory.mkdir()) { "Transfer already exists" }
        try {
            val file = AtomicFile(File(directory, "manifest.json"))
            val stream = file.startWrite()
            try { stream.write(manifest.json().toString().toByteArray()); file.finishWrite(stream) }
            catch (error: Exception) { file.failWrite(stream); throw error }
        } catch (error: Exception) { directory.deleteRecursively(); throw error }
    }

    @Synchronized
    fun open(id: String): ParcelFileDescriptor {
        enabled()
        val directory = directory(id)
        check(File(directory, "manifest.json").isFile)
        check(!File(directory, "receipt.json").exists()) { "Already saved" }
        return ParcelFileDescriptor.open(File(directory, "body.part"),
            ParcelFileDescriptor.MODE_WRITE_ONLY or ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_TRUNCATE)
    }

    @Synchronized
    fun commit(id: String) {
        enabled()
        val directory = directory(id)
        val receipt = File(directory, "receipt.json")
        if (receipt.isFile) return
        val manifest = SharedFileManifest.parse(JSONObject(File(directory, "manifest.json").readText()))
        val partial = File(directory, "body.part")
        check(partial.isFile && partial.length() == manifest.byteCount) { "Size mismatch" }
        check(FileDigests.sha256(partial) == manifest.sha256) { "Hash mismatch" }
        enabled()
        val target = publish(partial, manifest)
        val atomic = AtomicFile(receipt)
        val output = atomic.startWrite()
        try {
            output.write(JSONObject().put("uri", target.toString()).toString().toByteArray())
            atomic.finishWrite(output)
        } catch (error: Exception) { atomic.failWrite(output); throw error }
        partial.delete()
    }

    private fun publish(file: File, manifest: SharedFileManifest): Uri = Uri.parse(
        local.androidrelay.companion.product.DownloadPublisher(context).publish(
            local.androidrelay.companion.product.FileManifest(manifest.transferID, manifest.name,
                manifest.byteCount, manifest.sha256, manifest.mimeType), file))

    @Synchronized
    fun cancel(id: String) {
        val directory = directory(id)
        check(!directory.exists() || directory.deleteRecursively())
    }

    private fun directory(id: String): File = File(root, SharingValidation.id(id))
    private fun enabled() = SharingPreferences.requireEnabled(context, SharingPreferences.FILES)
}
