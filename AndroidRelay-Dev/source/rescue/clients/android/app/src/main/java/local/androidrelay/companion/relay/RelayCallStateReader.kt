package local.androidrelay.companion.relay

import android.Manifest
import android.content.Context
import android.os.Build
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import local.androidrelay.companion.product.ProductDevice
import org.json.JSONObject
import local.androidrelay.companion.protocolv2.*

object RelayCallStateReader {
    fun read(context: Context): JSONObject = JSONObject(observe(context).forCapabilities(emptySet()).payload)
    fun observe(context: Context): V2Event = withCurrentCallGeneration { observeOnce(context) }
    private fun observeOnce(context: Context): V2Event {
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED) throw SecurityException("permission")
        val generation = RelayObservations.calls.generation
        if (Build.VERSION.SDK_INT < 31) {
            @Suppress("DEPRECATION")
            val state = context.getSystemService(TelephonyManager::class.java).callState
            return RelayObservations.calls.readAggregate(generation, state, ProductDevice.granted(context, Manifest.permission.ANSWER_PHONE_CALLS),
                ProductDevice.granted(context, Manifest.permission.CALL_PHONE))
        }
        val subscriptions = context.getSystemService(SubscriptionManager::class.java).activeSubscriptionInfoList.orEmpty()
        val telephony = context.getSystemService(TelephonyManager::class.java)
        val states = subscriptions.associate { it.subscriptionId to telephony.createForSubscriptionId(it.subscriptionId).callStateForSubscription }
        return RelayObservations.calls.read(generation, states, ProductDevice.granted(context, Manifest.permission.ANSWER_PHONE_CALLS),
            ProductDevice.granted(context, Manifest.permission.CALL_PHONE))
    }
}

internal fun <T> withCurrentCallGeneration(read: () -> T): T = try {
    read()
} catch (error: IllegalStateException) {
    if (error.message != "stale_call") throw error
    read()
}
