package local.androidrelay.companion.product

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.telephony.SmsManager
import android.telephony.SmsMessage
import android.telephony.SubscriptionManager
import org.json.JSONObject
import java.util.UUID

object ProductSMS {
    private fun prefs(c:Context)=c.getSharedPreferences("sms-receipts.v1",Context.MODE_PRIVATE)
    private fun journal(c: Context) = local.androidrelay.companion.messages.MessageSendJournal(
        { id -> prefs(c).getString(id, null) }, { id, value -> save(c, id, JSONObject(value)) })
    @Synchronized fun receipt(c: Context, id: String): JSONObject = journal(c).receipt(id)
    @Synchronized @Suppress("DEPRECATION") fun send(c: Context, p: JSONObject): JSONObject {
        check(ProductDevice.granted(c, Manifest.permission.SEND_SMS)) { "permission" }
        val id = p.getString("id"); UUID.fromString(id)
        prefs(c).getString(id, null)?.let { return JSONObject(it) }
        val number = p.getString("number"); val body = p.getString("body")
        require(number.length in 1..120 && number.none { it == '\n' || it == '\r' }) { "invalid" }
        check(body.isNotBlank()) { "size" }
        if (body.length > 10_000) throw local.androidrelay.companion.messages.MessageSizeFailure(
            local.androidrelay.companion.messages.MessageSizeSource.APP_BODY, 10_000, body.length.toLong())
        local.androidrelay.companion.messages.MessageStoreReader.requireReplyAllowed(c, p)
        val subscription = ProductSubscriptions.resolve(c, p.optString("subscriptionID"))
        val manager = SmsManager.getSmsManagerForSubscriptionId(subscription)
        val parts = manager.divideMessage(body)
        return journal(c).submit(id, parts.size, subscription) {
            val sent = ArrayList(parts.indices.map { pending(c, id, it, false) })
            val delivered = ArrayList(parts.indices.map { pending(c, id, it, true) })
            if (parts.size == 1) manager.sendTextMessage(number, null, body, sent[0], delivered[0])
            else manager.sendMultipartTextMessage(number, null, parts, sent, delivered)
        }
    }
    @Synchronized fun result(c: Context, id: String, part: Int, delivery: Boolean, ok: Boolean, providerID: String? = null) {
        journal(c).result(id, part, delivery, ok, providerID)
    }
    private fun save(c:Context,id:String,r:JSONObject){
        val prefs=prefs(c);val edit=prefs.edit();val cutoff=System.currentTimeMillis()-7*24*60*60*1000L
        if (!prefs.contains(id)) {
            var retained = 0
            for ((key, value) in prefs.all) {
                if (runCatching { JSONObject(value as String).optLong("updated") < cutoff }.getOrDefault(false)) edit.remove(key)
                else retained++
            }
            check(retained < 4096) { "busy" }
        }
        check(edit.putString(id,r.put("updated",System.currentTimeMillis()).toString()).commit())
        ProductSignals.changed()
    }
    private fun pending(c:Context,id:String,part:Int,delivery:Boolean):PendingIntent {
        val intent=Intent(c,ProductSMSReceiver::class.java).setAction("local.androidrelay.SMS.$id.$part.$delivery")
        val flags=if(Build.VERSION.SDK_INT>=31)PendingIntent.FLAG_MUTABLE else 0
        return PendingIntent.getBroadcast(c,0,intent,PendingIntent.FLAG_UPDATE_CURRENT or flags)
    }
}
class ProductSMSReceiver:BroadcastReceiver(){
    private companion object {
        val results = local.androidrelay.companion.relay.RelaySerialQueue(local.androidrelay.companion.relay.RelayExecution.inbound)
    }
    override fun onReceive(c:Context,intent:Intent){
        val action=intent.action?:return;if(!action.startsWith("local.androidrelay.SMS."))return
        val values=action.removePrefix("local.androidrelay.SMS.").split('.');if(values.size!=3)return
        val id=values[0];if(runCatching{UUID.fromString(id)}.isFailure)return
        val part=values[1].toIntOrNull()?:return;val delivered=values[2].toBooleanStrictOrNull()?:return
        if(delivered){val pdu=intent.getByteArrayExtra("pdu")?:return;val format=intent.getStringExtra("format")?:return
            val status=runCatching{SmsMessage.createFromPdu(pdu,format)?.status}.getOrNull()?:return
            if(status!=0 && status!=(2 shl 16))return }
        val providerID = intent.getStringExtra("uri")?.let { uri ->
            runCatching { android.net.Uri.parse(uri) }.getOrNull()?.takeIf { it.scheme == "content" && it.authority == "sms" }
                ?.lastPathSegment?.takeIf { it.matches(Regex("[0-9]{1,18}")) }
        }
        val ok = resultCode == Activity.RESULT_OK
        val app = c.applicationContext
        val pending = goAsync()
        if (!results.submit {
            try { ProductSMS.result(app, id, part, delivered, ok, providerID) }
            finally { pending.finish() }
        }) pending.finish()
    }
}
