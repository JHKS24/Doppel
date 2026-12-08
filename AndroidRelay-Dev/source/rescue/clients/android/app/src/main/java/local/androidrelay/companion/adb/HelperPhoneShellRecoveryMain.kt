package local.androidrelay.companion.adb

import android.os.Process
import local.androidrelay.companion.helper.HelperExecutionIdentity
import local.androidrelay.companion.helper.HelperPhoneShellProtocol
import org.json.JSONObject
import java.io.DataInputStream
import kotlin.system.exitProcess

object HelperPhoneShellRecoveryMain {
    @JvmStatic fun main(args: Array<String>) {
        check(Process.myUid() == HelperPhoneShellProtocol.SHELL_UID && args.size == 2) { "shell_only" }
        val apk = RetainedShellProtocol.apk(args[0]); check(System.getenv("CLASSPATH") == apk) { "apk_owner_only" }
        args[1].toInt().also { check(it >= 10_000 && it.toString() == args[1]) { "owner_only" } }
        var signalled = false; var confirmed = false
        try {
            val input = DataInputStream(System.`in`); val size = input.readInt(); require(size in 2..4000)
            val bytes = ByteArray(size); input.readFully(bytes)
            val execution = HelperExecutionIdentity.parse(JSONObject(String(bytes, Charsets.UTF_8)))
            val watcher = execution.watcher
            if (execution.pid != null && execution.pgid == execution.pid && execution.sid == execution.pid && execution.processStartedAt != null &&
                watcher?.pid != null && watcher.pgid != null && watcher.sid != null && watcher.processStartedAt != null &&
                watcher.pgid == watcher.pid && watcher.sid == watcher.pid && execution.bootID == watcher.bootID &&
                watcher.watcher == null) {
                val child = local.androidrelay.companion.helper.HelperPhoneShellProcessIdentity(execution.bootID, execution.pid,
                    watcher.pid, execution.pgid, execution.sid, execution.processStartedAt)
                val receipt = HelperPhoneShellProcess.cleanupGroup(child, watcher)
                signalled = receipt.signalled
                confirmed = receipt.cleanupConfirmed
            }
        } catch (_: Throwable) { }
        println(JSONObject().put("cleanupConfirmed", confirmed).put("signalled", signalled).toString())
        exitProcess(0)
    }
}
