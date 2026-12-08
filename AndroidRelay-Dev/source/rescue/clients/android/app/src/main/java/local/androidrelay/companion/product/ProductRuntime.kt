package local.androidrelay.companion.product

import local.androidrelay.companion.sharing.PhotosMimePolicy
import local.androidrelay.companion.UiText

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

object ProductRuntime {
    @Volatile private var primaryPairingID: String? = null
    internal val phoneMedia: ProductPhoneMedia by lazy { ProductPhoneMedia() }
    @Volatile private var store: SafeTransferStore? = null
    @Volatile var lastMacSeen: Long = 0
        private set
    fun markMacSeen(now: Long = System.currentTimeMillis()) {
        val becameFresh = synchronized(this) {
            val wasFresh = ProductConnectionFreshness.localExpiryDelayMillis(lastMacSeen, now) != null
            lastMacSeen = now
            !wasFresh
        }
        if (becameFresh) ProductSignals.localChanged()
    }
    private var macAlias: String? = null
    private var reportedMacName: String = ""
    @Volatile var macName: String = ""
        private set
    @Volatile var macActive = true
        private set
    @Volatile var mirrorOpen = false
        private set
    @Volatile var macLowPower = false
        private set
    @Volatile var macBattery: MacBatteryState? = null
        private set
    fun selectMacTarget(pairingID: String?, name: String, alias: String? = null) {
        val changed = synchronized(this) {
            val targetChanged = primaryPairingID != pairingID
            val previousName = macName
            if (targetChanged) {
                primaryPairingID = pairingID
                lastMacSeen = 0
                reportedMacName = name.filterNot { it.isISOControl() }.trim().take(80)
                macActive = true; mirrorOpen = false; macLowPower = false
                macBattery = null
            }
            macAlias = alias
            macName = macAlias ?: reportedMacName
            targetChanged || previousName != macName
        }
        if (changed) ProductSignals.localChanged()
    }
    fun updateMacStatus(parameters: JSONObject, authenticatedBinding: String? = null, context: Context? = null) {
        if (authenticatedBinding != null && context != null && (parameters.has("helperInstallationID") || parameters.has("helperDirty")))
            local.androidrelay.companion.helper.HelperRuntime.onPeerStatus(context, authenticatedBinding,
                parameters.optString("helperInstallationID"), parameters.optString("helperDirty"),parameters.optString("helperCredentials").takeIf {it.isNotEmpty()})
        updateMacName(parameters.optString("macName"))
        if (parameters.has("macActive")) {
            val active = parameters.optBoolean("macActive", true)
            val mirror = parameters.optBoolean("mirrorOpen", false)
            val lowPower = parameters.optBoolean("macLowPower", false)
            val changed = active != macActive || mirror != mirrorOpen || lowPower != macLowPower
            macActive = active; mirrorOpen = mirror; macLowPower = lowPower
            if (changed) ProductSignals.localChanged()
        }
        if (parameters.has("macBatteryStatus")) {
            val next = MacBatteryState.parse(MacBatteryState.KEYS.associateWith { parameters.optString(it) })
            val changed = synchronized(this) { (macBattery != next).also { macBattery = next } }
            if (changed) ProductSignals.localChanged()
        }
    }
    fun updateMacName(value: String) {
        val name = value.filterNot { it.isISOControl() }.trim().take(80)
        if (name.isEmpty()) return
        val changed = synchronized(this) {
            reportedMacName = name
            val displayName = macAlias ?: name
            (displayName != macName).also { macName = displayName }
        }
        if (changed) ProductSignals.localChanged()
    }
    @Synchronized fun store(context: Context): SafeTransferStore = store ?: SafeTransferStore(
        File(context.filesDir, "product-transfers.v1"), externalReserved = { TransferStagingBudget.reserved(context.filesDir) }).also { store = it }
    fun import(context: Context, uri: Uri): FileManifest {
        val settings = ProductSettings(context)
        val mime = context.contentResolver.getType(uri) ?: "application/octet-stream"
        check(settings.connected && (settings.enabled("files") || (PhotosMimePolicy.supports(mime) && settings.enabled("photos")))) { "disabled" }
        require(uri.scheme == "content")
        val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: UiText.text("파일")
        val input = context.contentResolver.openInputStream(uri) ?: throw TransferFailure("permission")
        return store(context).stage(name, mime, input).also { ProductSignals.changed() }
    }
    fun json(m: FileManifest): JSONObject = JSONObject().put("id",m.id).put("name",m.name)
        .put("size",m.size).put("sha256",m.sha256).put("mime",m.mime)
    fun json(a: FileAck): JSONObject = JSONObject().put("id",a.id).put("offset",a.offset).put("state",a.state)
    fun list(context: Context, photos: Boolean): JSONObject = JSONObject().put("files", JSONArray().apply {
        store(context).outgoing().filter { !photos || PhotosMimePolicy.supports(it.mime) }.forEach { put(json(it)) }
    })
}
