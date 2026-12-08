package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.TransferStagingBudget
import local.androidrelay.companion.product.TransferFailure

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.io.RandomAccessFile
import local.androidrelay.companion.product.ProductSignals

class OutgoingFileStore(private val context: Context) {
    private val root = File(context.filesDir, "sharing/outgoing").apply { check(mkdirs() || isDirectory) }
    private val staging = OutgoingStaging(root)
    init { staging.sweep() }

    fun stage(uri: Uri, feature: String = SharingPreferences.FILES, authorize: () -> Unit = {}, mimeType: String? = null): SharedFileManifest {
        val prepared = prepare(uri, feature, authorize, mimeType)
        try { authorize(); return publish(prepared) } finally { discard(prepared) }
    }

    internal class Prepared internal constructor(internal val directory: File, internal val manifest: SharedFileManifest,
        internal val feature: String) { internal var published = false }

    internal fun prepare(uri: Uri, feature: String, authorize: () -> Unit, mimeType: String?): Prepared {
        require(uri.scheme == "content")
        authorize()
        val resolver = context.contentResolver
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: UiText.text("공유 파일")
        authorize()
        val normalizedName = java.text.Normalizer.normalize(name, java.text.Normalizer.Form.NFC)
        ShareFileProblems.name(normalizedName)?.let { throw ShareFileInputException(it) }
        return prepareSource(normalizedName, mimeType ?: resolver.getType(uri) ?: "application/octet-stream", feature, authorize) {
            checkNotNull(resolver.openInputStream(uri))
        }
    }

    internal fun stageFile(file: File, feature: String, authorize: () -> Unit): SharedFileManifest {
        val prepared = prepareSource(file.name, android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase())
            ?: "application/octet-stream", feature, authorize) {
            java.nio.file.Files.newInputStream(file.toPath(), java.nio.file.LinkOption.NOFOLLOW_LINKS)
        }
        try { authorize(); return publish(prepared) } finally { discard(prepared) }
    }

    internal fun publish(prepared: Prepared): SharedFileManifest = synchronized(TransferStagingBudget.lock) {
        requireFeature(prepared.feature)
        check(!prepared.published && prepared.directory.parentFile == root)
        check(File(prepared.directory, "manifest.pending").renameTo(File(prepared.directory, "manifest.json")))
        prepared.published = true
        ProductSignals.outgoingTransfersChanged()
        prepared.manifest
    }

    internal fun discard(prepared: Prepared) = synchronized(TransferStagingBudget.lock) {
        if (!prepared.published) prepared.directory.deleteRecursively()
        Unit
    }

    private fun prepareSource(name: String, mime: String, feature: String, authorize: () -> Unit,
        open: () -> java.io.InputStream): Prepared {
        requireFeature(feature); authorize()
        val transferName = SharingValidation.transferName(name)
        val directory = synchronized(TransferStagingBudget.lock) {
            staging.admit()
            directory(UUID.randomUUID().toString()).also {
                check(it.mkdir())
                try { TransferStagingBudget.reserveOutgoing(context.filesDir, it, 0) }
                catch (error: Exception) { it.deleteRecursively(); throw error }
            }
        }
        try {
            val copied = OutgoingFileCopy.copy(context.filesDir, directory, { requireFeature(feature); authorize() }, open)
            val manifest = SharedFileManifest(directory.name, transferName, copied.size, copied.sha256, mime)
            val atomic = AtomicFile(File(directory, "manifest.pending"))
            val output = atomic.startWrite()
            try { output.write(manifest.json().toString().toByteArray()); atomic.finishWrite(output) }
            catch (error: Exception) { atomic.failWrite(output); throw error }
            requireFeature(feature); authorize()
            return Prepared(directory, manifest, feature)
        } catch (error: Exception) { directory.deleteRecursively(); throw error }
        finally { TransferStagingBudget.releaseOutgoing(directory) }
    }

    fun stageBytes(name: String, mimeType: String, bytes: ByteArray, feature: String = "photos"): SharedFileManifest {
        require(mimeType.isNotEmpty() && mimeType.toByteArray(Charsets.UTF_8).size <= 255)
        val prepared = prepareSource(name, mimeType, feature, {}) { bytes.inputStream() }
        try { return publish(prepared) } finally { discard(prepared) }
    }

    fun list(): JSONObject {
        enabled()
        val files = JSONArray()
        manifests().filter(::allowed).forEach { files.put(it.json()) }
        return JSONObject().put("schemaVersion", SharingValidation.SCHEMA_VERSION).put("files", files)
    }

    fun open(id: String): ParcelFileDescriptor {
        enabled()
        val manifest = manifest(id)
        requireAllowed(manifest)
        staging.touch(id)
        val directory = directory(id)
        check(File(directory, "manifest.json").isFile)
        return local.androidrelay.companion.bridge.PolicyBoundFilePipe.open(File(directory, "body")) { allowed(manifest) }
    }

    fun read(id: String, offset: Long, length: Int): ByteArray = readWindow(id) { read -> read(offset, length) }

    fun <T> readWindow(id: String, consume: ((Long, Int) -> ByteArray) -> T): T {
        enabled()
        val manifest = manifest(id)
        requireAllowed(manifest)
        staging.touch(id)
        return OutgoingFileWindow.read(File(directory(id), "body"), manifest.byteCount,
            allowed = { enabled(); requireAllowed(manifest) }, consume = consume)
    }

    fun manifest(id: String): SharedFileManifest = staging.manifest(id)

    fun acknowledge(id: String) {
        val directory = directory(id)
        check(!directory.exists() || directory.deleteRecursively())
        ProductSignals.outgoingTransfersChanged()
    }

    private fun directory(id: String) = File(root, SharingValidation.id(id))
    private fun manifests(): List<SharedFileManifest> = root.listFiles().orEmpty()
        .filter { File(it, "manifest.json").isFile }
        .sortedByDescending { it.lastModified() }
        .take(MAX_OUTGOING_FILES)
        .map { SharedFileManifest.parse(JSONObject(File(it, "manifest.json").readText())) }
    private fun enabled() {
        val settings = local.androidrelay.companion.product.ProductSettings(context)
        if (!settings.connected || (!settings.enabled("files") && !settings.enabled("photos"))) {
            throw SharingDisabledException()
        }
    }
    private fun allowed(manifest: SharedFileManifest): Boolean {
        val settings = local.androidrelay.companion.product.ProductSettings(context)
        return settings.allows("files") || (settings.allows("photos") && PhotosMimePolicy.supports(manifest.mimeType))
    }
    private fun requireAllowed(manifest: SharedFileManifest) { if (!allowed(manifest)) throw SharingDisabledException() }
    private fun requireFeature(feature: String) {
        when (feature) {
            "photos" -> if (!local.androidrelay.companion.product.ProductSettings(context).allows("photos")) throw SharingDisabledException()
            else -> SharingPreferences.requireEnabled(context, SharingPreferences.FILES)
        }
    }

    companion object {
        private const val MAX_OUTGOING_FILES = 200
    }
}
