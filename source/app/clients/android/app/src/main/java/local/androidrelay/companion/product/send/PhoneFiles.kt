package local.androidrelay.companion.product.send

import android.content.ContentUris
import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.provider.DocumentsContract
import android.provider.MediaStore
import local.androidrelay.companion.sharing.PhoneFolderNames
import local.androidrelay.companion.sharing.PhoneVolumes
import local.androidrelay.companion.sharing.RecentFileContainment
import local.androidrelay.companion.sharing.RecentOrderKey
import local.androidrelay.companion.sharing.RecentShareCatalog
import local.androidrelay.companion.sharing.RecentSort
import java.io.File

internal data class FileEntry(val key: String, val name: String, val folder: Boolean, val size: Long, val modified: Long, val inside: Int? = null) {
    val uri: Uri get() = Uri.parse(key)
}

internal object PhoneFiles {
    private const val RECENT_LIMIT = 300
    private val closed = setOf("android/data", "android/obb")

    fun visible(folder: String, name: String): Boolean {
        val path = listOf(folder.trim('/'), name).filter(String::isNotEmpty).joinToString("/")
        return !name.contains('/') && path.split('/').none { it.startsWith('.') } &&
            closed.none { path.equals(it, true) || path.startsWith("$it/", true) }
    }

    fun localFile(root: File, folder: String, name: String) =
        runCatching { RecentFileContainment.resolve(root, File(File(root, folder), name)) }.getOrNull()

    fun documentId(volumes: PhoneVolumes, treeId: String, path: String): String? {
        val root = volumes.documentRoot(treeId) ?: return null
        if (!path.startsWith("${root.path}/")) return null
        val relative = path.substring(root.path.length + 1)
        val parent = relative.substringBeforeLast('/', "")
        val storage = treeId.substringBefore(':')
        return PhoneFolderNames.albumInTree(treeId, parent, storage)?.let { "$storage:$relative" }
    }

    fun selection(keys: List<String>, tree: String?, allFiles: Boolean, document: (String) -> String? = { null },
        local: (String) -> String?): List<String> {
        val storage = tree?.takeIf { it.startsWith("content://com.android.externalstorage.documents/tree/") }
            ?.let { java.net.URI(it).path.substringAfter("/tree/").substringBefore(':') }
        return keys.mapNotNull { key ->
            if (!allFiles && key.startsWith("file:")) return@mapNotNull document(key)
            if (!key.startsWith("content://") || "/tree/" !in key) return@mapNotNull key
            if (tree == null || !key.startsWith("$tree/document/")) return@mapNotNull null
            if (!allFiles || storage == null) return@mapNotNull key
            val id = java.net.URI("/" + key.substringAfter("$tree/document/")).path.removePrefix("/")
            val path = id.substringAfter(':')
            if (id.startsWith("$storage:", true) && visible(path.substringBeforeLast('/', ""), path.substringAfterLast('/')))
                local(path) ?: key else key
        }.distinct()
    }

    fun folder(root: File, path: String, uri: (File) -> String, check: () -> Unit = {}): List<FileEntry> = ArrayList<FileEntry>().apply {
        RecentFileContainment.forEachChild(root.canonicalFile, path, check) { file ->
            if (visible(path, file.name)) add(FileEntry(uri(file), file.name, file.isDirectory, if (file.isDirectory) 0 else file.length(), file.lastModified()))
        }
    }

    fun browse(volumes: PhoneVolumes, path: String, byDate: Boolean, uri: (File) -> String, check: () -> Unit = {}): List<FileEntry> {
        val place = volumes.place(path)
        val entries = sorted(folder(place.root, place.path, uri, check), byDate)
        return if (path.isNotEmpty()) entries else
            volumes.others.map { FileEntry(uri(it.root), it.name, true, 0, it.root.lastModified()) } + entries
    }

    fun inside(volumes: PhoneVolumes, path: String, folder: FileEntry): FileEntry {
        val place = volumes.place(listOf(path, folder.name).filter(String::isNotEmpty).joinToString("/"))
        return folder.copy(inside = File(place.root, place.path).list()?.count { visible(place.path, it) })
    }

    fun sorted(entries: List<FileEntry>, byDate: Boolean): List<FileEntry> {
        fun key(entry: FileEntry) = RecentOrderKey(entry.key, entry.name, entry.modified, null, entry.folder)
        return entries.sortedWith { a, b -> RecentSort.compare(key(a), key(b), if (byDate) "modified" else "name", byDate) }
    }

    fun recent(context: Context, cancel: CancellationSignal): List<FileEntry> {
        val files = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val columns = arrayOf(MediaStore.Files.FileColumns._ID, MediaStore.Files.FileColumns.DISPLAY_NAME, MediaStore.Files.FileColumns.SIZE,
            MediaStore.Files.FileColumns.DATE_MODIFIED, MediaStore.Files.FileColumns.RELATIVE_PATH, MediaStore.Files.FileColumns.VOLUME_NAME)
        val cursor = checkNotNull(context.contentResolver.query(files, columns,
            "${MediaStore.Files.FileColumns.MIME_TYPE} NOT LIKE ? AND ${MediaStore.Files.FileColumns.MEDIA_TYPE} != ${MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE}",
            arrayOf("image/%"), "${MediaStore.Files.FileColumns.DATE_MODIFIED} DESC", cancel))
        val volumes = PhoneVolumes.forPaths(context)
        return cursor.use {
            ArrayList<FileEntry>().apply {
                while (size < RECENT_LIMIT && it.moveToNext()) {
                    val name = it.getString(1) ?: continue
                    val folder = it.getString(4) ?: continue
                    if (!visible(folder, name)) continue
                    val local = volumes.root(it.getString(5))?.let { root -> localFile(root, folder, name) }
                    val uri = local?.let(Uri::fromFile) ?: ContentUris.withAppendedId(files, it.getLong(0))
                    add(FileEntry(uri.toString(), name, false, it.getLong(2), it.getLong(3) * 1_000))
                }
            }
        }
    }

    fun chosen(context: Context, path: String): List<FileEntry> = sorted(RecentShareCatalog.chosenFolder(context, path)
        .filter { it.name?.let { name -> visible(path, name) } == true }
        .map { FileEntry(it.uri.toString(), it.name.orEmpty(), it.mime == DocumentsContract.Document.MIME_TYPE_DIR, it.size, it.modified) }, byDate = true)
}
