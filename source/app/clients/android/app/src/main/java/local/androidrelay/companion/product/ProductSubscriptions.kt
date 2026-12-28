package local.androidrelay.companion.product

import android.Manifest
import android.content.Context
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import local.androidrelay.companion.messages.MmsTransferStore
import local.androidrelay.companion.protocolv2.V2MmsLimit
import org.json.JSONArray
import org.json.JSONObject

object ProductSubscriptions {
    private var rosterSignature: String? = null
    private var rosterRevision = 0L
    @Synchronized fun list(context: Context, includeRevision: Boolean = false): JSONObject {
        val allowed = context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == android.content.pm.PackageManager.PERMISSION_GRANTED
        val items = JSONArray()
        if (allowed) context.getSystemService(SubscriptionManager::class.java).activeSubscriptionInfoList.orEmpty()
            .sortedBy { it.simSlotIndex }.forEach { sub -> items.put(JSONObject().put("id", sub.subscriptionId)
                .put("name", sub.displayName?.toString().orEmpty().take(80)).put("slot", sub.simSlotIndex)) }
        val result = JSONObject().put("permissionGranted", allowed).put("subscriptions", items)
            .put("defaultID", if (allowed) SubscriptionManager.getDefaultSmsSubscriptionId() else SubscriptionManager.INVALID_SUBSCRIPTION_ID)
        if (includeRevision) {
            val signature = result.toString()
            if (signature != rosterSignature) {
                rosterSignature = signature; rosterRevision++
                ProductSignals.changed()
            }
            result.put("revision", rosterRevision.toString())
        }
        return result
    }
    fun addStatusRevision(context: Context, status: JSONObject, capabilities: Collection<String>): JSONObject = status.apply {
        if ("messageFieldsV2" in capabilities && ProductSettings(context).allows("messages"))
            put("subscriptionsRevision", list(context, includeRevision = true).getString("revision"))
                .put("subscriptionsSourceEpoch", local.androidrelay.companion.relay.RelayObservations.publisher.sourceEpoch)
    }
    @Synchronized fun linesChanged() { rosterRevision++; ProductSignals.changed() }
    private var limitsSignature: String? = null
    private var limitsRevision = 0L
    @Synchronized @Suppress("DEPRECATION") fun mmsLimits(context: Context): JSONObject {
        val roster = list(context)
        val ids = (0 until roster.getJSONArray("subscriptions").length()).map {
            roster.getJSONArray("subscriptions").getJSONObject(it).getInt("id")
        }.toMutableSet()
        val default = SubscriptionManager.getDefaultSmsSubscriptionId()
        if (SubscriptionManager.isValidSubscriptionId(default)) ids.add(default)
        val limits = ids.take(8).map { id ->
            val config = SmsManager.getSmsManagerForSubscriptionId(id).carrierConfigValues
            mmsLimit(id, config.getInt(SmsManager.MMS_CONFIG_MAX_MESSAGE_SIZE),
                config.getInt(SmsManager.MMS_CONFIG_MAX_IMAGE_WIDTH, 640), config.getInt(SmsManager.MMS_CONFIG_MAX_IMAGE_HEIGHT, 480))
        }
        val signature = limits.joinToString { it.toMap().toString() } + roster.toString()
        if (signature != limitsSignature) { limitsRevision++; limitsSignature = signature }
        return JSONObject(local.androidrelay.companion.protocolv2.V2MmsLimits(revision = limitsRevision.toString(), limits = limits).toMap())
    }
    internal fun mmsLimit(id: Int, configured: Int, width: Int, height: Int): V2MmsLimit {
        val known = configured in 1..(20 * 1024 * 1024)
        val maximum = if (known) configured else MmsTransferStore.MAX_BYTES
        return V2MmsLimit(subscriptionID = id.toLong(), maxMessageBytes = maximum.toLong(),
            maxAttachmentBytes = (maximum - 16 * 1024).coerceAtLeast(1).toLong(),
            maxWidth = width.coerceIn(1, 8192).toLong(), maxHeight = height.coerceIn(1, 8192).toLong(), known = known)
    }
    fun resolve(context: Context, requested: String?): Int {
        if (requested.isNullOrBlank()) {
            val value = SubscriptionManager.getDefaultSmsSubscriptionId()
            check(SubscriptionManager.isValidSubscriptionId(value)) { "sim" }
            return value
        }
        val value = requested.toIntOrNull() ?: error("sim")
        check(context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == android.content.pm.PackageManager.PERMISSION_GRANTED &&
            context.getSystemService(SubscriptionManager::class.java).activeSubscriptionInfoList.orEmpty()
                .any { it.subscriptionId == value }) { "sim" }
        return value
    }
}
