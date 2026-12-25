package local.androidrelay.companion.adb

import android.content.Context
import local.androidrelay.companion.helper.HelperExecutionIdentity
import local.androidrelay.companion.helper.HelperPhoneShellProtocol
import org.json.JSONObject
import java.nio.ByteBuffer

internal data class HelperPhoneShellRecoveryReceipt(val cleanupConfirmed: Boolean, val signalled: Boolean)

internal object HelperPhoneShellRecoveryAdmission {
    fun allows(sdk: Int, hasSavedLocalAdbIdentity: Boolean): Boolean = sdk >= 31 && hasSavedLocalAdbIdentity
}

internal object HelperPhoneShellRecoveryBootstrap {
    fun command(apk: String, ownerUID: Int): String {
        RetainedShellProtocol.apk(apk); require(ownerUID >= 10_000)
        return "CLASSPATH='$apk' /system/bin/app_process / local.androidrelay.companion.adb.HelperPhoneShellRecoveryMain '$apk' '$ownerUID'"
    }
    fun cleanup(context: Context, identity: HelperExecutionIdentity): HelperPhoneShellRecoveryReceipt {
        val apk = context.applicationInfo.sourceDir; val ownerUID = android.os.Process.myUid()
        val json = identity.json().toString().toByteArray(Charsets.UTF_8)
        require(json.size <= 3992)
        val input = ByteBuffer.allocate(4 + json.size).putInt(json.size).put(json).array()
        val resources = RetainedShellResources(); val output = StringBuilder()
        try {
            val connection = OnDeviceAdb.openHelperPhoneShellRecoveryGateway(context) { value ->
                resources.own(value)
            }
            connection.readShell(command(apk, ownerUID), input, 6_000) { bytes ->
                check(output.length + bytes.size <= 4096) { "size" }
                output.append(String(bytes, Charsets.UTF_8)); false
            }
            val value = JSONObject(output.toString())
            HelperPhoneShellProtocol.fields(value, setOf("cleanupConfirmed", "signalled"))
            return HelperPhoneShellRecoveryReceipt(value.getBoolean("cleanupConfirmed"), value.getBoolean("signalled"))
        } finally { resources.close() }
    }
}
