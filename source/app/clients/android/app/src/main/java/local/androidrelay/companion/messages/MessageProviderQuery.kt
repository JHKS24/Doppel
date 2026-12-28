package local.androidrelay.companion.messages

import android.content.ContentProviderOperation
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.provider.Telephony
import local.androidrelay.companion.relay.RelayPageRead

internal fun interface MessageProviderQuery {
    fun chats(): Boolean = false
    fun confirmMmsAddresses(expected: List<Pair<MmsStoreReader.Row, String>>, read: RelayPageRead): Map<String, String> = emptyMap()
    fun query(uri: String, projection: Array<String>, selection: String?, args: Array<String>?,
              sort: String?, read: RelayPageRead?): Cursor?
    fun openPart(context: Context, id: String): java.io.InputStream? =
        MessageProviderDiagnostics.observe(MessageProviderDiagnostics.Stage.MMS_PART_STREAM) {
            context.contentResolver.openInputStream(Uri.parse("content://mms/part/$id"))
        }
    companion object {
        fun from(context: Context): MessageProviderQuery = object : MessageProviderQuery {
            private val chats by lazy { ChatStoreReader.installed(context) }
            override fun chats() = chats
            override fun confirmMmsAddresses(expected: List<Pair<MmsStoreReader.Row, String>>, read: RelayPageRead): Map<String, String> {
                if (android.os.Build.VERSION.SDK_INT < 30) return emptyMap()
                val operations = expected.mapTo(ArrayList(expected.size)) { (row, peer) ->
                    ContentProviderOperation.newAssertQuery(Uri.parse(row.addressUri))
                        .withSelection("type = ?", arrayOf(row.addressType))
                        .withValue("address", peer).withExceptionAllowed(true).build()
                }
                read.check()
                val results = context.contentResolver.applyBatch("mms", operations)
                read.check()
                val confirmed = mutableMapOf<String, String>()
                results.forEachIndexed { index, result ->
                    val failure = result.exception
                    if (failure is SecurityException || failure is android.os.OperationCanceledException) throw failure
                    if (failure == null && result.count == 1) {
                        val (row, peer) = expected[index]
                        confirmed[row.id] = peer.take(120)
                    }
                }
                return confirmed
            }
            override fun query(uri: String, projection: Array<String>, selection: String?, args: Array<String>?,
                               sort: String?, read: RelayPageRead?): Cursor? {
                read?.check()
                return MessageProviderDiagnostics.observe(MessageProviderDiagnostics.stage(uri, projection)) {
                    val source = if (uri == "content://mms") Telephony.Mms.CONTENT_URI else Uri.parse(uri)
                    context.contentResolver.query(source, projection, selection, args, sort, read?.cancellation)
                }
            }
        }
    }
}
