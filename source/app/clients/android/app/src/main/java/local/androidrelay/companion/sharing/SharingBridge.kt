package local.androidrelay.companion.sharing

import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.util.Base64
import org.json.JSONObject
import java.io.FileNotFoundException

class SharingBridge(private val context: Context) {
    private val incoming = IncomingFileStore(context)
    private val outgoing = OutgoingFileStore(context)

    fun json(uri: Uri): String? = when (uri.path) {
        "/sharing/clipboard" -> SharedClipboardStore.snapshot(context).toString()
        "/sharing/outbox" -> outgoing.list().toString()
        else -> null
    }

    fun file(uri: Uri, mode: String): ParcelFileDescriptor {
        val parts = uri.pathSegments
        if (parts.size != 3) throw FileNotFoundException("Unknown transfer")
        return when {
            parts[1] == "incoming" && mode == "w" -> incoming.open(parts[2])
            parts[1] == "outgoing" && mode == "r" -> outgoing.open(parts[2])
            else -> throw FileNotFoundException("Unsupported transfer mode")
        }
    }

    fun call(method: String, encoded: String?): Bundle {
        val result = Bundle()
        try {
            require(encoded != null && encoded.length <= 800_000)
            val payload = JSONObject(String(Base64.decode(encoded, Base64.URL_SAFE or Base64.NO_WRAP), Charsets.UTF_8))
            when (method) {
                "sharing_clipboard_set" -> {
                    local.androidrelay.companion.clipboard.IncomingClipboardImage.cancel(context)
                    check(SharedClipboardStore.receive(context, payload) !=
                        local.androidrelay.companion.bridge.ClipboardBridgeStore.MacWriteResult.OBSOLETE) { "stale_action" }
                }
                "sharing_clipboard_ack" -> SharedClipboardStore.acknowledge(context, payload.getString("eventID"))
                "sharing_prepare" -> incoming.prepare(SharedFileManifest.parse(payload))
                "sharing_commit" -> incoming.commit(payload.getString("transferID"))
                "sharing_cancel" -> incoming.cancel(payload.getString("transferID"))
                "sharing_ack" -> outgoing.acknowledge(payload.getString("transferID"))
                else -> throw IllegalArgumentException("Unknown sharing operation")
            }
            result.putBoolean("success", true)
        } catch (error: Exception) {
            result.putBoolean("success", false)
            result.putString("reason", when (error) {
                is SharingDisabledException -> "disabled"
                is SecurityException -> "permission"
                is IllegalArgumentException -> "invalid_request"
                else -> error.message?.takeIf { it == "stale_action" || it == "permission" } ?: "unavailable"
            })
        }
        return result
    }
}
