package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText

import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.CancellationSignal
import local.androidrelay.companion.relay.RelayPageRead
import local.androidrelay.companion.relay.RelayFrozenPageItems
import local.androidrelay.companion.protocolv2.*
import android.webkit.MimeTypeMap
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.util.Base64
import android.util.Size
import local.androidrelay.companion.product.ProductPermissions
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.SecureRandom

internal class RecentPhotoAlbums(private val budget: RecentCatalogBudget) {
    private val names = HashMap<String, String>()

    fun retain(name: String): String = names.getOrPut(name) {
        budget.claim(2L * name.length)
        name
    }
}

object RecentShareCatalog {
    private const val MAX_PAGE = 100
    private const val FILE_TREE_KEY = "recent.files.tree"
    private const val TOKEN_KEY = "recent.token.key"

    private const val SCOPE_KEY = "recent.files.scope"
    private const val EPOCH_KEY = "recent.files.epoch"
    private val scopeLock = Any()
    private class Items : ArrayList<Item>() {
        private val budget = RecentCatalogBudget()
        override fun add(element: Item): Boolean {
            budget.claim(element.metadataBytes + 2L * element.folder.length)
            return super.add(element)
        }
    }

    private data class Item(
        val uri: Uri,
        val name: String,
        val size: Long,
        val mime: String,
        val modifiedAtMilliseconds: Long,
        val folder: String,
        val createdAtMilliseconds: Long? = null,
    ) {
        val metadataBytes get() = 256L + 2L * (uri.toString().length + name.length + mime.length)
    }

    fun saveFileTree(context: Context, uri: Uri, flags: Int = Intent.FLAG_GRANT_READ_URI_PERMISSION) = synchronized(scopeLock) {
        require(uri.scheme == "content" && DocumentsContract.isTreeUri(uri))
        val granted = flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        context.contentResolver.takePersistableUriPermission(uri, granted)
        check(context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).edit()
            .putString(FILE_TREE_KEY, uri.toString()).putString(SCOPE_KEY, "folder")
            .putString(EPOCH_KEY, java.util.UUID.randomUUID().toString()).commit())
        local.androidrelay.companion.relay.RelayPagedSources.invalidate("recent")
        for (grant in context.contentResolver.persistedUriPermissions) {
            if (grant.uri != uri && DocumentsContract.isTreeUri(grant.uri)) {
                var flags = 0
                if (grant.isReadPermission) flags = flags or Intent.FLAG_GRANT_READ_URI_PERMISSION
                if (grant.isWritePermission) flags = flags or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                context.contentResolver.releasePersistableUriPermission(grant.uri, flags)
            }
        }
    }

    fun chooseAllFiles(context: Context) = synchronized(scopeLock) {
        check(hasAllFilesAccess()) { "permission" }
        check(context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).edit()
            .putString(SCOPE_KEY, "all").putString(EPOCH_KEY, java.util.UUID.randomUUID().toString()).commit())
        local.androidrelay.companion.relay.RelayPagedSources.invalidate("recent")
    }

    fun scopeEpoch(context: Context): String = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
        .getString(EPOCH_KEY, "initial")!!

    fun hasFileTree(context: Context): Boolean = fileTree(context) != null

    fun chosenScope(context: Context): String? = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
        .getString(SCOPE_KEY, null)
    fun hasRememberedFolder(context: Context): Boolean = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
        .contains(FILE_TREE_KEY)
    fun selectedFolderName(context: Context): String? = fileTree(context)?.takeIf {
        it.authority == "com.android.externalstorage.documents"
    }?.let { PhoneVolumes.of(context).documentName(DocumentsContract.getTreeDocumentId(it)) }

    fun access(context: Context, kind: String): String = when (kind) {
        "photos" -> if (ProductPermissions.hasPhotoAccess(context)) "granted" else "permission_required"
        "files" -> when (fileAccess(context)) {
            RecentFileAccess.ALL_FILES -> "all_files"
            RecentFileAccess.SELECTED_FOLDER -> "folder"
            RecentFileAccess.PERMISSION_REQUIRED -> "permission_required"
        }
        else -> error("invalid")
    }

    fun list(context: Context, parameters: JSONObject): JSONObject {
        val kind = parameters.optString("kind")
        require(kind == "photos" || kind == "files")
        val range = parameters.optString("range", "30d")
        require(RecentPhotoTimeline.accepts(range))
        val offset = parameters.optInt("offset", 0).coerceAtLeast(0)
        val limit = parameters.optInt("limit", 50).coerceIn(1, MAX_PAGE)
        val access: String
        val folder = parameters.optString("folder", "").trim('/')
        require(folder.split('/').none { it == "." || it == ".." || it.contains('\u0000') })
        val all = when (kind) {
            "photos" -> {
                access = if (ProductPermissions.hasPhotoAccess(context)) "granted" else "permission_required"
                if (access == "granted") photos(context, range, null) else emptyList()
            }
            else -> when (fileAccess(context)) {
                RecentFileAccess.ALL_FILES -> { access = "all_files"; browseAllFiles(context, range, folder) }
                RecentFileAccess.SELECTED_FOLDER -> { access = "folder"; browseSelectedFolder(context, range, folder) }
                RecentFileAccess.PERMISSION_REQUIRED -> {
                    if (hasRememberedFolder(context) && chosenScope(context) != "all") requireFileAccess(context)
                    access = "permission_required"; emptyList()
                }
            }
        }
        val sort = parameters.optString("sort", if (kind == "photos") "created" else "name")
        val direction = parameters.optString("direction", if (kind == "photos") "desc" else "asc")
        require(sort in setOf("name", "modified", "created") && direction in setOf("asc", "desc")) { "unsupported" }
        fun key(item: Item) = RecentOrderKey(item.uri.toString(), item.name, item.modifiedAtMilliseconds,
            item.createdAtMilliseconds, item.mime == DocumentsContract.Document.MIME_TYPE_DIR)
        val ordered = all.sortedWith { a, b -> RecentSort.compare(key(a), key(b), sort, direction == "desc") }
        val page = ordered.drop(offset).take(limit)
        return JSONObject()
            .put("items", JSONArray().apply { page.forEach { put(json(context, it, kind)) } })
            .put("range", range)
            .put("access", access)
            .put("hasMore", offset + page.size < all.size)
            .put("nextOffset", offset + page.size)
            .put("totalCount", all.size)
    }

    internal fun prepare(context: Context, parameters: JSONObject, preparations: RequestedPreparations = RequestedPreparations.shared): JSONObject {
        val kind = parameters.getString("kind")
        require(kind == "photos" || kind == "files")
        val token = parameters.getString("id")
        val store = OutgoingFileStore(context.applicationContext, preparations)
        val preparation = parameters.optString("preparation").takeIf(String::isNotEmpty)?.let(SharingValidation::id)
        if (parameters.optString("cancel") == "true") {
            store.cancelRequested(requireNotNull(preparation) { "invalid" })
            return JSONObject().put("cancelled", preparation)
        }
        val uri = orNotFound { authorizedSource(context, token, kind) }
        val source = RequestedSource(kind, uri.toString(), token)
        val preview = forPreview(parameters)
        store.sweepRequested()
        fun stage(id: String, proceed: () -> Unit, progress: (Long) -> Unit, cancellation: android.os.CancellationSignal? = null): SharedFileManifest {
            var checked = 0L
            val authorize = {
                proceed()
                if (System.nanoTime() - checked >= 1_000_000_000L) { orNotFound { authorizedSource(context, token, kind) }; checked = System.nanoTime() }
            }
            val value = store.stageRequested(source, orNotFound { OutgoingOriginal.open(context, uri) }, id, preview, authorize, progress, cancellation)
            try { proceed(); orNotFound { authorizedSource(context, token, kind) } } catch (error: Exception) { store.cancel(value.transferID); throw error }
            return value
        }
        if (preparation == null) return ready(stage(java.util.UUID.randomUUID().toString(), {}, {}))
        return when (val state = preparations.follow(preparation, source, { sourceSize(context, uri) }, { store.requested(preparation) }) { job ->
            stage(preparation, job::proceed, job::advance, job.cancellation)
        }) {
            is RequestedPreparations.State.Ready -> ready(state.file)
            is RequestedPreparations.State.Preparing -> JSONObject().put("preparing", preparation).put("done", state.done).put("size", state.size)
        }
    }

    internal fun forPreview(parameters: JSONObject) = parameters.optString("preview") == "true"

    private fun ready(value: SharedFileManifest) = JSONObject().put("id", value.transferID).put("name", value.name).put("size", value.byteCount)
        .put("sha256", value.sha256).put("mime", value.mimeType)

    private fun sourceSize(context: Context, uri: Uri): Long = if (uri.scheme == "file") approvedFile(context, uri).length() else
        context.contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.SIZE), null, null, null)
            ?.use { if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else null }?.coerceAtLeast(0) ?: 0

    internal fun openOriginal(context: Context, source: RequestedSource): OutgoingOriginal = orNotFound {
        OutgoingOriginal.open(context, authorizedSource(context, source.token, source.kind))
            ?: throw local.androidrelay.companion.product.TransferFailure("source_changed")
    }

    internal inline fun <T> orNotFound(work: () -> T): T = try { work() } catch (error: Exception) {
        if (error is java.io.FileNotFoundException || error is java.nio.file.NoSuchFileException || error.message == "unavailable")
            throw local.androidrelay.companion.product.TransferFailure("not_found")
        throw error
    }

    internal fun authorizedSource(context: Context, token: String, kind: String): Uri = synchronized(scopeLock) {
            require(kind == "photos" || kind == "files") { "invalid" }
            val uri = verifyToken(context, token, kind)
            if (kind == "photos") {
                check(ProductPermissions.hasPhotoAccess(context)) { "permission" }
                require(uri.authority == MediaStore.AUTHORITY)
                require(checkNotNull(context.contentResolver.getType(uri)) { "unavailable" }.startsWith("image/"))
            } else when (fileAccess(context)) {
                RecentFileAccess.ALL_FILES -> {
                    require(uri.scheme == "file") { "permission" }
                    approvedFile(context, uri)
                }
                RecentFileAccess.SELECTED_FOLDER -> {
                    val tree = fileTree(context) ?: error("permission")
                    val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                    require(uri.authority == tree.authority && DocumentsContract.isDocumentUri(context, uri) &&
                        DocumentsContract.isChildDocument(context.contentResolver, root, uri)) { "permission" }
                }
                RecentFileAccess.PERMISSION_REQUIRED -> error("permission")
            }
            uri
    }

    internal fun fileSourceAuthority(context: Context, token: String, uri: Uri): Pair<() -> Boolean, () -> Boolean> = synchronized(scopeLock) {
        check(verifyToken(context, token, "files") == uri) { "permission" }
        val epoch = scopeEpoch(context)
        val access = fileAccess(context)
        val tree = if (access == RecentFileAccess.SELECTED_FOLDER) fileTree(context) ?: error("permission") else null
        val root = tree?.let { DocumentsContract.buildDocumentUriUsingTree(it, DocumentsContract.getTreeDocumentId(it)) }
        val current: () -> Boolean = { synchronized(scopeLock) {
            scopeEpoch(context) == epoch && fileAccess(context) == access && when(access) {
                RecentFileAccess.ALL_FILES -> { approvedFile(context, uri); true }
                RecentFileAccess.SELECTED_FOLDER -> fileTree(context) == tree
                RecentFileAccess.PERMISSION_REQUIRED -> false
            }
        } }
        val verify: () -> Boolean = { current() && (root == null || DocumentsContract.isChildDocument(context.contentResolver, root, uri)) }
        current to verify
    }

    internal fun phoneFile(context: Context, uri: Uri): File {
        check(hasAllFilesAccess()) { "permission" }
        return approvedFile(context, uri)
    }

    internal fun mimeOf(file: File): String =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"

    internal fun chosenFolder(context: Context, folder: String): List<RecentDocumentChildren.Row> = RecentFolderFailure.read {
        val tree = fileTree(context) ?: throw RecentFolderFailure(RecentFolderFailure.Reason.PERMISSION_LOST)
        ArrayList<RecentDocumentChildren.Row>().apply { RecentDocumentChildren.forEach(context, tree, directoryID(context, tree, folder, null), null, ::add) }
    }

    private fun approvedFile(context: Context, uri: Uri): File = File(requireNotNull(uri.path)).let {
        RecentFileContainment.resolve(PhoneVolumes.holding(context, it), it)
    }

    fun thumbnail(context: Context, parameters: JSONObject, cancellation: CancellationSignal = CancellationSignal()): JSONObject {
        check(ProductPermissions.hasPhotoAccess(context)) { "permission" }
        val token = parameters.getString("id")
        val uri = verifyToken(context, token, "photos")
        val mime = context.contentResolver.getType(uri) ?: "application/octet-stream"
        require(uri.authority == MediaStore.AUTHORITY && mime.startsWith("image/"))
        val source = context.contentResolver.loadThumbnail(uri, Size(192, 192), cancellation)
        val ratio = minOf(1.0, 192.0 / maxOf(source.width, source.height))
        val bitmap = if (ratio < 1) Bitmap.createScaledBitmap(source,
            maxOf(1, (source.width * ratio).toInt()), maxOf(1, (source.height * ratio).toInt()), true) else source
        val bytes = try {
            var encoded = ByteArray(0)
            for (quality in listOf(60, 40, 20)) {
                cancellation.throwIfCanceled()
                encoded = ByteArrayOutputStream().use { output ->
                    check(bitmap.compress(Bitmap.CompressFormat.JPEG, quality, output)); output.toByteArray()
                }
                if (encoded.size <= 24_576) break
            }
            encoded.also { require(it.size in 1..24_576) { "size" } }
        } finally { if (bitmap !== source) bitmap.recycle(); source.recycle() }
        return JSONObject()
            .put("id", token)
            .put("mime", "image/jpeg")
            .put("data", Base64.encodeToString(bytes, Base64.NO_WRAP))
    }

    private fun photos(context: Context, range: String, read: RelayPageRead?, budget: RecentCatalogBudget = RecentCatalogBudget()): List<Item> {
        val resolver = context.contentResolver
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.SIZE,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.DATE_ADDED,
            MediaStore.Images.Media.DATE_MODIFIED,
            MediaStore.Images.Media.RELATIVE_PATH,
            MediaStore.Images.Media.VOLUME_NAME,
        )
        val period = RecentPhotoTimeline.period(range, System.currentTimeMillis())
        return resolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, projection, null, null, null, read?.cancellation)
            ?.use { cursor ->
                val id = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
                val name = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
                val sizeColumn = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.SIZE)
                val mime = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.MIME_TYPE)
                val taken = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
                val added = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_ADDED)
                val modified = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_MODIFIED)
                val folder = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.RELATIVE_PATH)
                val volume = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.VOLUME_NAME)
                val volumes = PhoneVolumes.of(context)
                val albums = RecentPhotoAlbums(budget)
                ArrayList<Item>().apply {
                    while (cursor.moveToNext()) {
                        read?.check()
                        val timestamp = RecentPhotoTimeline.timestamp(cursor.getLong(taken), cursor.getLong(added))
                        if (!RecentPhotoTimeline.includes(timestamp, period)) continue
                        add(Item(
                            ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, cursor.getLong(id)),
                            cursor.getString(name) ?: UiText.text("사진"),
                            cursor.getLong(sizeColumn).coerceAtLeast(0),
                            cursor.getString(mime) ?: "image/*",
                            (cursor.getLong(modified) * 1_000).takeIf { it > 0 } ?: timestamp,
                            albums.retain(volumes.album(cursor.getString(volume),
                                cursor.getString(folder).orEmpty().trim('/').ifEmpty { UiText.text("사진") })),
                            timestamp.takeIf { it > 0 },
                        ).also { budget.claim(it.metadataBytes) })
                    }
                }
            } ?: error("unavailable")
    }

    private fun browseAllFiles(context: Context, range: String, folder: String, read: RelayPageRead? = null): List<Item> = RecentFolderFailure.read({ read?.check() }) {
        val volumes = PhoneVolumes.of(context)
        val place = volumes.place(folder)
        val root = place.root.canonicalFile
        val period = RecentPhotoTimeline.period(range, System.currentTimeMillis())
        val result = Items()
        if (folder.isEmpty()) volumes.others.forEach {
            result.add(Item(Uri.fromFile(it.root), it.name, 0, DocumentsContract.Document.MIME_TYPE_DIR, it.root.lastModified(), it.name))
        }
        RecentFileContainment.forEachChild(root, place.path, check = { read?.check() }) { safe ->
            val modified = safe.lastModified()
            if (!safe.isDirectory && !RecentPhotoTimeline.includes(modified, period)) return@forEachChild
            val mime = if (safe.isDirectory) DocumentsContract.Document.MIME_TYPE_DIR else mimeOf(safe)
            result.add(Item(Uri.fromFile(safe), safe.name, if (safe.isDirectory) 0 else safe.length(), mime,
                modified, if (safe.isDirectory) place.named(safe.relativeTo(root).invariantSeparatorsPath) else folder))
        }
        result
    }

    private fun directoryID(context: Context, tree: Uri, folder: String, read: RelayPageRead?): String {
        var parent = DocumentsContract.getTreeDocumentId(tree)
        for (name in folder.split('/').filter { it.isNotEmpty() }) {
            var match: Uri? = null
            RecentDocumentChildren.forEach(context, tree, parent, read) { row ->
                if (row.name == name && row.mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    if (match != null) throw RecentFolderFailure(RecentFolderFailure.Reason.PROVIDER_ERROR)
                    match = row.uri
                }
            }
            parent = DocumentsContract.getDocumentId(match ?: throw RecentFolderFailure(RecentFolderFailure.Reason.FOLDER_MISSING))
        }
        return parent
    }

    fun writableFolder(context: Context, folder: String, album: Boolean): String? = synchronized(scopeLock) {
        PhoneFolderNames.validatePath(folder)
        val place = PhoneVolumes.of(context).place(folder)
        val uri = when (fileAccess(context)) {
            RecentFileAccess.ALL_FILES -> {
                val dir = place.directory()
                if (!dir.canWrite()) return null
                Uri.fromFile(dir)
            }
            RecentFileAccess.SELECTED_FOLDER -> {
                val tree = fileTree(context) ?: return null
                if (context.contentResolver.persistedUriPermissions.none { it.uri == tree && it.isWritePermission }) return null
                val relative = if (album) {
                    if (tree.authority != "com.android.externalstorage.documents") return null
                    PhoneFolderNames.albumInTree(DocumentsContract.getTreeDocumentId(tree), place.path, place.media) ?: return null
                } else folder
                val doc = DocumentsContract.buildDocumentUriUsingTree(tree, directoryID(context, tree, relative, null))
                val flags = context.contentResolver.query(doc, arrayOf(DocumentsContract.Document.COLUMN_FLAGS), null, null, null)
                    ?.use { if (it.moveToFirst()) it.getInt(0) else 0 } ?: 0
                if (flags and DocumentsContract.Document.FLAG_DIR_SUPPORTS_CREATE == 0) return null
                doc
            }
            RecentFileAccess.PERMISSION_REQUIRED -> return null
        }
        RecentScopeToken.issue(uri.toString(), "writeFolder", scopeEpoch(context), secret(context))
    }

    fun writeTarget(context: Context, token: String): Uri = synchronized(scopeLock) {
        val uri = Uri.parse(RecentScopeToken.verify(token, "writeFolder", scopeEpoch(context), secret(context)))
        when (requireFileAccess(context)) {
            RecentFileAccess.ALL_FILES -> {
                require(uri.scheme == "file") { "permission" }
                val folder = File(requireNotNull(uri.path))
                val dir = RecentFileContainment.resolve(PhoneVolumes.holding(context, folder), folder, directory = true)
                require(Uri.fromFile(dir) == uri) { "permission" }
            }
            RecentFileAccess.SELECTED_FOLDER -> {
                val tree = fileTree(context) ?: error("permission")
                check(uri.scheme == "content" && uri.authority == tree.authority &&
                    DocumentsContract.getTreeDocumentId(uri) == DocumentsContract.getTreeDocumentId(tree) &&
                    context.contentResolver.persistedUriPermissions.any { it.uri == tree && it.isWritePermission }) { "permission" }
            }
            RecentFileAccess.PERMISSION_REQUIRED -> error("permission")
        }
        uri
    }

    private fun browseSelectedFolder(context: Context, range: String, folder: String, read: RelayPageRead? = null): List<Item> = RecentFolderFailure.read({ read?.check() }) {
        val tree = fileTree(context) ?: throw RecentFolderFailure(RecentFolderFailure.Reason.PERMISSION_LOST)
        val documentID = directoryID(context, tree, folder, read)
        fun children(parentID: String): List<Item> = Items().apply {
            RecentDocumentChildren.forEach(context, tree, parentID, read) { row ->
                add(Item(row.uri, row.name ?: UiText.text("파일"), row.size,
                    row.mime ?: "application/octet-stream", row.modified, folder))
            }
        }
        val period = RecentPhotoTimeline.period(range, System.currentTimeMillis())
        children(documentID).filter {
            it.mime == DocumentsContract.Document.MIME_TYPE_DIR ||
                RecentPhotoTimeline.includes(it.modifiedAtMilliseconds, period)
        }.map {
            if (it.mime == DocumentsContract.Document.MIME_TYPE_DIR)
                it.copy(folder = listOf(folder, it.name).filter(String::isNotEmpty).joinToString("/")) else it
        }
    }

    fun freeze(context: Context, query: Map<String, Any?>, read: RelayPageRead): List<Map<String, Any?>> {
        val p = JSONObject(query)
        val kind = p.getString("kind")
        val range = p.optString("range", "all")
        val folder = p.optString("folder", "").trim('/')
        require(RecentPhotoTimeline.accepts(range) && folder.split('/').none { it == "." || it == ".." || it.contains('\u0000') }) { "invalid" }
        val epoch = scopeEpoch(context)
        val budget = RecentCatalogBudget()
        val values = if (kind == "photos") photos(context, range, read, budget) else when (requireFileAccess(context)) {
            RecentFileAccess.ALL_FILES -> browseAllFiles(context, range, folder, read)
            RecentFileAccess.SELECTED_FOLDER -> browseSelectedFolder(context, range, folder, read)
            else -> error("permission")
        }
        read.check()
        check(kind != "files" || epoch == scopeEpoch(context)) { "source_changed" }
        val sort = p.optString("sort", if (kind == "photos") "created" else "name")
        val direction = p.optString("direction", if (kind == "photos") "desc" else "asc")
        require(sort in setOf("name", "modified", "created") && direction in setOf("asc", "desc")) { "invalid" }
        fun key(item: Item) = RecentOrderKey(item.uri.toString(), item.name, item.modifiedAtMilliseconds,
            item.createdAtMilliseconds, item.mime == DocumentsContract.Document.MIME_TYPE_DIR)
        val ordered = values.sortedWith { a, b -> RecentSort.compare(key(a), key(b), sort, direction == "desc") }
        if (kind == "files") ordered.forEach {
            read.check()
            budget.claim(it.metadataBytes + 2L * it.folder.length)
        }
        val key = secret(context)
        val tokenEpoch = if (kind == "files") epoch else "photos"
        check(kind != "files" || epoch == scopeEpoch(context)) { "source_changed" }
        return object : RelayFrozenPageItems() {
            override val size = ordered.size
            override val retainedBytes = budget.bytes.toInt()
            override fun minimumEncodedBytes(index: Int): Int = ordered[index].let {
                100 + it.uri.toString().length + it.name.length + it.mime.length + it.folder.length
            }
            override fun get(index: Int): Map<String, Any?> = ordered[index].let {
                mapOf("id" to RecentScopeToken.issue(it.uri.toString(), kind, tokenEpoch, key),
                    "name" to it.name, "size" to it.size, "mime" to it.mime,
                    "modifiedAtMilliseconds" to it.modifiedAtMilliseconds,
                    "createdAtMilliseconds" to it.createdAtMilliseconds, "folder" to it.folder)
            }
        }
    }

    private fun json(context: Context, item: Item, kind: String) = JSONObject()
        .put("id", token(context, item.uri, kind))
        .put("name", item.name)
        .put("size", item.size)
        .put("mime", item.mime)
        .put("modifiedAtMilliseconds", item.modifiedAtMilliseconds)
        .put("createdAtMilliseconds", item.createdAtMilliseconds ?: JSONObject.NULL)
        .put("folder", item.folder)

    fun hasAllFilesAccess(): Boolean = Build.VERSION.SDK_INT >= 30 && Environment.isExternalStorageManager()

    fun fileAccess(context: Context): RecentFileAccess = RecentAccessPolicy.fileAccess(
        allFilesGranted = hasAllFilesAccess(),
        hasSelectedFolder = hasFileTree(context),
        selectedScope = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).getString(SCOPE_KEY, null),
        hasRememberedFolder = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).contains(FILE_TREE_KEY),
    )

    internal fun requireFileAccess(context: Context): RecentFileAccess = RecentFolderFailure.read {
        val access = fileAccess(context)
        if (access == RecentFileAccess.PERMISSION_REQUIRED) {
            if (hasRememberedFolder(context) && chosenScope(context) != "all")
                throw RecentFolderFailure(RecentFolderFailure.Reason.PERMISSION_LOST)
            error("permission")
        }
        access
    }

    internal fun fileTree(context: Context): Uri? {
        val value = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
            .getString(FILE_TREE_KEY, null) ?: return null
        val uri = runCatching { Uri.parse(value) }.getOrNull() ?: return null
        return uri.takeIf { saved ->
            context.contentResolver.persistedUriPermissions.any {
                it.isReadPermission && it.uri == saved
            }
        }
    }

    private fun token(context: Context, uri: Uri, kind: String): String = RecentScopeToken.issue(
        uri.toString(), kind, if (kind == "files") scopeEpoch(context) else "photos", secret(context))

    private fun verifyToken(context: Context, value: String, kind: String): Uri = Uri.parse(RecentScopeToken.verify(
        value, kind, if (kind == "files") scopeEpoch(context) else "photos", secret(context))).also {
        require(it.scheme == "content" || (kind == "files" && it.scheme == "file")) { "permission" }
    }

    @Synchronized private fun secret(context: Context): ByteArray {
        val prefs = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE)
        prefs.getString(TOKEN_KEY, null)?.let { return decode(it) }
        val value = ByteArray(32).also(SecureRandom()::nextBytes)
        check(prefs.edit().putString(TOKEN_KEY, encode(value)).commit())
        return value
    }

    private fun encode(value: ByteArray): String =
        Base64.encodeToString(value, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    private fun decode(value: String): ByteArray =
        Base64.decode(value, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
}
