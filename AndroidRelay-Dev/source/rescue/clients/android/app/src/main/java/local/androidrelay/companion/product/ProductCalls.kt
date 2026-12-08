package local.androidrelay.companion.product

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.telecom.TelecomManager
import android.telephony.TelephonyManager
import org.json.JSONObject
import local.androidrelay.companion.relay.forCapabilities

object ProductCalls {
    internal val authority get() = local.androidrelay.companion.relay.RelayObservations.calls.authority
    val sourceEpoch: String get() = authority.sourceEpoch
    private var executor: CallCommandExecutor? = null
    internal fun aggregate(value: Int) = when(value) {
        TelephonyManager.CALL_STATE_IDLE -> CallStateAuthority.State.IDLE
        TelephonyManager.CALL_STATE_RINGING -> CallStateAuthority.State.RINGING
        TelephonyManager.CALL_STATE_OFFHOOK -> CallStateAuthority.State.OFFHOOK
        else -> CallStateAuthority.State.UNAVAILABLE
    }
    fun state(context: Context, fieldsV2: Boolean = false): JSONObject {
        return JSONObject(local.androidrelay.companion.relay.RelayCallStateReader.observe(context)
            .forCapabilities(if (fieldsV2) setOf("callFieldsV2") else emptySet()).payload)
    }

    @Synchronized private fun executor(context: Context): CallCommandExecutor = executor ?: CallCommandExecutor(
        authority, CallCommandStorage(context.applicationContext), android.os.SystemClock::elapsedRealtime,
        refresh = { state(context) }, mutate = { action, number, beforeDispatch ->
            when (action) {
                local.androidrelay.companion.protocolv2.V2CallAction.DIAL -> dial(context, requireNotNull(number), beforeDispatch)
                local.androidrelay.companion.protocolv2.V2CallAction.ANSWER -> answer(context, beforeDispatch)
                local.androidrelay.companion.protocolv2.V2CallAction.REJECT -> reject(context, beforeDispatch)
                local.androidrelay.companion.protocolv2.V2CallAction.END -> end(context, beforeDispatch)
            }
        }).also { executor = it }

    internal fun execute(context: Context, request: local.androidrelay.companion.protocolv2.V2CallActionRequest,
                         validateLease: () -> Unit, refresh: () -> Unit = { state(context); Unit }) =
        executor(context).execute(request, validateLease, refresh)

    @Suppress("DEPRECATION")
    fun dial(context: Context, number: String, beforeDispatch: () -> Unit = {}): JSONObject {
        val canCall = ProductDevice.granted(context, Manifest.permission.CALL_PHONE)
        val canRead = ProductDevice.granted(context, Manifest.permission.READ_PHONE_STATE)
        val telephony = context.getSystemService(TelephonyManager::class.java)
        PhoneDialPolicy.place(number, canCall, canRead,
            canRead && telephony.callState == TelephonyManager.CALL_STATE_IDLE,
            telephony::isEmergencyNumber) { normalized ->
            if (context.checkSelfPermission(Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED)
                throw SecurityException("permission")
            beforeDispatch()
            try {
                context.getSystemService(TelecomManager::class.java)
                    .placeCall(Uri.fromParts("tel", normalized, null), Bundle())
            } catch (_: SecurityException) { throw SecurityException("permission") }
        }
        return state(context)
    }

    @Suppress("DEPRECATION")
    fun answer(context: Context, beforeDispatch: () -> Unit = {}): JSONObject {
        requireRinging(context)
        beforeDispatch()
        try { context.getSystemService(TelecomManager::class.java).acceptRingingCall() }
        catch (_: SecurityException) { throw SecurityException("permission") }
        return state(context)
    }

    @Suppress("DEPRECATION")
    fun reject(context: Context, beforeDispatch: () -> Unit = {}): JSONObject {
        requireRinging(context)
        beforeDispatch()
        try { check(context.getSystemService(TelecomManager::class.java).endCall()) { "unsupported" } }
        catch (_: SecurityException) { throw SecurityException("permission") }
        return state(context)
    }

    private fun requireRinging(context: Context) {
        requireControl(context)
        @Suppress("DEPRECATION")
        check(context.getSystemService(TelephonyManager::class.java).callState ==
            TelephonyManager.CALL_STATE_RINGING) { "not_ringing" }
    }

    @Suppress("DEPRECATION")
    fun end(context: Context, beforeDispatch: () -> Unit = {}): JSONObject {
        requireControl(context)
        check(context.getSystemService(TelephonyManager::class.java).callState ==
            TelephonyManager.CALL_STATE_OFFHOOK) { "no_active_call" }
        beforeDispatch()
        try { check(context.getSystemService(TelecomManager::class.java).endCall()) { "unsupported" } }
        catch (_: SecurityException) { throw SecurityException("permission") }
        return state(context)
    }

    private fun requireControl(context: Context) {
        if (context.checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) !=
            PackageManager.PERMISSION_GRANTED) throw SecurityException("permission")
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) !=
            PackageManager.PERMISSION_GRANTED) throw SecurityException("permission")
    }

    internal fun stateName(value: Int): String = when (value) {
        TelephonyManager.CALL_STATE_RINGING -> "ringing"
        TelephonyManager.CALL_STATE_OFFHOOK -> "active"
        else -> "idle"
    }
}
