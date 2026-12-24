package local.androidrelay.companion.messages

import android.content.Context
import android.database.Cursor
import android.net.Uri
import local.androidrelay.companion.relay.RelayPageRead

internal fun interface MessageProviderQuery {
    fun query(uri: String, projection: Array<String>, selection: String?, args: Array<String>?,
              sort: String?, read: RelayPageRead?): Cursor?
    fun openPart(context: Context, id: String): java.io.InputStream? =
        MessageProviderDiagnostics.observe(MessageProviderDiagnostics.Stage.MMS_PART_STREAM) {
            context.contentResolver.openInputStream(Uri.parse("content://mms/part/$id"))
        }
    companion object {
        fun from(context: Context) = MessageProviderQuery { uri, projection, selection, args, sort, read ->
            read?.check()
            MessageProviderDiagnostics.observe(MessageProviderDiagnostics.stage(uri, projection)) {
                context.contentResolver.query(Uri.parse(uri), projection, selection, args, sort, read?.cancellation)
            }
        }
    }
}
