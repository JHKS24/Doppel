package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.TransferStagingBudget
import local.androidrelay.companion.product.TransferFailure

import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.io.RandomAccessFile
import java.util.concurrent.atomic.AtomicLong
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.send.Sending
import local.androidrelay.companion.relay.RelayConfigurationStore

class OutgoingFileStore internal constructor(private val context: Context,
    private val preparations: RequestedPreparations = RequestedPreparations.shared,
    private val held: HeldOriginal = HeldOriginal.shared,
    private val settled: (OutgoingOrigin, SharedFileManifest, SendEnd) -> Unit = { origin, file, end -> Sending.settled(context, origin, file, end) },
    private val photos: (List<Long>) -> List<PhotoNumber> = { photoNumbers(context, it) },
    private val leaving: (String) -> Boolean = { Sending.line?.leaving(it) == true },
    private val openOriginal: (RequestedSource) -> OutgoingOriginal = {
        if (it.token.isEmpty()) openPicked(context, it.uri) else RecentShareCatalog.openOriginal(context, it)
    }) {
    constructor(context: Context) : this(context, RequestedPreparations.shared)
    private val root = File(context.filesDir, "sharing/outgoing").apply { check(mkdirs() || isDirectory) }
    private val staging = OutgoingStaging(root, ::owners)
    private fun owners(): List<OutgoingOwner> {
        val main = RelayConfigurationStore.primaryPairingID(context)
        return RelayConfigurationStore.loadProfiles(context).map { OutgoingOwner(it.pairingID, it.configuration.macID, it.pairingID == main) }
    }
    private companion object {
        const val REQUESTED_LIFETIME_MILLIS = 24L * 60 * 60 * 1_000
        var reclaimed = false
        val removal = Any()
        val staged = AtomicLong()

        fun photoNumbers(context: Context, ids: List<Long>): List<PhotoNumber> = if (ids.isEmpty()) emptyList() else runCatching {
            context.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DATE_MODIFIED),
                "${MediaStore.Images.Media._ID} IN (${ids.joinToString(",")})", null, null)?.use { row ->
                buildList { while (row.moveToNext()) if (!row.isNull(1)) add(PhotoNumber(row.getLong(0), row.getLong(1))) }
            }
        }.getOrNull().orEmpty()

        fun <T> present(open: () -> T): T = try { open() } catch (error: Exception) {
            if (error is SecurityException || error is IllegalStateException || error is java.io.FileNotFoundException || error is java.nio.file.NoSuchFileException)
                throw TransferFailure("not_found")
            throw error
        }

        fun openPicked(context: Context, uri: String): OutgoingOriginal = present {
            val source = Uri.parse(uri)
            if (source.scheme == "file") OutgoingOriginal.open(RecentShareCatalog.phoneFile(context, source)) else OutgoingOriginal.open(context, source)
        } ?: throw TransferFailure("source_changed")
    }

    internal fun stagePicked(order: SendOrder, index: Int, id: String, to: String?, proceed: () -> Unit, room: (Long) -> Unit, progress: (Float) -> Unit,
        cancellation: CancellationSignal? = null): Long {
        requireFeature(order.feature)
        val uri = Uri.parse(order.items[index])
        val file = if (uri.scheme == "file") present { RecentShareCatalog.phoneFile(context, uri) } else null
        val details = file?.let { shareName(it.name) to it.length() } ?: contentDetails(uri, proceed, cancellation)
        val mime = (file?.let(RecentShareCatalog::mimeOf) ?: ShareFileRoutes.resolveMime(context.contentResolver.getType(uri), order.type))
            .takeIf { '*' !in it && it.length in 1..255 } ?: "application/octet-stream"
        ProductSettings(context).let { require(ShareFileRoute.ORIGINAL_FILE in ShareFileRoutes.choices(listOf(mime), false, it.enabled("files"), it.enabled("photos"))) }
        val photo = photoNumber(uri)
        val original = present { if (file == null) ownPhoto(uri, order.given) else OutgoingOriginal.open(file) }
        return stagePicked(order, index, id, to, details.first, mime, photo, original, original?.size ?: details.second, proceed, room, progress, cancellation) {
            checkNotNull(context.contentResolver.openAssetFileDescriptor(uri, "r", cancellation)).createInputStream()
        }
    }

    internal fun stagePicked(order: SendOrder, index: Int, id: String, to: String?, name: String, mime: String?, photo: PhotoNumber?, original: OutgoingOriginal?,
        size: Long, proceed: () -> Unit, room: (Long) -> Unit, progress: (Float) -> Unit, cancellation: CancellationSignal? = null, open: () -> java.io.InputStream): Long = original.use {
        if (File(directory(id), "manifest.json").isFile) return copied(id)
        if (original == null) room(size)
        synchronized(TransferStagingBudget.lock) { directory(id).deleteRecursively() }
        val prepared = prepareSource(name, mime ?: "application/octet-stream", order.feature, proceed, to, id,
            origin = OutgoingOrigin(order.id, index, photo, original?.let { RequestedSource(order.feature, order.items[index], "") }), original = original,
            progress = { done -> progress(if (size > 0) (done.toFloat() / size).coerceIn(0f, 1f) else 0f) }, cancellation = cancellation, open = open)
        try {
            proceed()
            if (prepared.manifest.byteCount < size) throw TransferFailure("source_changed")
            publish(prepared)
        } finally { discard(prepared) }
        copied(id)
    }

    internal fun copies(): Map<String, Long> = root.listFiles().orEmpty().filter { File(it, "manifest.json").isFile }.associate { it.name to copied(it.name) }

    private fun copied(id: String) = File(directory(id), "body").length()

    internal fun room(): Long = root.usableSpace

    internal fun permits(feature: String) = runCatching { requireFeature(feature) }.isSuccess

    private fun ownPhoto(uri: Uri, given: Boolean): OutgoingOriginal? =
        if (uri.authority != MediaStore.AUTHORITY || PhotoNumber.idOf(uri.toString()) == null || !ProductPermissions.hasPhotoAccess(context) ||
            given && ProductPermissions.hasPartialPhotoAccess(context)) null
        else OutgoingOriginal.open(context, uri)

    private fun photoNumber(uri: Uri): PhotoNumber? {
        return photos(listOf(PhotoNumber.idOf(uri.toString()) ?: return null)).firstOrNull()
    }

    private fun refresh(files: List<SharedFileManifest>): List<SharedFileManifest> {
        val offered = files.mapNotNull { file -> read(directory(file.transferID))?.takeIf { it.order != null && it.source != null }?.photo?.let { file to it } }
        val now = photos(offered.map { it.second.id }).associateBy { it.id }
        val stale = offered.filter { (_, photo) -> now[photo.id]?.let { it != photo } == true }.map { it.first }
        stale.forEach { runCatching { remove(it.transferID, SendEnd.STALE, staging::held) } }
        return files - stale.toSet()
    }

    internal class Prepared internal constructor(internal val directory: File, internal val manifest: SharedFileManifest,
        internal val feature: String) { internal var published = false }

    private fun contentDetails(uri: Uri, authorize: () -> Unit, cancellation: CancellationSignal? = null): Pair<String, Long> {
        require(uri.scheme == "content")
        return contentDetails(authorize) { context.contentResolver.query(uri, it, null, null, null, cancellation) }
    }

    internal fun contentDetails(authorize: () -> Unit, query: (Array<String>) -> android.database.Cursor?): Pair<String, Long> {
        authorize()
        val details = query(arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE))?.use { row ->
            if (!row.moveToFirst()) null else {
                val name = row.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val size = row.getColumnIndex(OpenableColumns.SIZE)
                (if (name >= 0) row.getString(name) else null) to
                    (if (size >= 0 && !row.isNull(size)) row.getLong(size).coerceAtLeast(0) else 0L)
            }
        }
        authorize()
        return shareName(details?.first ?: UiText.text("공유 파일")) to (details?.second ?: 0L)
    }

    private fun shareName(name: String): String {
        val normalizedName = java.text.Normalizer.normalize(name, java.text.Normalizer.Form.NFC)
        ShareFileProblems.name(normalizedName)?.let { throw ShareFileInputException(it) }
        return normalizedName
    }

    internal fun stageRequested(source: RequestedSource, original: OutgoingOriginal?, id: String = UUID.randomUUID().toString(), preview: Boolean = false,
        authorize: () -> Unit, progress: (Long) -> Unit = {}, cancellation: CancellationSignal? = null): SharedFileManifest = original.use {
        val uri = Uri.parse(source.uri)
        val file = if (uri.scheme == "file") File(requireNotNull(uri.path)) else null
        stageRequested(source, original, id, file?.name ?: contentDetails(uri, authorize).first,
            if (file == null) context.contentResolver.getType(uri)
            else android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()), authorize, progress, photoNumber(uri), preview, cancellation) {
            checkNotNull(context.contentResolver.openInputStream(uri))
        }
    }

    internal fun stageRequested(source: RequestedSource, original: OutgoingOriginal?, id: String, name: String, mime: String?,
        authorize: () -> Unit, progress: (Long) -> Unit, photo: PhotoNumber? = null, preview: Boolean = false,
        cancellation: CancellationSignal? = null, open: () -> java.io.InputStream): SharedFileManifest {
        val prepared = prepareSource(name, mime ?: "application/octet-stream", source.kind, authorize,
            id = id, request = source, origin = OutgoingOrigin(photo = photo.takeUnless { preview }), original = original, progress = progress, cancellation = cancellation, open = open)
        try { authorize(); return publish(prepared) } finally { discard(prepared) }
    }

    internal fun requested(id: String): SharedFileManifest? =
        if (marker(id).exists() && File(directory(id), "manifest.json").isFile) manifest(id) else null

    internal fun cancelRequested(id: String) {
        preparations.cancel(id)
        if (requested(id) != null) cancel(id)
    }

    internal fun sweepRequested(now: Long = System.currentTimeMillis()) {
        for (directory in root.listFiles().orEmpty()) {
            val marker = File(directory, "requested")
            if (File(directory, "manifest.json").isFile && marker.isFile && !preparations.inUse(directory.name)
                && marker.lastModified() <= now - REQUESTED_LIFETIME_MILLIS)
                cancel(directory.name)
        }
    }

    private fun marker(id: String) = File(directory(id), "requested")

    internal fun publish(prepared: Prepared): SharedFileManifest = synchronized(TransferStagingBudget.lock) {
        requireFeature(prepared.feature)
        if (!staging.accepts(prepared.manifest)) throw SharingDisabledException()
        check(!prepared.published && prepared.directory.parentFile == root)
        check(File(prepared.directory, "manifest.pending").renameTo(File(prepared.directory, "manifest.json")))
        prepared.published = true
        val id = prepared.manifest.transferID
        val requested = marker(id)
        if (requested.exists())
            preparations.expire(id, REQUESTED_LIFETIME_MILLIS) {
                if (requested.isFile && requested.lastModified() <= System.currentTimeMillis() - REQUESTED_LIFETIME_MILLIS && !preparations.inUse(id))
                    cancelRequested(id)
            }
        else ProductSignals.outgoingTransfersChanged()
        prepared.manifest
    }

    internal fun discard(prepared: Prepared) = synchronized(TransferStagingBudget.lock) {
        if (!prepared.published) prepared.directory.deleteRecursively()
        Unit
    }

    private fun prepareSource(name: String, mime: String, feature: String, authorize: () -> Unit,
        requestedBy: String? = null, id: String = UUID.randomUUID().toString(), request: RequestedSource? = null,
        origin: OutgoingOrigin = OutgoingOrigin(), original: OutgoingOriginal? = null, progress: (Long) -> Unit = {},
        cancellation: CancellationSignal? = null, open: () -> java.io.InputStream): Prepared {
        requireFeature(feature); authorize()
        val transferName = SharingValidation.transferName(name)
        val receiver = receiver(requestedBy, request != null)
        val directory = synchronized(TransferStagingBudget.lock) {
            if (!reclaimed) {
                staging.reclaimUnpublished()
                reclaimed = true
            }
            directory(id).also { check(it.mkdir()) }
        }
        try {
            val permitted = { requireFeature(feature); authorize() }
            val copied = if (original == null) OutgoingFileCopy.copy(directory, permitted, open, progress, cancellation)
                else OutgoingFileCopy.digest(original, permitted, progress)
            if (request != null) marker(id).writeText(request.copy(stamp = original?.stamp).json().toString())
            if (origin.told || origin.source != null)
                origin(directory).writeText(origin.copy(source = origin.source?.copy(stamp = original?.stamp)).json().toString())
            val manifest = SharedFileManifest(directory.name, transferName, copied.size, copied.sha256, mime, receiver?.pairingID ?: requestedBy, receiver?.macID)
            val atomic = AtomicFile(File(directory, "manifest.pending"))
            val output = atomic.startWrite()
            try { output.write(manifest.json().put("requestedBy", manifest.requestedBy).put("requestedMac", manifest.requestedMac)
                .put("staged", staged.updateAndGet { maxOf(it + 1, System.currentTimeMillis()) }).toString().toByteArray()); atomic.finishWrite(output) }
            catch (error: Exception) { atomic.failWrite(output); throw error }
            requireFeature(feature); authorize()
            return Prepared(directory, manifest, feature)
        } catch (error: Exception) { directory.deleteRecursively(); throw error }
    }

    fun stageBytes(name: String, mimeType: String, bytes: ByteArray, feature: String = "photos"): SharedFileManifest {
        require(mimeType.isNotEmpty() && mimeType.toByteArray(Charsets.UTF_8).size <= 255)
        val prepared = prepareSource(name, mimeType, feature, {}) { bytes.inputStream() }
        try { return publish(prepared) } finally { discard(prepared) }
    }

    fun list(): JSONObject {
        enabled()
        sweepRequested()
        val files = JSONArray()
        val settings = ProductSettings(context)
        val all = settings.allows("files")
        val some = settings.allows("photos")
        val owners = owners()
        refresh(staging.shared().filter { !leaving(it.transferID) && staging.visible(it, owners) && (all || some && PhotosMimePolicy.supports(it.mimeType)) }).forEach { files.put(it.json()) }
        return JSONObject().put("schemaVersion", SharingValidation.SCHEMA_VERSION).put("files", files)
    }

    fun open(id: String): ParcelFileDescriptor {
        enabled()
        val manifest = manifest(id)
        requireAllowed(manifest)
        val directory = directory(id)
        check(File(directory, "manifest.json").isFile)
        val source = inPlace(id)
        return local.androidrelay.companion.bridge.PolicyBoundFilePipe.open({
            if (source == null) File(directory, "body").inputStream() else stream(id, source)
        }) { allowed(manifest) }
    }

    private fun inPlace(id: String): RequestedSource? {
        val directory = directory(id)
        preparations.touch(id)
        if (File(directory, "body").isFile) return null
        val source = if (marker(id).exists()) RequestedSource.parse(marker(id).readText()) else read(directory)?.source
        return source?.takeIf { it.stamp != null } ?: throw TransferFailure("not_found")
    }

    private fun origin(directory: File) = File(directory, "origin")

    private fun read(directory: File): OutgoingOrigin? = origin(directory).takeIf { it.isFile }?.let { OutgoingOrigin.parse(JSONObject(it.readText())) }

    private fun <T> reading(id: String, source: RequestedSource, work: () -> T): T = try { work() } catch (error: TransferFailure) {
        if (source.token.isNotEmpty() || error.reason !in setOf("source_changed", "not_found")) throw error
        remove(id, if (error.reason == "not_found") SendEnd.FAILED else SendEnd.CUT, staging::held)
        throw TransferFailure("source_changed")
    }

    private fun stream(id: String, source: RequestedSource): java.io.InputStream = object : java.io.FilterInputStream(reading(id, source) { openStamped(source).stream() }) {
        override fun read(buffer: ByteArray, start: Int, length: Int) = reading(id, source) { super.read(buffer, start, length) }
    }

    private fun openStamped(source: RequestedSource): OutgoingOriginal {
        val original = openOriginal(source)
        if (original.stamp == source.stamp) return original
        original.close()
        throw TransferFailure("source_changed")
    }

    fun read(id: String, offset: Long, length: Int): ByteArray = readWindow(id) { read -> read(offset, length) }

    fun <T> readWindow(id: String, consume: ((Long, Int) -> ByteArray) -> T): T {
        enabled()
        val manifest = manifest(id)
        requireAllowed(manifest)
        val allowed = { enabled(); requireAllowed(manifest) }
        val source = inPlace(id)
        if (source != null) return held.use(id, open = { reading(id, source) { openStamped(source) } }) { original ->
            OutgoingFileWindow.read(original, manifest.byteCount, allowed) { read ->
                consume { offset, length -> reading(id, source) { read(offset, length) } }
            }
        }
        return OutgoingFileWindow.read(File(directory(id), "body"), manifest.byteCount, allowed = allowed, consume = consume)
    }

    fun manifest(id: String): SharedFileManifest = staging.manifest(id).also { if (leaving(id)) throw TransferFailure("cancelled") }

    fun acknowledge(id: String) = remove(id, SendEnd.RECEIVED)
    fun cancel(id: String) = remove(id, SendEnd.WITHDRAWN)

    internal fun receiver(requestedBy: String?, requested: Boolean) = staging.receiver(requestedBy, requested)
    fun owner(mac: String): OutgoingOwner? = owners().firstOrNull { it.pairingID == mac }
    internal fun owner(order: SendOrder): OutgoingOwner? = owners().let { all ->
        all.firstOrNull { it.pairingID == order.destination } ?: all.firstOrNull { order.mac != null && it.macID == order.mac }
    }
    internal fun mainOwner(): OutgoingOwner? = owners().firstOrNull { it.main }
    fun waiting(owner: OutgoingOwner): List<SharedFileManifest> = staging.waiting(owner).filterNot { leaving(it.transferID) }
    internal fun waitingByMac(): Map<String, List<SharedFileManifest>> {
        val files = staging.shared().filterNot { leaving(it.transferID) }
        return owners().associate { it.pairingID to files.filter(it::owns) }
    }
    internal fun withdrawn(id: String) = java.nio.file.Files.notExists(directory(id).toPath())
    fun withdraw(id: String) = remove(id, SendEnd.WITHDRAWN, staging::held)
    fun withdrawAll(owner: OutgoingOwner) = waiting(owner).forEach { withdraw(it.transferID) }

    private fun remove(id: String, end: SendEnd, admit: (String) -> SharedFileManifest = staging::manifest) {
        val directory = directory(id)
        if (!directory.exists()) return
        val file = admit(id)
        val requested = marker(id).exists()
        held.release(id)
        read(directory)?.takeIf { it.told }?.let { settled(it, file, end) }
        synchronized(removal) {
            if (!directory.exists()) return
            check(directory.deleteRecursively())
        }
        if (requested) return preparations.forgetExpiry(id)
        if (end == SendEnd.RECEIVED) ProductSignals.outgoingTaken() else ProductSignals.outgoingTransfersChanged()
    }

    private fun directory(id: String) = File(root, SharingValidation.id(id))
    private fun enabled() {
        val settings = ProductSettings(context)
        if (!settings.connected || (!settings.enabled("files") && !settings.enabled("photos"))) {
            throw SharingDisabledException()
        }
    }
    private fun allowed(manifest: SharedFileManifest): Boolean {
        val settings = ProductSettings(context)
        return !leaving(manifest.transferID) && staging.visible(manifest) && (settings.allows("files") || (settings.allows("photos") && PhotosMimePolicy.supports(manifest.mimeType)))
    }
    private fun requireAllowed(manifest: SharedFileManifest) { if (!allowed(manifest)) throw SharingDisabledException() }
    private fun requireFeature(feature: String) {
        when (feature) {
            "photos" -> if (!ProductSettings(context).allows("photos")) throw SharingDisabledException()
            else -> SharingPreferences.requireEnabled(context, SharingPreferences.FILES)
        }
    }
}
