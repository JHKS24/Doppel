package local.androidrelay.companion.adb

import android.os.Process
import local.androidrelay.companion.helper.HelperPhoneShellFrames
import local.androidrelay.companion.helper.HelperPhoneShellProcessIdentity
import local.androidrelay.companion.helper.HelperPhoneShellProtocol
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.util.Base64
import java.util.concurrent.atomic.AtomicReference
import kotlin.system.exitProcess

object HelperPhoneShellChildMain {
    @JvmStatic fun main(args: Array<String>) {
        check(Process.myUid() == HelperPhoneShellProtocol.SHELL_UID && args.size == 2) { "shell_only" }
        val apk = RetainedShellProtocol.apk(args[0]); val nonce = HelperPhoneShellProtocol.requireNonce(args[1])
        check(System.getenv("CLASSPATH") == apk) { "apk_owner_only" }
        var command: java.lang.Process? = null
        try {
            HelperPhoneShellProcess.isolateSession()
            val identity = HelperPhoneShellProcess.current()
            check(identity.pid == identity.pgid && identity.pid == identity.sid) { "session_owner_only" }
            val config = requireNotNull(HelperPhoneShellFrames.read(System.`in`)) { "config_missing" }
            HelperPhoneShellProtocol.fields(config, setOf("kind", "nonce", "canonicalText", "shellPath", "watcher"))
            check(config.getString("kind") == "config" && config.getString("nonce") == nonce && config.getString("shellPath") == "/system/bin/sh") { "invalid_config" }
            val watcher = HelperPhoneShellProcessIdentity.parse(config.getJSONObject("watcher"))
            check(identity.ppid == watcher.pid && watcher.bootID == identity.bootID) { "watcher_owner_only" }
            val canonical = config.getString("canonicalText")
            check(canonical.isNotEmpty() && canonical.toByteArray(Charsets.UTF_8).size <= 48 * 1024) { "command_size" }

            HelperPhoneShellFrames.write(System.out, HelperPhoneShellFrames.frame("ready", nonce).put("identity", identity.json()))
            val decision = requireNotNull(HelperPhoneShellFrames.read(System.`in`)) { "commit_missing" }
            HelperPhoneShellProtocol.fields(decision, setOf("kind", "nonce"))
            check(decision.getString("nonce") == nonce && decision.getString("kind") in setOf("commit", "cancel")) { "invalid_commit" }
            if (decision.getString("kind") == "cancel") {
                HelperPhoneShellFrames.write(System.out, HelperPhoneShellFrames.frame("finished", nonce)
                    .put("started", false).put("wrapperExit", JSONObject.NULL).put("elapsedMs", 0))
                return
            }

            val started = android.os.SystemClock.elapsedRealtime()
            command = ProcessBuilder("/system/bin/sh", "-c", HelperPhoneShellProcess.instrument(canonical, nonce)).apply {
                directory(File("/")); redirectInput(File("/dev/null")); environment().clear()
                environment()["PATH"] = "/system/bin"; environment()["HOME"] = "/"; environment()["LANG"] = "C"; environment()["LC_ALL"] = "C"
            }.start()
            val writeFailure = AtomicReference<Throwable?>()
            fun drain(input: InputStream, kind: String) = Thread({
                try {
                    input.use { stream ->
                        val buffer = ByteArray(HelperPhoneShellProtocol.OUTPUT_CHUNK_BYTES)
                        while (true) {
                            val count = stream.read(buffer); if (count < 0) break
                            HelperPhoneShellFrames.write(System.out, HelperPhoneShellFrames.frame(kind, nonce)
                                .put("bytes", Base64.getEncoder().encodeToString(buffer.copyOf(count))))
                        }
                    }
                } catch (error: Throwable) {
                    writeFailure.compareAndSet(null, error)
                }
            }, "helper-shell-$kind").apply { isDaemon = true; start() }
            val stdout = drain(command.inputStream, "stdout"); val stderr = drain(command.errorStream, "stderr")
            val wrapperExit = command.waitFor(); stdout.join(); stderr.join()
            writeFailure.get()?.let { throw it }
            HelperPhoneShellFrames.write(System.out, HelperPhoneShellFrames.frame("finished", nonce)
                .put("started", true).put("wrapperExit", wrapperExit)
                .put("elapsedMs", (android.os.SystemClock.elapsedRealtime() - started).coerceAtLeast(0)))
        } catch (_: Throwable) {
        } finally {
            runCatching { command?.outputStream?.close() }
            exitProcess(0)
        }
    }
}
