package local.androidrelay.companion.messages

import local.androidrelay.companion.RelayIdentity

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.os.Bundle
import android.telephony.SmsManager
import com.example.android.mmslib.pdu.*
import local.androidrelay.companion.product.ProductDevice
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductSubscriptions
import local.androidrelay.companion.product.SafeTransferStore
import local.androidrelay.companion.relay.RelayExecution
import local.androidrelay.companion.relay.RelaySerialQueue
import org.json.JSONObject
import java.io.File

object ProductMMS {
    const val AUTHORITY = RelayIdentity.mmsAuthority
    private fun prefs(c: Context) = c.getSharedPreferences("mms-receipts.v1", Context.MODE_PRIVATE)
    fun file(c: Context, id: String): File {
        SafeTransferStore.validID(id)
        return File(c.filesDir, "mms-outgoing").apply { check(mkdirs() || isDirectory) }.resolve("$id.pdu")
    }
    fun uri(id: String): Uri { SafeTransferStore.validID(id); return Uri.parse("content://$AUTHORITY/$id") }
    @Synchronized fun receipt(c: Context, id: String): JSONObject {
        SafeTransferStore.validID(id)
        return prefs(c).getString(id, null)?.let(::JSONObject)
            ?: JSONObject().put("id", id).put("offset", 0).put("state", "unknown")
    }
    @Synchronized @Suppress("DEPRECATION") fun send(c: Context, p: JSONObject): JSONObject {
        check(ProductDevice.granted(c, Manifest.permission.SEND_SMS)) { "permission" }
        val id = p.getString("id"); SafeTransferStore.validID(id)
        val previous = prefs(c).getString(id, null); if (previous != null) return JSONObject(previous)
        MessageStoreReader.requireReplyAllowed(c, p, mms = true)
        val number = p.getString("number")
        val body = p.optString("body")
        if (body.length > 10_000) throw MessageSizeFailure(MessageSizeSource.APP_BODY, 10_000, body.length.toLong())
        val subscription = ProductSubscriptions.resolve(c, p.optString("subscriptionID"))
        val manager = SmsManager.getSmsManagerForSubscriptionId(subscription)
        val assetID = p.optString("attachmentID").takeIf { it.isNotEmpty() }
        val attachment = assetID?.let { MmsTransferStore.prepared(c, it) }
        require(attachment != null || body.isNotBlank()) { "invalid" }
        val carrierLimit = manager.carrierConfigValues.getInt(SmsManager.MMS_CONFIG_MAX_MESSAGE_SIZE)
        val data = preparePdu(c, id, number, body, attachment?.first?.mime ?: "text/plain",
            attachment?.second?.readBytes() ?: ByteArray(0), subscription, carrierLimit, carrierLimit > 0, attachment?.first?.name)
        reconcile(c)
        java.io.FileOutputStream(file(c, id)).use { it.write(data); it.fd.sync() }
        val queued = JSONObject().put("id", id).put("offset", 0).put("state", "queued").put("mms", true).apply { assetID?.let { put("attachmentID", it) } }.put("actualSubscriptionID", subscription).put("parts", 1)
        save(c, id, queued)
        try {
            val intent = Intent(c, ProductMMSReceiver::class.java).setAction("local.androidrelay.MMS.$id")
            val pending = PendingIntent.getBroadcast(c, 0, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
            val overrides = if (number.contains(',')) Bundle().apply {
                putBoolean(SmsManager.MMS_CONFIG_GROUP_MMS_ENABLED, true)
            } else null
            manager.sendMultimediaMessage(c, uri(id), null, overrides, pending)
        } catch (_: Exception) {
            save(c, id, receipt(c, id).put("state", "unknown"))
        }
        return receipt(c, id)
    }
    internal fun preparePdu(c: Context, id: String, number: String, body: String, mime: String, bytes: ByteArray,
        subscription: Int, carrierLimit: Int, known: Boolean, name: String? = null): ByteArray {
        val data = compose(c, id, number, body, mime, bytes, name)
        if (data.size > MmsTransferStore.MAX_BYTES)
            throw MessageSizeFailure(MessageSizeSource.APP_MESSAGE, MmsTransferStore.MAX_BYTES.toLong(), data.size.toLong())
        if (known && data.size > carrierLimit) throw MessageSizeFailure(MessageSizeSource.CARRIER_MESSAGE, carrierLimit.toLong(), data.size.toLong(), subscription, known)
        return data
    }
    fun compose(c: Context, id: String, number: String, text: String, mime: String, bytes: ByteArray, name: String? = null): ByteArray {
        SafeTransferStore.validID(id)
        val numbers = number.split(',').map(MessageReplyRecipients::normalized)
        require(numbers.size in 1..20)
        val mediaType = messageMediaType(mime)
        require((bytes.size in 1..MmsTransferStore.MAX_BYTES || (bytes.isEmpty() && mediaType == "text/plain" && text.isNotBlank())) && text.length <= 10_000)
        val extension = when (mediaType) {
            "image/jpeg" -> "jpg"
            "image/gif" -> "gif"
            "text/plain" -> "txt"
            else -> android.webkit.MimeTypeMap.getSingleton()?.getExtensionFromMimeType(mediaType) ?: "bin"
        }
        val stem = name?.substringBeforeLast('.')?.takeIf { it.matches(Regex("[a-zA-Z0-9_-]{1,48}")) && it != "text" && it != "smil" }
        val filename = "${stem ?: "attachment"}.$extension"
        val tag = when { mediaType.startsWith("image/") -> "img"; mediaType.startsWith("video/") -> "video"; mediaType.startsWith("audio/") -> "audio"; else -> "ref" }
        val mediaElement = if (bytes.isNotEmpty()) "<$tag src=\"$filename\" region=\"Image\"/>" else ""
        val hasText = text.isNotEmpty()
        val textRegion = if (hasText) "<region id=\"Text\" top=\"75%\" width=\"100%\" height=\"25%\"/>" else ""
        val textElement = if (hasText) "<text src=\"text.txt\" region=\"Text\"/>" else ""
        val smil = "<smil><head><layout><root-layout/><region id=\"Image\" width=\"100%\" height=\"75%\"/>$textRegion</layout></head><body><par dur=\"8000ms\">$mediaElement$textElement</par></body></smil>"
        fun part(name: String, type: String, data: ByteArray): PduPart = PduPart().apply {
            contentType = type.toByteArray(Charsets.US_ASCII)
            contentLocation = name.toByteArray(Charsets.US_ASCII)
            contentId = name.substringBefore('.').toByteArray(Charsets.US_ASCII)
            if (messageMediaType(type) == "text/plain") charset = CharacterSets.UTF_8
            setData(data)
        }
        val body = PduBody().apply {
            addPart(part("smil.xml", "application/smil", smil.toByteArray(Charsets.UTF_8)))
            if (hasText) addPart(part("text.txt", "text/plain", text.toByteArray(Charsets.UTF_8)))
            if (bytes.isNotEmpty()) addPart(part(filename, mime, bytes))
        }
        val request = SendReq().apply {
            transactionId = id.toByteArray(Charsets.US_ASCII)
            to = numbers.map(::EncodedStringValue).toTypedArray()
            date = System.currentTimeMillis() / 1000
            setBody(body)
            messageClass = PduHeaders.MESSAGE_CLASS_PERSONAL_STR.toByteArray(Charsets.US_ASCII)
            expiry = 7 * 24 * 60 * 60L
            priority = PduHeaders.PRIORITY_NORMAL
            deliveryReport = PduHeaders.VALUE_NO
            readReport = PduHeaders.VALUE_NO
        }
        return requireNotNull(PduComposer(c, request).make()) { "unsupported" }
    }
    @Synchronized fun result(c: Context, id: String, sent: Boolean, providerID: String? = null) {
        val value = receipt(c, id)
        if (value.getString("state") !in listOf("queued", "unknown")) {
            if (sent && value.optString("state") == "sent" && providerID != null) {
                MessageProviderReceipt.bind(value, providerID); save(c, id, value)
            }
            return
        }
        MessageProviderReceipt.bind(value, providerID)
        save(c, id, value.put("state", if (sent) "sent" else "failed"))
        c.revokeUriPermission(uri(id), Intent.FLAG_GRANT_READ_URI_PERMISSION)
        file(c, id).delete()
        if (sent) value.optString("attachmentID").takeIf { it.isNotEmpty() }?.let { MmsTransferStore.discard(c, it) }
    }
    fun activeAttachments(c: Context): Set<String> = prefs(c).all.values.mapNotNull { value ->
        runCatching { JSONObject(value as String) }.getOrNull()?.takeIf {
            it.optString("state") in listOf("queued", "unknown") && System.currentTimeMillis() - it.optLong("updated") < MmsStagingHygiene.MAX_AGE_MS
        }?.optString("attachmentID")?.takeIf { it.isNotEmpty() }
    }.toSet()
    fun reconcile(c: Context) {
        val protected = prefs(c).all.mapNotNull { (id, value) ->
            runCatching { JSONObject(value as String) }.getOrNull()?.takeIf {
                it.optString("state") in listOf("queued", "unknown") && System.currentTimeMillis() - it.optLong("updated") < MmsStagingHygiene.MAX_AGE_MS
            }?.let { id }
        }.toSet()
        MmsStagingHygiene.reconcile(File(c.filesDir, "mms-outgoing"), System.currentTimeMillis(), protected)
    }
    fun confirmed(result: Int, response: ByteArray?): Boolean {
        if (result != Activity.RESULT_OK) return false
        if (response == null) return true
        if (response.size !in 1..65_536) return false
        return runCatching { (PduParser(response, true).parse() as? SendConf)?.responseStatus == PduHeaders.RESPONSE_STATUS_OK }.getOrDefault(false)
    }
    private fun save(c: Context, id: String, value: JSONObject) {
        val prefs = prefs(c); val edit = prefs.edit()
        val cutoff = System.currentTimeMillis() - 7 * 24 * 60 * 60_000L
        prefs.all.forEach { (key, data) -> if (runCatching { JSONObject(data as String).optLong("updated") < cutoff }.getOrDefault(false)) edit.remove(key) }
        check(prefs.contains(id) || prefs.all.count { (_, value) -> runCatching { JSONObject(value as String).optLong("updated") >= cutoff }.getOrDefault(true) } < 4096) { "busy" }
        check(edit.putString(id, value.put("updated", System.currentTimeMillis()).toString()).commit())
        ProductSignals.changed()
    }
}

class ProductMMSReceiver : BroadcastReceiver() {
    private companion object {
        val results = RelaySerialQueue(RelayExecution.inbound)
    }
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        val code = resultCode
        val pending = goAsync()
        if (!results.submit {
            try { handleResult(app, intent, code) }
            finally { pending.finish() }
        }) pending.finish()
    }
    internal fun handleResult(context: Context, intent: Intent, resultCode: Int) {
        val action = intent.action ?: return
        if (!action.startsWith("local.androidrelay.MMS.")) return
        val id = action.removePrefix("local.androidrelay.MMS.")
        if (runCatching { SafeTransferStore.validID(id) }.isFailure) return
        ProductMMS.result(context, id, ProductMMS.confirmed(resultCode, intent.getByteArrayExtra(SmsManager.EXTRA_MMS_DATA)),
            MessageProviderReceipt.row(intent.getStringExtra("uri"), "mms"))
    }
}
class MmsOutgoingProvider : ContentProvider() {
    override fun onCreate() = true
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        require(uri.authority == ProductMMS.AUTHORITY && uri.pathSegments.size == 1 && mode == "r")
        return ParcelFileDescriptor.open(ProductMMS.file(requireNotNull(context), requireNotNull(uri.lastPathSegment)), ParcelFileDescriptor.MODE_READ_ONLY)
    }
    override fun getType(uri: Uri) = "application/vnd.wap.mms-message"
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, sort: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?) = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = throw UnsupportedOperationException()
}
