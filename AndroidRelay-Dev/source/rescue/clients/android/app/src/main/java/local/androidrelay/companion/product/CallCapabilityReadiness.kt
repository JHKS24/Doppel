package local.androidrelay.companion.product

import android.Manifest
import android.content.Context
import android.os.Build
import org.json.JSONObject

internal object CallCapabilityReadiness {
    fun permissionChangesFeature(feature: String?) = feature != null && feature != "calls"
    fun applyPermissionResult(feature: String?, granted: Boolean, write: (String, Boolean) -> Unit) {
        if (feature != null && permissionChangesFeature(feature)) write(feature, granted)
    }
    fun snapshot(context: Context): JSONObject {
        fun has(permission: String) = ProductDevice.granted(context, permission)
        val observe = has(Manifest.permission.READ_PHONE_STATE)
        return JSONObject().put("history", has(Manifest.permission.READ_CALL_LOG))
            .put("contacts", has(Manifest.permission.READ_CONTACTS)).put("observe", observe)
            .put("dial", observe && has(Manifest.permission.CALL_PHONE))
            .put("control", observe && has(Manifest.permission.ANSWER_PHONE_CALLS))
            .put("headset", Build.VERSION.SDK_INT < 31 || has(Manifest.permission.BLUETOOTH_CONNECT))
    }
}
