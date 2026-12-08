package local.androidrelay.companion.helper

import android.content.Context
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import local.androidrelay.companion.adb.HelperPhoneShellBootstrap
import local.androidrelay.companion.adb.RetainedSelfUpdateInstaller
import org.json.JSONObject
import java.io.Closeable
import java.io.File
import java.security.SecureRandom
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

internal fun interface HelperPhoneShellLauncher {
    fun start(context: Context, apk: String, nonce: String, ownerUID: Int, admitted: () -> Boolean)
}

internal class HelperPhoneShellPreparation internal constructor(
    val ready: CompletableFuture<HelperPhoneShellPrepared>,
    val result: CompletableFuture<HelperShellResult>,
    private val cancelAction: () -> Unit
) : Closeable {
    override fun close() = cancelAction()
}

internal class HelperPhoneShellPrepared internal constructor(private val session: HelperPhoneShellCoordinator.Session) {
    val identity: HelperExecutionIdentity get() = session.executionIdentity()
    val result: CompletableFuture<HelperShellResult> get() = session.result
    fun commit(): Boolean = session.commit()
    fun cancel() = session.cancel()
}

internal class HelperPhoneShellExecutor(
    context: Context,
    private val shell: HelperShell,
    private val shellPolicyHash: String,
    private val bindingProvider: () -> HelperShellBindings,
    private val admitted: () -> Boolean,
    private val launcher: HelperPhoneShellLauncher = HelperPhoneShellLauncher { current, apk, nonce, uid, live ->
        HelperPhoneShellBootstrap.start(current, apk, nonce, uid, live)
    }
) {
    private val app = context.applicationContext
    fun prepare(originalCommand: String, plan: HelperShellPlan, timeoutMs: Long): HelperPhoneShellPreparation {
        check(admitted()) { "permission" }
        val nonce = ByteArray(32).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
        val currentBindings = bindingProvider()
        val config = HelperPhoneShellConfig.create(plan, originalCommand, currentBindings, shellPolicyHash, nonce, timeoutMs)
        check(config.matches(shell, currentBindings)) { "plan_changed" }
        val session = HelperPhoneShellCoordinator.Session(app, shell, config, bindingProvider, admitted)
        HelperPhoneShellCoordinator.register(session)
        HelperPhoneShellCoordinator.worker.execute {
            try { launcher.start(app, session.apk, nonce, session.ownerUID, session::current) }
            catch (error: Throwable) { session.bootstrapFailed(error) }
        }
        return HelperPhoneShellPreparation(session.ready, session.result, session::cancel)
    }
}

internal object HelperPhoneShellCoordinator {
    internal val worker = Executors.newCachedThreadPool { task -> Thread(task, "helper-phone-shell-start").apply { isDaemon = true } }
    private val deadlines = Executors.newSingleThreadScheduledExecutor { task -> Thread(task, "helper-phone-shell-owner").apply { isDaemon = true } }
    private val sessions = java.util.concurrent.ConcurrentHashMap<String, Session>()
    fun blocksManagementChannels():Boolean=sessions.values.any {it.current()}

    internal class Session(
        val context: Context,
        private val shell: HelperShell,
        config: HelperPhoneShellConfig,
        private val bindingProvider: () -> HelperShellBindings,
        private val admitted: () -> Boolean
    ) : IBinder.DeathRecipient {
        val nonce = config.nonce
        private val leaseMs = config.leaseMs
        private var configuration: HelperPhoneShellConfig? = config
        val apk: String = context.applicationInfo.sourceDir
        val ownerUID: Int = android.os.Process.myUid()
        val apkHash: String = RetainedSelfUpdateInstaller.hash(File(apk))
        val ready = CompletableFuture<HelperPhoneShellPrepared>()
        val result = CompletableFuture<HelperShellResult>()
        private val owner = Owner(this)
        private var monitorBinder: IBinder? = null
        private var monitor: IHelperPhoneShellMonitor? = null
        private var identity: HelperExecutionIdentity? = null
        private var attached = false
        private val commitFence = HelperPhoneShellCommitFence()
        private var cancelled = false
        private var terminal = false
        private val sequence = AtomicLong()
        private var heartbeat: ScheduledFuture<*>? = null
        private val startup = deadlines.schedule({ startupExpired() }, HelperPhoneShellProtocol.STARTUP_MS, TimeUnit.MILLISECONDS)

        fun current(): Boolean = synchronized(this) {
            val value = configuration
            !cancelled && !terminal && !commitFence.recoveryInProgress && value != null && sessions[nonce] === this && runCatching {
                admitted() && value.matches(shell, bindingProvider())
            }.getOrDefault(false)
        }

        fun attach(apk: String, binder: IBinder): Bundle = synchronized(this) {
            check(current() && !attached && apk == this.apk && binder.isBinderAlive) { "permission" }
            attached = true; monitorBinder = binder; monitor = IHelperPhoneShellMonitor.Stub.asInterface(binder)
            binder.linkToDeath(this, 0)
            Bundle().apply {
                putBinder("owner", owner.asBinder()); putByteArray("config", checkNotNull(configuration).wire())
                putInt("ownerUid", ownerUID); putString("apkSHA256", apkHash)
            }
        }

        fun onReady(callerUID: Int, binder: IBinder, bytes: ByteArray): Boolean {
            synchronized(this) {
                if (callerUID != HelperPhoneShellProtocol.SHELL_UID || binder != monitorBinder || !current() || identity != null || bytes.size !in 2..4096) return false
                val parsed = runCatching { HelperExecutionIdentity.parse(JSONObject(String(bytes, Charsets.UTF_8))) }.getOrNull() ?: return false
                if (parsed.pid == null || parsed.pgid != parsed.pid || parsed.sid != parsed.pid || parsed.processStartedAt == null ||
                    parsed.watcher?.pid == null || parsed.watcher.pgid == null || parsed.watcher.sid == null ||
                    parsed.watcher.pgid != parsed.watcher.pid || parsed.watcher.sid != parsed.watcher.pid ||
                    parsed.watcher.processStartedAt == null || parsed.watcher.bootID != parsed.bootID) return false
                identity = parsed; startup.cancel(false)
            }
            armHeartbeat()
            ready.complete(HelperPhoneShellPrepared(this))
            return true
        }

        fun onFinished(callerUID: Int, binder: IBinder, bytes: ByteArray) {
            val closed = synchronized(this) {
                if (callerUID != HelperPhoneShellProtocol.SHELL_UID || binder != monitorBinder || terminal) return
                runCatching { HelperPhoneShellRawResult.parse(bytes) }.getOrNull() ?: return@synchronized null
            } ?: return failTerminal(unknownResult())
            finishTerminal(runCatching { shell.result(closed.stdout, closed.stderr, closed.metadata) }.getOrElse { unknownResult() })
        }

        fun executionIdentity(): HelperExecutionIdentity = synchronized(this) { checkNotNull(identity) }

        fun commit(): Boolean {
            val (target, allowed) = synchronized(this) {
                check(identity != null) { "not_ready" }
                if (cancelled || terminal) return false
                val current = monitor
                val accepted = current != null && current()
                if (!accepted && commitFence.recoveryInProgress) return false
                if (accepted && !commitFence.begin(true)) return false
                current to accepted
            }
            if (target == null || !allowed) {
                target?.let { runCatching { it.cancel(nonce) } }
                failTerminal(cancelledBeforeStart()); return false
            }
            val accepted = try { target.commit(nonce) }
            catch (_: Throwable) {
                monitorLost()
                return false
            }
            val handled = synchronized(this) { commitFence.remoteReply(accepted) }
            if (!accepted) {
                if (handled) {
                    runCatching { target.cancel(nonce) }
                    failTerminal(cancelledBeforeStart())
                }
                return false
            }
            if (handled) armHeartbeat()
            return true
        }

        fun cancel() {
            val snapshot = synchronized(this) {
                if (cancelled || terminal) return
                cancelled = true
                Triple(monitor, commitFence.mayHaveStarted, commitFence.recoveryInProgress)
            }
            val target = snapshot.first
            if (target == null && snapshot.third) {
                return
            } else if (target == null) {
                val error = java.util.concurrent.CancellationException("cancelled_before_start")
                ready.completeExceptionally(error)
                finishTerminal(if (snapshot.second) unknownResult() else cancelledBeforeStart())
            } else runCatching { target.cancel(nonce) }.onFailure {
                finishTerminal(if (snapshot.second) unknownResult() else cancelledBeforeStart())
            }
        }

        override fun binderDied() = monitorLost()

        private fun monitorLost() {
            val snapshot = synchronized(this) {
                if (terminal) return
                val mayHaveStarted = commitFence.beginRecovery() ?: return
                heartbeat?.cancel(false); monitor = null
                mayHaveStarted to identity
            }
            val exact = snapshot.second
            if (exact == null) {
                finishTerminal(if (snapshot.first) unknownResult() else cancelledBeforeStart(cleanupConfirmed = false))
                return
            }
            worker.execute {
                val cleanupConfirmed = runCatching { HelperPhoneShellRecovery.cleanup(context, exact) }.getOrDefault(false)
                val value = if (snapshot.first) unknownResult(cleanupConfirmed) else cancelledBeforeStart(cleanupConfirmed)
                finishTerminal(value)
            }
        }

        fun bootstrapFailed(error: Throwable) {
            val shouldFail = synchronized(this) { !attached && !terminal }
            if (!shouldFail) return
            ready.completeExceptionally(IllegalStateException("phone_shell_unavailable", error))
            finishTerminal(shell.result(byteArrayOf(), byteArrayOf(), HelperShellResultMetadata(HelperShellResultState.REFUSED)))
        }

        private fun startupExpired() {
            val target = synchronized(this) {
                if (identity != null || terminal) return
                cancelled = true; monitor
            }
            ready.completeExceptionally(java.util.concurrent.TimeoutException("phone_shell_ready"))
            if (target != null) runCatching { target.cancel(nonce) }
            finishTerminal(shell.result(byteArrayOf(), byteArrayOf(), HelperShellResultMetadata(HelperShellResultState.EXPIRED)))
        }

        private fun armHeartbeat() {
            heartbeat?.cancel(false)
            heartbeat = deadlines.scheduleAtFixedRate({
                val target = synchronized(this) {
                    if (terminal || cancelled || commitFence.recoveryInProgress) null else monitor
                }
                if (target != null) {
                    val renewed = runCatching { target.renew(nonce, sequence.getAndIncrement()) }.getOrDefault(false)
                    if (renewed) runCatching { HelperPhoneShellManagementDoor.renew(context) }
                        .onFailure { monitorLost() }
                    else monitorLost()
                }
            }, (leaseMs / 3).coerceAtLeast(250), (leaseMs / 3).coerceAtLeast(250), TimeUnit.MILLISECONDS)
        }

        private fun cancelledBeforeStart(cleanupConfirmed: Boolean = true) = shell.result(byteArrayOf(), byteArrayOf(),
            HelperShellResultMetadata(HelperShellResultState.CANCELLED_BEFORE_START,
                facts = if (cleanupConfirmed) emptyList() else listOf(HelperShellResultFact.CLEANUP_UNCONFIRMED)))
        private fun unknownResult(cleanupConfirmed: Boolean = false) = shell.result(byteArrayOf(), byteArrayOf(), HelperShellResultMetadata(
            HelperShellResultState.UNKNOWN, facts = buildList {
                add(HelperShellResultFact.REMOTE_END_UNKNOWN)
                if (!cleanupConfirmed) add(HelperShellResultFact.CLEANUP_UNCONFIRMED)
            }))
        private fun failTerminal(value: HelperShellResult) = finishTerminal(value)
        private fun finishTerminal(value: HelperShellResult) {
            val remove = synchronized(this) {
                if (terminal) return
                terminal = true; startup.cancel(false); heartbeat?.cancel(false)
                commitFence.close()
                monitorBinder?.let { runCatching { it.unlinkToDeath(this, 0) } }
                configuration = null
                true
            }
            if (remove) {
                sessions.remove(nonce, this)
                runCatching { refreshManagementDoor(context) }
                if (!ready.isDone) ready.completeExceptionally(IllegalStateException("phone_shell_closed"))
                result.complete(value)
            }
        }
    }

    private class Owner(private val session: Session) : IHelperPhoneShellOwner.Stub() {
        override fun ready(monitor: IBinder, identity: ByteArray): Boolean = session.onReady(Binder.getCallingUid(), monitor, identity)
        override fun finished(monitor: IBinder, result: ByteArray) = session.onFinished(Binder.getCallingUid(), monitor, result)
    }

    fun register(session: Session) {
        check(sessions.putIfAbsent(session.nonce, session) == null)
        try { HelperPhoneShellManagementDoor.open(session.context) }
        catch (error: Throwable) { sessions.remove(session.nonce, session); throw error }
    }

    private fun refreshManagementDoor(context: Context) {
        if (sessions.values.any { it.current() }) HelperPhoneShellManagementDoor.renew(context)
        else HelperPhoneShellManagementDoor.close(context)
    }

    fun cancelAll() {
        sessions.values.toList().forEach(Session::cancel)
    }

    fun attach(context: Context, nonce: String, apk: String, binder: IBinder): Bundle {
        HelperPhoneShellProtocol.requireNonce(nonce)
        val session = sessions[nonce] ?: error("unknown_nonce")
        check(context.applicationContext === session.context || context.applicationContext.packageName == session.context.packageName) { "owner_only" }
        return session.attach(apk, binder)
    }
}
