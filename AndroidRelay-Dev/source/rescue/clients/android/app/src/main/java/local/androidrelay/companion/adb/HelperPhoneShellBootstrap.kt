package local.androidrelay.companion.adb

import android.content.Context
import local.androidrelay.companion.helper.HelperPhoneShellProtocol

internal object HelperPhoneShellBootstrap {
    fun command(apk: String, nonce: String, ownerUID: Int): String {
        RetainedShellProtocol.apk(apk); HelperPhoneShellProtocol.requireNonce(nonce)
        require(ownerUID >= 10_000) { "owner_only" }
        return "CLASSPATH='$apk' /system/bin/nohup /system/bin/app_process / " +
            "local.androidrelay.companion.adb.HelperPhoneShellMonitorMain '$apk' '$nonce' '$ownerUID' " +
            "</dev/null >/dev/null 2>&1 &"
    }

    fun start(context: Context, apk: String, nonce: String, ownerUID: Int, admitted: () -> Boolean) {
        check(apk == context.applicationInfo.sourceDir && ownerUID == android.os.Process.myUid() && admitted()) { "permission" }
        val resources = RetainedShellResources()
        try {
            val connection = OnDeviceAdb.openGateway(context, 0x01000001, 1_048_576,
                "host::features=shell_v2;\u0000".toByteArray(Charsets.UTF_8), brokerBootstrap = true) { value ->
                resources.own(value); if (!admitted()) { value.close(); error("cancelled") }
            }
            connection.readShell(command(apk, nonce, ownerUID), 5_000) { false }
            check(admitted()) { "cancelled" }
        } finally { resources.close() }
    }
}
