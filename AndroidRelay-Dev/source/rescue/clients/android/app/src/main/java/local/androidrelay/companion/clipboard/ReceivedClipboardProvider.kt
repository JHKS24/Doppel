package local.androidrelay.companion.clipboard

import local.androidrelay.companion.RelayIdentity

import android.content.ContentProvider
import android.content.ContentValues
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import local.androidrelay.companion.product.SafeTransferStore

class ReceivedClipboardProvider : ContentProvider() {
    override fun onCreate() = true
    private fun file(uri: Uri): File {
        require(uri.authority == AUTHORITY && uri.pathSegments.size == 1)
        val id = requireNotNull(uri.lastPathSegment)
        SafeTransferStore.validID(id)
        return File(requireNotNull(context).filesDir, "clipboard-received/$id.png")
    }
    private fun ephemeralID(uri: Uri): String? {
        require(uri.authority == AUTHORITY)
        if (uri.pathSegments.size != 2 || uri.pathSegments.first() != "ephemeral") return null
        return requireNotNull(uri.lastPathSegment).also(SafeTransferStore::validID)
    }
    override fun getType(uri: Uri): String { if (ephemeralID(uri) == null) file(uri); return "image/png" }
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, sort: String?): MatrixCursor {
        val id = ephemeralID(uri)
        val size = if (id != null) SensitiveClipboardImage.size(requireNotNull(context), id).toLong() else file(uri).length()
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns).apply { addRow(columns.map {
            when (it) { OpenableColumns.DISPLAY_NAME -> "Clipboard image.png"; OpenableColumns.SIZE -> size; else -> null }
        }) }
    }
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        require(mode == "r")
        ephemeralID(uri)?.let { id ->
            SensitiveClipboardImage.size(requireNotNull(context), id)
            return openPipeHelper(uri, "image/png", null, id) { descriptor, _, _, _, value ->
                try {
                    ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { output ->
                        SensitiveClipboardImage.writeTo(requireNotNull(context), checkNotNull(value), output)
                    }
                } catch (_: Exception) {
                    runCatching { descriptor.closeWithError("clipboard_unavailable") }
                }
            }
        }
        return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.MODE_READ_ONLY)
    }
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?) = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = throw UnsupportedOperationException()
    companion object {
        const val AUTHORITY = RelayIdentity.clipboardAuthority
        fun uri(id: String): Uri { SafeTransferStore.validID(id); return Uri.parse("content://$AUTHORITY/$id") }
        fun ephemeralURI(id: String): Uri { SafeTransferStore.validID(id); return Uri.parse("content://$AUTHORITY/ephemeral/$id") }
        fun isReceived(uri: Uri?) = uri?.authority == AUTHORITY
    }
}
