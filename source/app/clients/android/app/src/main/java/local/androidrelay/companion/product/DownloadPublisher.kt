package local.androidrelay.companion.product

import android.content.ContentValues
import android.content.Context
import android.content.ContentResolver
import android.database.Cursor
import android.os.Build
import android.os.Bundle
import android.net.Uri
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import java.io.File
import java.security.MessageDigest

class DownloadPublisher(private val context: Context) {
    private val resolver get() = context.contentResolver
    fun checkDestination(manifest: FileManifest) {
        val copies = if (checkFolder(manifest)) 2 else 1
        if (manifest.size > context.filesDir.usableSpace / copies) throw TransferFailure("space")
    }

    internal fun checkFolder(manifest: FileManifest): Boolean {
        val folder = manifest.folderToken?.let { local.androidrelay.companion.sharing.PhoneFolder(context, it) }
        return (folder == null || folder.onPrimaryStorage) && Environment.isExternalStorageEmulated()
    }

    fun publish(manifest: FileManifest, source: File): String {
        manifest.folderToken?.let { return local.androidrelay.companion.sharing.PhoneFolder(context, it).receive(manifest, source) }
        return PublicationCoordinator(File(context.filesDir, "file-publications.v2"), target).publish(manifest, source)
    }

    @Suppress("DEPRECATION")
    private fun queryPending(uri: Uri, projection: Array<String>, selection: String?, args: Array<String>?): Cursor {
        val collection = if (Build.VERSION.SDK_INT >= 30) uri else MediaStore.setIncludePending(uri)
        val query = Bundle().apply {
            if (selection != null) putString(ContentResolver.QUERY_ARG_SQL_SELECTION, selection)
            if (args != null) putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args)
            if (Build.VERSION.SDK_INT >= 30) putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
        }
        return resolver.query(collection, projection, query, null) ?: throw TransferFailure("unavailable")
    }

    private val target = object : PublicationTarget {
        override fun findPending(token: String): String? {
            context.getSharedPreferences("file-publications.v1", Context.MODE_PRIVATE)
                .getString(token.removePrefix(".android-relay-"), null)?.let { legacy ->
                    if (queryPending(Uri.parse(legacy), arrayOf(MediaStore.MediaColumns._ID), null, null).use { it.moveToFirst() }) return legacy
                }
            return queryPending(MediaStore.Downloads.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.MediaColumns._ID),
                "${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ? AND ${MediaStore.MediaColumns.IS_PENDING} = 1 AND ${MediaStore.MediaColumns.OWNER_PACKAGE_NAME} = ?",
                arrayOf(token + "%", context.packageName)).use {
                if (it.count > 1) throw TransferFailure("conflict")
                if (it.moveToFirst()) android.content.ContentUris.withAppendedId(MediaStore.Downloads.EXTERNAL_CONTENT_URI, it.getLong(0)).toString() else null
            }
        }
        override fun createPending(token: String, manifest: FileManifest): String =
            (resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, token)
                put(MediaStore.MediaColumns.MIME_TYPE, manifest.mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/" + ProductStorage.receiveFolder(context))
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }) ?: throw UnpublishedFile("space")).toString()
        override fun publishedUri(uri: String, name: String): String? = queryPending(Uri.parse(uri),
            arrayOf(MediaStore.MediaColumns.IS_PENDING), null, null).use {
                if (!it.moveToFirst()) throw TransferFailure("not_found")
                if (it.getInt(0) == 0) uri else null
            }
        override fun writeAndVerify(uri: String, manifest: FileManifest, source: File) {
            val fd = resolver.openFileDescriptor(Uri.parse(uri), "rwt") ?: throw TransferFailure("space")
            ParcelFileDescriptor.AutoCloseOutputStream(fd).use { output ->
                source.inputStream().use { it.copyTo(output, 128 * 1024) }; output.fd.sync()
            }
            verify(uri, manifest)
        }
        override fun discardPending(uri: String) {
            resolver.delete(Uri.parse(uri), "${MediaStore.MediaColumns.IS_PENDING} = 1", null)
        }
        override fun verify(uri: String, manifest: FileManifest) {
            val digest = MessageDigest.getInstance("SHA-256"); var count = 0L
            resolver.openInputStream(Uri.parse(uri))?.use { input ->
                val buffer = ByteArray(128 * 1024)
                while (true) { val n = input.read(buffer); if (n < 0) break
                    count += n; if (count > manifest.size) throw TransferFailure("corrupt")
                    digest.update(buffer, 0, n)
                }
            } ?: throw TransferFailure("not_found")
            if (count != manifest.size || digest.digest().joinToString("") { "%02x".format(it) } != manifest.sha256) throw TransferFailure("corrupt")
        }
        override fun publish(uri: String, manifest: FileManifest, rememberName: (String) -> Unit): String {
            if (resolver.update(Uri.parse(uri), ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, manifest.name)
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }, null, null) != 1) throw UnpublishedFile("space")
            return uri
        }
    }
}
