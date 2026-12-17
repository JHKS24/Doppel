package local.androidrelay.companion.adb

import android.content.AttributionSource
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.Process
import android.system.OsConstants
import local.androidrelay.companion.RelayIdentity
import local.androidrelay.companion.helper.HelperPhoneShellAction
import local.androidrelay.companion.helper.HelperPhoneShellConfig
import local.androidrelay.companion.helper.HelperPhoneShellFrames
import local.androidrelay.companion.helper.HelperPhoneShellLifecycle
import local.androidrelay.companion.helper.HelperPhoneShellOutputAccumulator
import local.androidrelay.companion.helper.HelperPhoneShellPhase
import local.androidrelay.companion.helper.HelperPhoneShellProcessIdentity
import local.androidrelay.companion.helper.HelperPhoneShellProtocol
import local.androidrelay.companion.helper.HelperPhoneShellRawResult
import local.androidrelay.companion.helper.HelperShell
import local.androidrelay.companion.helper.HelperShellResultFact
import local.androidrelay.companion.helper.HelperShellResultMetadata
import local.androidrelay.companion.helper.HelperShellResultState
import local.androidrelay.companion.helper.IHelperPhoneShellMonitor
import local.androidrelay.companion.helper.IHelperPhoneShellOwner
import org.json.JSONObject
import java.io.File
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile
import kotlin.system.exitProcess

private enum class HelperPhoneShellStop { REJECTED, TIMEOUT, OUTPUT_LIMIT, CANCELLED, LEASE_LOST, OWNER_DIED, PROTOCOL }

object HelperPhoneShellMonitorMain {
    @JvmStatic fun main(args: Array<String>) {
        check(Process.myUid() == HelperPhoneShellProtocol.SHELL_UID && args.size == 3) { "shell_only" }
        check(android.os.Build.VERSION.SDK_INT >= 31) { "unsupported_version" }
        val apk = RetainedShellProtocol.apk(args[0]); val nonce = HelperPhoneShellProtocol.requireNonce(args[1])
        val ownerUID = args[2].toInt().also { check(it >= 10_000 && it.toString() == args[2]) { "owner_only" } }
        check(System.getenv("CLASSPATH") == apk) { "apk_owner_only" }
        if (android.os.Looper.getMainLooper() == null) android.os.Looper.prepareMainLooper()
        RetainedSelfUpdateInstaller.initialize()
        HelperPhoneShellProcess.isolateSession()
        HelperPhoneShellProcess.enableSubreaper()
        val watcher = HelperPhoneShellProcess.current()
        val monitor = Monitor(apk, nonce, ownerUID, watcher)
        try { monitor.run() }
        catch (_: Throwable) { monitor.failStartup() }
        finally { monitor.close(); exitProcess(0) }
    }

    private class Monitor(
        private val apk: String,
        private val nonce: String,
        private val ownerUID: Int,
        private val watcher: HelperPhoneShellProcessIdentity
    ) : IHelperPhoneShellMonitor.Stub(), IBinder.DeathRecipient {
        private val lock = Any()
        private val lifecycle = HelperPhoneShellLifecycle(HelperPhoneShellProtocol.LEASE_MS)
        private val scheduler = Executors.newSingleThreadScheduledExecutor { task -> Thread(task, "helper-shell-watchdog").apply { isDaemon = true } }
        private var leaseTask: ScheduledFuture<*>? = null
        private var deadlineTask: ScheduledFuture<*>? = null
        private var killTask: ScheduledFuture<*>? = null
        private var child: java.lang.Process? = null
        private var childIdentity: HelperPhoneShellProcessIdentity? = null
        private var reaper: java.lang.Process? = null
        private var reaperReleased = false
        private var owner: IHelperPhoneShellOwner? = null
        private var ownerBinder: IBinder? = null
        private var config: HelperPhoneShellConfig? = null
        private var stop: HelperPhoneShellStop? = null
        private var committed = false
        private var childFinished = false
        private var delivered = false
        private var ownerAccepted = false
        private var descendantCleanupConfirmed = false
        private val output = HelperPhoneShellOutputAccumulator()
        private var startedAtMs = 0L
        private val startupTask = scheduler.schedule({
            val stalled = synchronized(lock) { !ownerAccepted && !delivered }
            if (stalled) Process.killProcess(Process.myPid())
        }, HelperPhoneShellProtocol.STARTUP_MS, TimeUnit.MILLISECONDS)

        override fun binderDied() { requestStop(HelperPhoneShellStop.OWNER_DIED) }
        private fun caller() { check(Binder.getCallingUid() == ownerUID) { "owner_only" } }

        override fun commit(value: String): Boolean {
            caller(); if (value != nonce) return false
            val accepted = synchronized(lock) {
                val now = android.os.SystemClock.elapsedRealtime()
                if (!lifecycle.commit(now)) false else {
                    committed = true; startedAtMs = now
                    deadlineTask = scheduler.schedule({ requestStop(HelperPhoneShellStop.TIMEOUT) },
                        checkNotNull(config).timeoutMs, TimeUnit.MILLISECONDS)
                    true
                }
            }
            if (!accepted) return false
            return try {
                HelperPhoneShellFrames.write(checkNotNull(child).outputStream, HelperPhoneShellFrames.frame("commit", nonce))
                true
            } catch (_: Throwable) {
                requestStop(HelperPhoneShellStop.PROTOCOL)
                true
            }
        }

        override fun renew(value: String, sequence: Long): Boolean {
            caller(); if (value != nonce || sequence < 0) return false
            return synchronized(lock) {
                val accepted = lifecycle.renew(sequence, android.os.SystemClock.elapsedRealtime())
                if (accepted) armLeaseLocked()
                accepted
            }
        }

        override fun cancel(value: String) {
            caller(); if (value == nonce) requestStop(HelperPhoneShellStop.CANCELLED)
        }

        fun run() {
            val attached = attachProvider()
            val configBytes = requireNotNull(attached.getByteArray("config"))
            check(attached.getInt("ownerUid", -1) == ownerUID && attached.getString("apkSHA256") == RetainedSelfUpdateInstaller.hash(File(apk))) { "apk_owner_only" }
            val parsed = HelperPhoneShellConfig.parse(configBytes)
            check(parsed.nonce == nonce); validatePlan(parsed)
            config = parsed
            owner = IHelperPhoneShellOwner.Stub.asInterface(requireNotNull(attached.getBinder("owner")))
            ownerBinder = owner!!.asBinder().also { it.linkToDeath(this, 0) }

            val process = ProcessBuilder("/system/bin/app_process", "/", "local.androidrelay.companion.adb.HelperPhoneShellChildMain", apk, nonce)
                .apply { directory(File("/")); environment()["CLASSPATH"] = apk }.start()
            child = process
            HelperPhoneShellFrames.write(process.outputStream, HelperPhoneShellFrames.frame("config", nonce)
                .put("canonicalText", parsed.canonicalText).put("shellPath", parsed.shellPath).put("watcher", watcher.json()))
            val ready = requireNotNull(HelperPhoneShellFrames.read(process.inputStream)) { "ready_missing" }
            HelperPhoneShellProtocol.fields(ready, setOf("kind", "nonce", "identity"))
            check(ready.getString("kind") == "ready" && ready.getString("nonce") == nonce)
            val identity = HelperPhoneShellProcessIdentity.parse(ready.getJSONObject("identity"))
            check(identity.ppid == watcher.pid && identity.pgid == identity.pid && identity.sid == identity.pid &&
                identity.bootID == watcher.bootID && HelperPhoneShellProcess.exactLeader(identity, watcher.pid)) { "child_owner_only" }
            childIdentity = identity
            armReaper(identity)
            synchronized(lock) { check(lifecycle.ready(android.os.SystemClock.elapsedRealtime())); armLeaseLocked() }
            val execution = identity.execution(watcher)
            if (owner?.ready(asBinder(), execution.json().toString().toByteArray(Charsets.UTF_8)) == true) {
                synchronized(lock) { ownerAccepted = true; startupTask.cancel(false) }
            } else {
                requestStop(HelperPhoneShellStop.REJECTED)
            }

            var finished: JSONObject? = null
            while (true) {
                val frame = HelperPhoneShellFrames.read(process.inputStream) ?: break
                check(frame.getString("nonce") == nonce)
                when (frame.getString("kind")) {
                    "stdout", "stderr" -> {
                        HelperPhoneShellProtocol.fields(frame, setOf("kind", "nonce", "bytes"))
                        val bytes = Base64.getDecoder().decode(frame.getString("bytes"))
                        check(bytes.size <= HelperPhoneShellProtocol.OUTPUT_CHUNK_BYTES) { "chunk_size" }
                        append(frame.getString("kind"), bytes)
                    }
                    "finished" -> {
                        HelperPhoneShellProtocol.fields(frame, setOf("kind", "nonce", "started", "wrapperExit", "elapsedMs"))
                        finished = frame
                        synchronized(lock) {
                            childFinished = true; lifecycle.finish(); deadlineTask?.cancel(false); leaseTask?.cancel(false)
                        }
                        break
                    }
                    else -> error("invalid_frame")
                }
            }
            finishProcess(process)
            finishReaper()
            finishDescendants()
            deliver(closedResult(finished))
        }

        private fun armReaper(identity: HelperPhoneShellProcessIdentity) {
            val process = ProcessBuilder("/system/bin/app_process", "/", "local.androidrelay.companion.adb.HelperPhoneShellReaperMain", apk, nonce)
                .apply {
                    directory(File("/")); environment()["CLASSPATH"] = apk
                    redirectError(File("/dev/null"))
                }.start()
            synchronized(lock) { check(reaper == null); reaper = process }
            HelperPhoneShellFrames.write(process.outputStream, HelperPhoneShellFrames.frame("arm", nonce)
                .put("child", identity.json()).put("watcher", watcher.json()))
            val ready = requireNotNull(HelperPhoneShellFrames.read(process.inputStream)) { "reaper_ready_missing" }
            HelperPhoneShellProtocol.fields(ready, setOf("kind", "nonce"))
            check(ready.getString("kind") == "ready" && ready.getString("nonce") == nonce) { "reaper_ready" }
            Thread({
                runCatching { process.waitFor() }
                val unexpected = synchronized(lock) { reaper === process && !reaperReleased && !delivered }
                if (unexpected) requestStop(HelperPhoneShellStop.PROTOCOL)
            }, "helper-shell-reaper-watch").apply { isDaemon = true; start() }
        }

        private fun finishReaper() {
            val (process, clean) = synchronized(lock) {
                val current = reaper ?: return
                if (reaperReleased) return
                reaperReleased = true
                current to (childIdentity?.let(HelperPhoneShellProcess::groupGone) == true)
            }
            if (clean) {
                runCatching { HelperPhoneShellFrames.write(process.outputStream, HelperPhoneShellFrames.frame("release", nonce)) }
                    .onFailure { runCatching { process.outputStream.close() } }
            } else {
                runCatching { process.outputStream.close() }
            }
            if (!runCatching { process.waitFor(HelperPhoneShellProtocol.TERM_GRACE_MS + 1_000, TimeUnit.MILLISECONDS) }
                    .getOrDefault(false)) {
                process.destroyForcibly()
                runCatching { process.waitFor(500, TimeUnit.MILLISECONDS) }
            }
            runCatching { process.outputStream.close() }
            runCatching { process.inputStream.close() }
        }

        private fun validatePlan(value: HelperPhoneShellConfig) {
            val bytes = ZipFile(apk).use { archive ->
                val entry = checkNotNull(archive.getEntry("assets/helper/shell-policy.json")) { "policy_missing" }
                archive.getInputStream(entry).use { input -> input.readBytes().also { require(it.size <= 256 * 1024) { "policy_size" } } }
            }
            check(HelperPhoneShellProtocol.sha256(bytes) == value.shellPolicyHash) { "policy_changed" }
            value.replan(HelperShell(JSONObject(String(bytes, Charsets.UTF_8))))
            check((value.executablePaths + value.shellPath).all { path -> File(path).isFile && File(path).canExecute() }) { "executable_missing" }
        }

        private fun attachProvider(): Bundle {
            val manager = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null)
            val authority = RelayIdentity.bridgeAuthority; val token = Binder()
            val holder = manager.javaClass.getMethod("getContentProviderExternal", String::class.java,
                Int::class.javaPrimitiveType, IBinder::class.java, String::class.java)
                .invoke(manager, authority, Process.myUid() / 100000, token, "doppel-helper-shell") ?: error("provider_missing")
            return try {
                val provider = holder.javaClass.getField("provider").get(holder)
                val call = provider.javaClass.methods.first { it.name == "call" && it.parameterTypes.size == 5 &&
                    it.parameterTypes.first().name == "android.content.AttributionSource" }.apply { isAccessible = true }
                val attribution = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    AttributionSource.Builder(Process.myUid()).setPackageName("com.android.shell").build()
                } else error("provider_missing")
                call.invoke(provider, attribution, authority, "attach_helper_phone_shell", nonce,
                    Bundle().apply { putBinder("monitor", asBinder()); putString("apk", apk) }) as Bundle
            } finally {
                manager.javaClass.getMethod("removeContentProviderExternalAsUser", String::class.java,
                    IBinder::class.java, Int::class.javaPrimitiveType).invoke(manager, authority, token, Process.myUid() / 100000)
            }
        }

        private fun armLeaseLocked() {
            leaseTask?.cancel(false)
            val remaining = (lifecycle.leaseDeadlineMs - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(1)
            leaseTask = scheduler.schedule({
                val expired = synchronized(lock) { lifecycle.expired(android.os.SystemClock.elapsedRealtime()) != HelperPhoneShellAction.NONE }
                if (expired) requestStop(HelperPhoneShellStop.LEASE_LOST, lifecycleChanged = true)
            }, remaining, TimeUnit.MILLISECONDS)
        }

        private fun append(kind: String, bytes: ByteArray) {
            val overflow = output.append(kind == "stdout", bytes)
            if (overflow) requestStop(HelperPhoneShellStop.OUTPUT_LIMIT)
        }

        private fun requestStop(reason: HelperPhoneShellStop, lifecycleChanged: Boolean = false) {
            val beforeStart: Boolean
            val identity: HelperPhoneShellProcessIdentity?
            val process: java.lang.Process?
            synchronized(lock) {
                if (stop != null || childFinished || lifecycle.phase == HelperPhoneShellPhase.FINISHED && delivered) return
                val wasCommitted = committed
                if (!lifecycleChanged) lifecycle.cancel()
                stop = reason; beforeStart = !wasCommitted; identity = childIdentity; process = child
            }
            if (beforeStart) runCatching {
                process?.let { HelperPhoneShellFrames.write(it.outputStream, HelperPhoneShellFrames.frame("cancel", nonce)) }
            }
            val termSent = !beforeStart && identity?.let {
                HelperPhoneShellProcess.signalGroup(it, watcher.pid, OsConstants.SIGTERM)
            } == true
            killTask?.cancel(false)
            killTask = scheduler.schedule({
                val exact = synchronized(lock) { childIdentity }
                if (termSent && exact != null && !HelperPhoneShellProcess.groupGone(exact))
                    HelperPhoneShellProcess.signalVerifiedGroup(exact, OsConstants.SIGKILL)
                synchronized(lock) { child }?.takeIf { it.isAlive }?.destroyForcibly()
            }, HelperPhoneShellProtocol.TERM_GRACE_MS, TimeUnit.MILLISECONDS)
        }

        private fun finishProcess(process: java.lang.Process) {
            runCatching { process.outputStream.close() }
            if (!process.waitFor(HelperPhoneShellProtocol.TERM_GRACE_MS + 500, TimeUnit.MILLISECONDS)) {
                childIdentity?.let { HelperPhoneShellProcess.signalGroup(it, watcher.pid, OsConstants.SIGKILL) }
                process.destroyForcibly(); process.waitFor(1_000, TimeUnit.MILLISECONDS)
            }
        }

        private fun finishDescendants() {
            val receipt = runCatching { HelperPhoneShellProcess.cleanupDescendants(watcher) }
                .getOrDefault(HelperPhoneShellCleanupReceipt(false, false))
            synchronized(lock) { descendantCleanupConfirmed = receipt.cleanupConfirmed }
        }

        private fun closedResult(frame: JSONObject?): HelperPhoneShellRawResult {
            val reason = synchronized(lock) { stop }
            val exact = childIdentity
            val cleanup = (exact == null || HelperPhoneShellProcess.groupGone(exact)) &&
                synchronized(lock) { descendantCleanupConfirmed }
            val out = output.stdout(); val err = output.stderr()
            val elapsed = if (frame != null) HelperPhoneShellProtocol.long(frame, "elapsedMs")
                else if (startedAtMs == 0L) 0 else (android.os.SystemClock.elapsedRealtime() - startedAtMs).coerceAtLeast(0)
            val telemetry = if (reason == null && frame?.optBoolean("started") == true && exact != null)
                HelperPhoneShellProcess.telemetry(out, nonce, checkNotNull(config).executablePaths.size) else null
            val state = when {
                reason == HelperPhoneShellStop.TIMEOUT -> HelperShellResultState.TIMED_OUT
                reason == HelperPhoneShellStop.REJECTED || reason == HelperPhoneShellStop.PROTOCOL && !committed -> HelperShellResultState.REFUSED
                reason == HelperPhoneShellStop.LEASE_LOST && !committed -> HelperShellResultState.EXPIRED
                !committed && reason != null -> HelperShellResultState.CANCELLED_BEFORE_START
                reason == null && telemetry != null -> HelperShellResultState.FINISHED
                else -> HelperShellResultState.UNKNOWN
            }
            val facts = buildList {
                if (!cleanup) add(HelperShellResultFact.CLEANUP_UNCONFIRMED)
                if (state == HelperShellResultState.UNKNOWN) add(HelperShellResultFact.REMOTE_END_UNKNOWN)
            }
            return HelperPhoneShellRawResult(HelperShellResultMetadata(state, telemetry?.exitCode, null,
                state == HelperShellResultState.TIMED_OUT, output.truncated, elapsed, telemetry?.stageExitCodes.orEmpty(), facts),
                telemetry?.stdout ?: out, err)
        }

        private fun deliver(result: HelperPhoneShellRawResult) {
            val callback = synchronized(lock) { if (delivered) null else { delivered = true; owner } } ?: return
            runCatching { callback.finished(asBinder(), result.wire()) }
        }

        fun failStartup() {
            requestStop(HelperPhoneShellStop.PROTOCOL)
            val process = synchronized(lock) { child }
            if (process != null) runCatching { finishProcess(process) }
            finishReaper()
            finishDescendants()
            deliver(closedResult(null))
        }

        fun close() {
            finishReaper()
            startupTask.cancel(false); deadlineTask?.cancel(false); leaseTask?.cancel(false); killTask?.cancel(false); scheduler.shutdownNow()
            runCatching { ownerBinder?.unlinkToDeath(this, 0) }
            runCatching { child?.outputStream?.close() }
        }
    }
}
