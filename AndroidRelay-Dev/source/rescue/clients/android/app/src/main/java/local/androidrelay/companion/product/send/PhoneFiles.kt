package local.androidrelay.companion.product.send

import android.content.ContentUris
import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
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

    @Suppress("DEPRECATION")
    val root: File get() = Environment.getExternalStorageDirectory()

    fun visible(folder: String, name: String): Boolean {
        val path = listOf(folder.trim('/'), name).filter(String::isNotEmpty).joinToString("/")
        return !name.contains('/') && path.split('/').none { it.startsWith('.') } &&
            closed.none { path.equals(it, true) || path.startsWith("$it/", true) }
    }

    fun localFile(root: File, folder: String, name: String) =
        runCatching { RecentFileContainment.resolve(root, File(File(root, folder), name)) }.getOrNull()

    fun selection(keys: List<String>, tree: String?, allFiles: Boolean, local: (String) -> String): List<String> =
        keys.mapNotNull { key ->
            if (!key.startsWith("content://") || "/tree/" !in key) return@mapNotNull key
            if (tree == null || !key.startsWith("$tree/document/")) return@mapNotNull null
            if (!allFiles || !key.startsWith("content://com.android.externalstorage.documents/")) return@mapNotNull key
            val id = java.net.URI("/" + key.substringAfter("$tree/document/")).path.removePrefix("/")
            val path = id.removePrefix("primary:")
            if (path != id && visible(path.substringBeforeLast('/', ""), path.substringAfterLast('/'))) local(path) else key
        }.distinct()

    fun folder(root: File, path: String, uri: (File) -> String, check: () -> Unit = {}): List<FileEntry> = ArrayList<FileEntry>().apply {
        RecentFileContainment.forEachChild(root.canonicalFile, path, check) { file ->
            if (visible(path, file.name)) add(FileEntry(uri(file), file.name, file.isDirectory, if (file.isDirectory) 0 else file.length(), file.lastModified()))
        }
    }

    fun inside(root: File, path: String, folder: FileEntry): FileEntry {
        val within = listOf(path, folder.name).filter(String::isNotEmpty).joinToString("/")
        return folder.copy(inside = File(root, within).list()?.count { visible(within, it) })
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
        return cursor.use {
            ArrayList<FileEntry>().apply {
                while (size < RECENT_LIMIT && it.moveToNext()) {
                    val name = it.getString(1) ?: continue
                    val folder = it.getString(4) ?: continue
                    if (!visible(folder, name)) continue
                    val local = if (it.getString(5) == MediaStore.VOLUME_EXTERNAL_PRIMARY) localFile(root, folder, name) else null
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
