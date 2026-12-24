package local.androidrelay.companion.adb

import android.os.Process
import local.androidrelay.companion.helper.HelperPhoneShellFrames
import local.androidrelay.companion.helper.HelperPhoneShellProcessIdentity
import local.androidrelay.companion.helper.HelperPhoneShellProtocol
import kotlin.system.exitProcess

object HelperPhoneShellReaperMain {
    @JvmStatic fun main(args: Array<String>) {
        check(Process.myUid() == HelperPhoneShellProtocol.SHELL_UID && args.size == 2) { "shell_only" }
        val apk = RetainedShellProtocol.apk(args[0]); val nonce = HelperPhoneShellProtocol.requireNonce(args[1])
        check(System.getenv("CLASSPATH") == apk) { "apk_owner_only" }
        var receipt = HelperPhoneShellCleanupReceipt(false, false)
        try {
            val armed = requireNotNull(HelperPhoneShellFrames.read(System.`in`)) { "arm_missing" }
            HelperPhoneShellProtocol.fields(armed, setOf("kind", "nonce", "child", "watcher"))
            check(armed.getString("kind") == "arm" && armed.getString("nonce") == nonce) { "invalid_arm" }
            val child = HelperPhoneShellProcessIdentity.parse(armed.getJSONObject("child"))
            val watcher = HelperPhoneShellProcessIdentity.parse(armed.getJSONObject("watcher"))
            check(child.ppid == watcher.pid && child.bootID == watcher.bootID &&
                child.pid == child.pgid && child.pid == child.sid &&
                watcher.pid == watcher.pgid && watcher.pid == watcher.sid &&
                HelperPhoneShellProcess.exactLeader(watcher, null) &&
                HelperPhoneShellProcess.exactLeader(child, watcher.pid)) { "identity" }
            HelperPhoneShellFrames.write(System.out, HelperPhoneShellFrames.frame("ready", nonce))

            val decision = runCatching { HelperPhoneShellFrames.read(System.`in`) }.getOrNull()
            val released = decision?.let {
                runCatching {
                    HelperPhoneShellProtocol.fields(it, setOf("kind", "nonce"))
                    it.getString("kind") == "release" && it.getString("nonce") == nonce
                }.getOrDefault(false)
            } == true
            receipt = if (released && HelperPhoneShellProcess.groupGone(child)) {
                HelperPhoneShellCleanupReceipt(true, false)
            } else {
                HelperPhoneShellProcess.cleanupGroup(child, watcher.execution(), armedWhileLeaderExact = true)
            }
        } catch (_: Throwable) { }
        runCatching {
            HelperPhoneShellFrames.write(System.out, HelperPhoneShellFrames.frame("finished", nonce)
                .put("cleanupConfirmed", receipt.cleanupConfirmed).put("signalled", receipt.signalled))
        }
        exitProcess(0)
    }
}
