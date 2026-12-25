package local.androidrelay.companion.sharing

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import local.androidrelay.companion.relay.RelayPageRead

internal object RecentDocumentChildren {
    data class Row(val uri: Uri, val name: String?, val size: Long, val mime: String?, val modified: Long)
    fun forEach(context: Context, tree: Uri, parentID: String, read: RelayPageRead?, visit: (Row) -> Unit) =
        RecentFolderFailure.read({ read?.check() }) {
            val projection = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_SIZE,
                DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_LAST_MODIFIED)
            val cursor = context.contentResolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentID),
                projection, null, null, null, read?.cancellation)
                ?: throw RecentFolderFailure(RecentFolderFailure.Reason.PROVIDER_ERROR)
            cursor.use {
                if (cursor.extras.getString(DocumentsContract.EXTRA_ERROR) != null)
                    throw RecentFolderFailure(RecentFolderFailure.Reason.PROVIDER_ERROR)
                check(!cursor.extras.getBoolean(DocumentsContract.EXTRA_LOADING)) { "busy" }
                while (cursor.moveToNext()) {
                    read?.check()
                    visit(Row(DocumentsContract.buildDocumentUriUsingTree(tree, cursor.getString(0)),
                        cursor.getString(1), cursor.getLong(2).coerceAtLeast(0), cursor.getString(3), cursor.getLong(4)))
                }
            }
        }
}
