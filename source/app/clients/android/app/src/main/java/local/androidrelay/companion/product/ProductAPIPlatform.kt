package local.androidrelay.companion.product

import android.content.Context
import local.androidrelay.companion.protocolv2.V2Event
import local.androidrelay.companion.relay.RelayCallStateReader
import org.json.JSONObject

internal class ProductAPIPlatform(
    private val context: Context,
    val callRead: () -> V2Event = { RelayCallStateReader.observe(context) },
    val bluetooth: (String, String?, String?, Boolean) -> JSONObject = { epoch, request, address, asked ->
        if (request == null) ProductBluetoothAudio.statusV2(context, epoch, address)
        else ProductBluetoothAudio.fresh(context, epoch, request, address, asked)
    },
    private val status: ((Boolean) -> JSONObject)? = null,
    val connectionDebugging: (Boolean?, local.androidrelay.companion.adb.ConnectionDebugging.Scope) -> Map<String, Any?> = { enabled, scope ->
        if (enabled == null) local.androidrelay.companion.adb.ConnectionDebugging.state(context)
        else {
            check(local.androidrelay.companion.adb.ConnectionDebugging.request(context, enabled, scope)) { "unavailable" }
            mapOf("accepted" to true)
        }
    },
    val connectionIntent: (Boolean) -> Map<String, Any?> = { connected ->
        if (connected) local.androidrelay.companion.adb.ConnectionDebugging.resume(context)
        else check(local.androidrelay.companion.adb.ConnectionDebugging.disconnected(context)) { "unavailable" }
        mapOf("accepted" to true)
    },
    val adbUserEnable: (String, String, () -> Boolean) -> Map<String, Any?> = { pairingID, requestID, authorized ->
        local.androidrelay.companion.adb.WirelessAdbBootSettings.enableForUser(context, pairingID, requestID, authorized)
    },
    val page: (String, String, local.androidrelay.companion.protocolv2.V2PageRequest,
        local.androidrelay.companion.relay.RelayProviderReadRegistration?, Boolean) -> JSONObject = { pairing, action, request, register, numberIdentities ->
        val decorate: ((List<Map<String, Any?>>) -> List<Map<String, Any?>>)? = if (numberIdentities)
            { rows -> local.androidrelay.companion.messages.PhoneNumberIdentity.augmentRows(context, rows) } else null
        JSONObject(local.androidrelay.companion.relay.RelayPagedSources.page(context, pairing, action, request, register, decorate).toMap())
    },
    val wirelessAdbRestoreConsent: (String, Boolean?, () -> Boolean) -> Map<String, Any?> = { pairingID, allowed, authorized ->
        check(authorized()) { "permission" }
        if (allowed == null) local.androidrelay.companion.adb.WirelessAdbBootSettings.automaticRestoreConsent(context, pairingID)
        else local.androidrelay.companion.adb.WirelessAdbBootSettings.setAutomaticRestoreConsent(context, pairingID, allowed, authorized)
    },
    val phoneAdbState: (String) -> Pair<Boolean, Boolean> = { pairingID ->
        val configuration = runCatching { local.androidrelay.companion.relay.RelayConfigurationStore.loadPairing(context, pairingID) }.getOrNull()
        val approved = local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(context, configuration)
        approved to (approved && local.androidrelay.companion.adb.OnDeviceAdb.isScreenReady(context))
    },
    val mediaCommand: (JSONObject) -> JSONObject = { ProductMedia.command(context, it) },
    val validateWallpaper: (ByteArray) -> Unit = MacWallpaper::validate,
) {
    fun readStatus(refreshPassive: Boolean, recipientAdb: Pair<Boolean, Boolean>? = null,
        includeBluetooth: Boolean = true, recipient: String? = null): JSONObject = status?.invoke(refreshPassive)
        ?: ProductDevice.status(context, refreshPassive, recipientAdb, includeBluetooth, recipient)
}
