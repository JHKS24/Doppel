package local.androidrelay.companion.adb

import android.content.Context
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import local.androidrelay.companion.product.ProductSettings
import java.io.Closeable
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal object RetainedShellBrokerOwner : RetainedShellBrokerOwnerRuntime() {
    internal class NoLiveUpdateBroker : IllegalStateException("unavailable")
}

internal open class RetainedShellBrokerOwnerRuntime {
    protected data class Settings(val connected: Boolean, val screen: Boolean, val clipboard: Boolean)
    protected open fun now() = SystemClock.elapsedRealtime()
    protected open fun applicationContext(context: Context): Context = context.applicationContext
    protected open fun supported() = android.os.Build.VERSION.SDK_INT >= 31
    protected open fun approved(context: Context) = OnDeviceAdb.brokerApproved(context)
    protected open fun childApproved(context: Context) = OnDeviceAdb.gatewayApproved(context)
    protected open fun settings(context: Context) = ProductSettings(context).let {
        Settings(it.connected, it.enabled("screen"), it.enabled("clipboard"))
    }
    protected open fun route(context: Context) = ApprovedLocalShellBootstrap.route(context)
    protected open fun executePreparation(task: () -> Unit) {
        local.androidrelay.companion.relay.RelayExecution.updates.execute(task)
    }
    protected open fun asOwner(action: () -> Boolean): Boolean {
        val identity = Binder.clearCallingIdentity()
        try { return action() } finally { Binder.restoreCallingIdentity(identity) }
    }
    protected open fun ownerCallback(
        renew: (Int, IBinder, Long) -> Boolean,
        ended: (Int, IBinder, Int) -> Unit,
        ready: (Int, IBinder) -> Boolean,
    ): IRetainedShellOwner = object : IRetainedShellOwner.Stub() {
        override fun renew(broker: IBinder, sequence: Long) = renew(Binder.getCallingUid(), broker, sequence)
        override fun ended(broker: IBinder, reason: Int) = ended(Binder.getCallingUid(), broker, reason)
        override fun ready(broker: IBinder) = ready(Binder.getCallingUid(), broker)
    }
    protected open fun brokerInterface(binder: IBinder): IRetainedShellBroker = IRetainedShellBroker.Stub.asInterface(binder)
    protected open fun attached(context: Context, successor: Boolean) {
        OnDeviceAdb.screenPrepared(context)
        RetainedUpdateHandoffStore.clear(context)
        if (successor) {
            local.androidrelay.companion.relay.RelayFailureDiagnostics.update(8)
            OnDeviceAdb.recover(context, freshEvent = true, deferIfBusy = true)
        }
    }
    protected open fun lost(context: Context, short: Boolean) { OnDeviceAdb.brokerLost(context, short) }
    protected open fun changed() { local.androidrelay.companion.product.ProductSignals.changed() }
    protected open fun joinDiagnostic(message: String) { android.util.Log.i("RelayShellBroker", message) }
    protected open fun endDiagnostic(reason: Int) {
        local.androidrelay.companion.relay.RelayFailureDiagnostics.shellEnd(reason)
    }
    protected open fun recoveryDiagnostic(stage: Int, reason: Int) {
        local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(stage, reason)
    }
    protected open fun openChild(child: RetainedShellChild, operation: Int, config: ByteArray) = child.open(operation, config)
    protected inner class Start(
        val scope: RetainedShellBinding,
        val generation: Long,
        val expires: Long = now() + 8000,
        val nonce: String = ByteArray(32).also(java.security.SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) },
        val mediaEpoch: Long? = null,
        @Volatile var approvedRoute: ApprovedLocalBootstrapRegistry.Lease<IRetainedShellBootstrap>? = null
    ) {
        val bootstrapSource = approvedRoute?.identity
        var successor = false
        val proof = RetainedShellStartProof(scope, nonce, generation, expires) {
            mediaEpoch == null || mediaAuthority.current(mediaEpoch)
        }
        val ready = CountDownLatch(1)
        val owned = RetainedShellResources()
        var offered: IBinder? = null
        var callback: IRetainedShellOwner? = null
        @Volatile var failure: Exception? = null
        fun own(value: Closeable) = owned.own(value)
        fun close() { approvedRoute = null; owned.close() }
    }
    private class Active(val start: Start, val broker: IRetainedShellBroker, val death: IBinder.DeathRecipient, val since: Long) {
        val sequence = java.util.concurrent.atomic.AtomicLong()
    }
    private val lock = Any()
    private var generation = 0L
    private val capabilities = RetainedShellCapabilityLifecycle()
    private val children = CopyOnWriteArrayList<RetainedShellChild>()
    private var pending: Start? = null
    private var active: Active? = null
    private var updating: Active? = null
    private var application: Context? = null
    private var workerBusy = false
    private val backoff = RetainedShellBootstrapBackoff()
    private val mediaAuthority = RetainedShellMediaAuthority()
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "shell-broker-bootstrap").apply { isDaemon = true } }
    private val cleanup = RetainedShellCleanupQueue()
    private val retirementFence = RetainedShellRetirementFence<IBinder> { it.isBinderAlive }
    internal fun cleanup(key: Any, action: () -> Unit) = cleanup.enqueue(key, action)
    private val deadlines = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "shell-broker-deadline").apply { isDaemon = true } }
    private var installationIdentity: Pair<Triple<String, Long, Long>, RetainedShellBinding>? = null
    @Synchronized private fun installation(context: Context): RetainedShellBinding {
        val info = context.applicationInfo
        val apk = java.io.File(info.sourceDir)
        val key = Triple(info.sourceDir, apk.lastModified(), apk.length())
        installationIdentity?.takeIf { it.first == key && it.second.uid == info.uid }?.let { return it.second }
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        return RetainedShellBinding(RetainedShellApprovalPolicy.brokerPrincipal(context.packageName),
            RetainedShellProtocol.apk(info.sourceDir), pkg.lastUpdateTime, info.uid, RetainedSelfUpdateInstaller.hash(apk))
            .also { installationIdentity = key to it }
    }
    protected open fun scope(context: Context): RetainedShellBinding? { application=applicationContext(context);return try {
        mediaAuthority.scope(approved(context)) {
        installation(context)
        }
    } catch (_: Exception) { null } }
    private fun current(value: Active, scope: RetainedShellBinding?) = mediaAuthority.brokerCurrent(value.start.scope, scope, value.broker.asBinder().isBinderAlive)
    fun alive(context: Context): Boolean {
        val value = synchronized(lock) { active } ?: return false
        val bound = scope(context)
        if (synchronized(lock) { updating === value }) return false
        if (current(value, bound)) return true
        if (value.broker.asBinder().isBinderAlive) retireExact(value, 7) else died(context, value)
        return false
    }
    fun prepare(context: Context) { if(supported() && scope(context)!=null) ensure(context) }
    fun retryPreparation(context: Context) {
        val current = scope(context) ?: return
        synchronized(lock) { backoff.connected(current) }
    }
    fun prepareAsync(context: Context, onReady: (() -> Unit)? = null): Closeable = prepareAsync(context, onReady, null)
    private fun prepareAsync(context: Context, onReady: (() -> Unit)?, expectedScope: RetainedShellBinding?,
                             recoveryEpoch: Long? = null): Closeable {
        val observation = RetainedShellPreparationObservation(onReady)
        executePreparation {
            val c = applicationContext(context)
            if (onReady != null) observation.admit(scope(c))
            runCatching {
                if (expectedScope != null) {
                    fun admitted() = scope(c) == expectedScope && mediaAuthority.current(checkNotNull(recoveryEpoch)) &&
                        settings(c).let { it.connected && it.screen }
                    check(supported() && admitted()) { "permission" }
                    ensure(c, ::admitted)
                } else prepare(c)
                if (onReady != null) {
                    val live = alive(c)
                    observation.ready(scope(c), live)
                }
            }
        }
        return observation
    }
    private fun ensure(context: Context, admitted: () -> Boolean = { true }, operation: Int? = null): Active = ShellBootstrapReadiness.acquire(
        approved = { approved(context) },
        brokerAlive = { alive(context) },
        acquire = { ensureApproved(context, admitted, operation) })
    private fun ensureApproved(context: Context, callerAdmitted: () -> Boolean, operation: Int?): Active {
        val c = applicationContext(context)
        val bound = scope(c) ?: run { retire(); error("permission") }
        var joined: Start? = null
        return RetainedShellBootstrapJoin(::now, diagnostic = ::joinDiagnostic).await(admitted = {
            scope(c) == bound && callerAdmitted()
        }) { deadline ->
            val old = synchronized(lock) { active }
            if (old != null && !current(old, bound))
                retireExact(old, if (old.broker.asBinder().isBinderAlive) 7 else 6)
            val approvedRoute = route(c)
            synchronized(lock) {
                joined?.failure?.let { throw it }
                if (updating != null || retirementFence.isBusy()) return@synchronized null
                active?.takeIf { current(it, bound) }?.let { exact ->
                    if (operation == RetainedShellProtocol.GUARD && children.any {
                        it.ownerIdentity === exact.start && it.operation == RetainedShellProtocol.GUARD && it.retiring
                    }) return@synchronized null
                    if (joined != null && exact.start !== joined) error("permission")
                    return@synchronized exact
                }
                val preparing = pending
                if (preparing != null) {
                    check(preparing.scope == bound && (joined == null || joined === preparing)) { "permission" }
                    joined = preparing
                    return@synchronized null
                }
                if (joined != null) throw (joined!!.failure ?: IllegalStateException("unavailable"))
                if (workerBusy || cleanup.isBusy()) return@synchronized null
                backoff.requireStart(bound, now(), false, approvedRoute?.identity)
                val next = Start(bound, generation, expires = retainedShellStartExpiry(deadline, now()),
                    approvedRoute = approvedRoute)
                pending = next; joined = next; workerBusy = true
                worker.execute {
                    try { bootstrap(c, next) }
                    finally { synchronized(lock) { workerBusy = false } }
                }
                null
            }
        }
    }
    protected open fun bootstrap(context: Context, start: Start) {
        var stage = 3
        val deadline = deadlines.schedule({ fail(start, java.util.concurrent.TimeoutException("timeout")) },
            retainedShellRemaining(start.expires, SystemClock.elapsedRealtime()), TimeUnit.MILLISECONDS)
        try {
            check(valid(start, scope(context))) { "permission" }
            lifecycle(1)
            RetainedShellBootstrapRoute.start(helper = {
                check(settings(context).connected && valid(start, scope(context))) { "permission" }
                stage = 2
                local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(stage, 0)
                ApprovedLocalShellBootstrap.start(context, start.scope.apk, start.nonce, start.scope.uid, route = start.approvedRoute) {
                    settings(context).connected && helperStartAdmitted(start, scope(context))
                } || local.androidrelay.companion.clipboard.NativeClipboardBridge.startRetainedShell(context,
                    start.scope.apk, start.nonce, start.scope.uid) {
                    settings(context).connected && helperStartAdmitted(start, scope(context))
                }
            }, adb = {
                stage = 1
                local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(stage, 0)
                val connection = OnDeviceAdb.openGateway(context, 0x01000001, 1048576,
                    "host::features=shell_v2;\u0000".toByteArray(Charsets.UTF_8), brokerBootstrap = true) { value ->
                    start.own(value); if (!valid(start, scope(context))) { value.close(); error("cancelled") }
                }
                stage = 5
                local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(stage, 0)
                val output = StringBuilder()
                connection.readShell(RetainedShellProtocol.bootstrap(start.scope.apk, start.nonce, start.scope.uid), 5000) { bytes ->
                    check(output.length + bytes.size <= 4096) { "size" }
                    output.append(String(bytes, Charsets.US_ASCII))
                    output.contains("{\"shellBrokerReady\":true}")
                }
            })
            stage = 3
            check(start.ready.await(retainedShellRemaining(start.expires, SystemClock.elapsedRealtime()), TimeUnit.MILLISECONDS)) { "unavailable" }
            val bound = scope(context)
            check(synchronized(lock) { active?.let { it.start === start && current(it, bound) } == true }) { "permission" }
            local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(stage, 1)
        } catch (error: Exception) {
            local.androidrelay.companion.relay.RelayFailureDiagnostics.shellRecovery(stage, shellRecoveryReason(error))
            fail(start, error)
        }
        finally {
            deadline.cancel(false); start.close()
        }
    }
    private fun valid(start: Start, scope: RetainedShellBinding?): Boolean = synchronized(lock) {
        pending === start && start.proof.valid(scope, generation, now())
    }
    private fun helperStartAdmitted(start: Start, scope: RetainedShellBinding?): Boolean = synchronized(lock) {
        valid(start, scope) || active?.let { accepted ->
            start.proof.completionValid(scope, generation, accepted.start === start,
                accepted.broker.asBinder().isBinderAlive)
        } == true
    }
    fun attach(context: Context, nonce: String, apk: String, binder: IBinder): Bundle {
        val callback = attachOwner(context, nonce, apk, binder)
        val start = synchronized(lock) { checkNotNull(pending?.takeIf { it.callback === callback }) { "not_requested" } }
        return Bundle().apply {
            putInt("ownerUid", start.scope.uid); putString("apkSHA256", start.scope.apkSha256)
            putBinder("owner", callback.asBinder())
        }
    }
    protected fun attachOwner(context: Context, nonce: String, apk: String, binder: IBinder): IRetainedShellOwner {
        if (synchronized(lock) { pending == null }) restoreSuccessor(context,nonce,apk)
        val start = synchronized(lock) { checkNotNull(pending) { "not_requested" } }
        check(nonce == start.nonce && apk == start.scope.apk && valid(start, scope(context))) { "not_requested" }
        val renewal = RetainedShellOwnerRenewal(binder, current = {
            val bound = scope(context)
            synchronized(lock) {
                val exact = active
                exact != null && exact.start === start && exact.broker.asBinder() == binder && current(exact, bound)
            }
        }, asOwner = ::asOwner)
        val callback = ownerCallback(
            renew = { uid, broker, sequence -> renewal.renew(uid, broker, sequence) },
            ended = fun(uid: Int, broker: IBinder, reason: Int) {
                if (uid != 2000 || broker != binder || reason !in 1..8) return
                asOwner {
                    val recoveryEpoch = mediaAuthority.snapshot()
                    val exact = synchronized(lock) {
                        active?.takeIf { it.start === start && it.broker.asBinder() == broker }
                    }
                    val updateInProgress = synchronized(lock) { exact != null && updating === exact }
                    if (exact != null && retireExact(exact, 9)) {
                        endDiagnostic(reason)
                        if (!updateInProgress &&
                            reason !in setOf(RetainedShellEnd.EXPLICIT_REVOKE.code, RetainedShellEnd.SUCCESSOR.code) &&
                            mediaAuthority.current(recoveryEpoch) &&
                            scope(context) == start.scope && settings(context).let { it.connected && it.screen })
                            prepareAsync(context, null, start.scope, recoveryEpoch)
                    }
                    true
                }
            },
            ready = fun(uid: Int, broker: IBinder): Boolean {
                if (uid != 2000 || broker != binder) return false
                return asOwner {
                    val bound = scope(context)
                    if (!valid(start, bound)) return@asOwner false
                    val recipient = IBinder.DeathRecipient {
                        val exact = synchronized(lock) { active?.takeIf { it.start === start && it.broker.asBinder() == broker } }
                        exact?.let { died(context, it) }
                    }
                    broker.linkToDeath(recipient, 0)
                    val next = Active(start, brokerInterface(broker), recipient, now())
                    val accepted = synchronized(lock) {
                        if (!valid(start, bound) || start.offered != broker || !broker.isBinderAlive) false
                        else { active = next; pending = null; backoff.reset(); true }
                    }
                    if (!accepted) runCatching { broker.unlinkToDeath(recipient, 0) }
                    else {
                        attached(context, start.successor); start.ready.countDown(); changed()
                    }
                    accepted
                }
            }
        )
        val publishRetainedShellBinding = scope(context)
        synchronized(lock) {
            check(valid(start, publishRetainedShellBinding) && start.offered == null &&
                start.proof.offer(2000, nonce, apk, publishRetainedShellBinding, generation, now())) { "not_requested" }
            start.offered = binder; start.callback = callback
        }
        return callback
    }
    protected fun fail(start: Start, error: Exception) {
        val failed = synchronized(lock) {
            if (pending !== start) false else {
                start.offered?.let(retirementFence::retire)
                pending = null; start.failure = error
                if (error.message in setOf("cancelled", "permission")) backoff.reset()
                else backoff.failed(start.scope, error, now(), start.bootstrapSource)
                true
            }
        }
        if (failed) {
            start.ready.countDown()
            cleanup.enqueue(start) {
                start.close()
                start.offered?.let { runCatching { IRetainedShellBroker.Stub.asInterface(it).destroy(start.nonce) } }
            }
        }
    }
    private fun died(context: Context, exact: Active) {
        val replaced = synchronized(lock) { updating === exact }
        if (retireExact(exact, 6) && !replaced && settings(context).let { it.connected && it.screen })
            lost(applicationContext(context), now() - exact.since < 60_000)
    }
    private fun retireExact(exact: Active, reason: Int): Boolean {
        val retired = synchronized(lock) { if (active !== exact) false else {
            retirementFence.retire(exact.broker.asBinder())
            active = null; generation++; true
        } }
        if (retired) {
            children.filter { it.ownerIdentity === exact.start }.forEach { it.close() }
            cleanup.enqueue(exact.start) {
                runCatching { exact.broker.destroy(exact.start.nonce) }
            }
            lifecycle(3)
            recoveryDiagnostic(4, reason)
            changed()
        }
        return retired
    }
    fun retireChildren() {
        val (closing, waiting) = synchronized(lock) {
            mediaAuthority.suspend()
            capabilities.suspendMedia()
            children.filter { !capabilities.isClipboard(it.operation) } to pending?.takeIf { it.mediaEpoch != null }
        }
        waiting?.let { fail(it, java.util.concurrent.CancellationException("cancelled")) }
        closing.forEach { it.close() }
    }
    fun retireClipboard() {
        val closing = synchronized(lock) { capabilities.suspendClipboard(); children.filter { capabilities.isClipboard(it.operation) } }
        closing.forEach { it.close() }
    }
    fun pairingsChanged(context: Context, primaryChanged: Boolean) {
        if (primaryChanged) retireClipboard()
        if (!approved(context)) retire() else alive(context)
    }
    fun retire() {
        application?.let(RetainedUpdateHandoffStore::clear)
        val values = synchronized(lock) {
            generation++; capabilities.retireAll(); mediaAuthority.suspend()
            active?.broker?.asBinder()?.let(retirementFence::retire)
            pending?.offered?.let(retirementFence::retire)
            Triple(active, pending, children.toTypedArray().toList()).also { active = null; pending = null; updating=null;backoff.reset() }
        }
        values.third.forEach { it.close() }
        values.second?.let {
            it.failure = IllegalStateException("permission"); it.ready.countDown()
            cleanup.enqueue(it) {
                it.close()
                val start = it
                start.offered?.let { offered -> runCatching { IRetainedShellBroker.Stub.asInterface(offered).destroy(start.nonce) } }
            }
        }
        values.first?.let {
            cleanup.enqueue(it.start) {
                runCatching { it.broker.destroy(it.start.nonce) }
            }
        }
        if (values.first != null || values.second != null) lifecycle(3)
    }
    fun restoreGuardDoubleTap(context: Context, session: String): Boolean {
        require(java.util.UUID.fromString(session).toString() == session) { "invalid_session" }
        val bound = scope(context) ?: return false
        val broker = synchronized(lock) {
            active?.takeIf { current(it, bound) && updating !== it && !retirementFence.isBusy() }
        } ?: return false
        return asOwner { broker.broker.restoreGuardDoubleTap(broker.start.nonce, session) }
    }
    fun accessibilitySettingsWriter(context: Context): (String, String) -> Boolean {
        check(supported() && approved(context)) { "phone_permission" }
        val broker = ensure(context)
        return { before, after ->
            check(approved(context)) { "phone_permission" }
            asOwner { broker.broker.writeAccessibilityServices(broker.start.nonce, before, after) }
        }
    }
    fun phoneActivity(context: Context, admitted: () -> Boolean, callerApproval: () -> Boolean): org.json.JSONObject {
        val operation = RetainedShellProtocol.GUARD
        val epoch = capabilities.snapshot(operation)
        val bound = scope(context) ?: error("permission")
        fun allowed(): Boolean {
            val settings = settings(context)
            return capabilities.admitted(operation, epoch, callerApproval(), settings.connected, settings.screen,
                settings.clipboard, scope(context) == bound && admitted())
        }
        check(allowed()) { "permission" }
        val broker = synchronized(lock) {
            active?.takeIf { current(it, bound) && updating !== it && !retirementFence.isBusy() }
        } ?: error("unavailable")
        val output = broker.broker.phoneActivity(broker.start.nonce, epoch)
        val currentScope = scope(context)
        check(allowed() && synchronized(lock) {
            capabilities.current(operation, epoch) && active === broker && current(broker, currentScope) && updating !== broker
        }) { "permission" }
        check(output.length <= 1024) { "size" }
        return org.json.JSONObject(output)
    }
    fun open(context: Context, operation: Int, config: ByteArray, admitted: () -> Boolean,
             owner: (Closeable) -> Unit, existingOwner: Any? = null,
             callerApproval: (() -> Boolean)? = null): RetainedShellChild {
        RetainedShellProtocol.validate(operation, config)
        val epoch = capabilities.snapshot(operation)
        val admittedScope = scope(context) ?: error("permission")
        fun allowed(): Boolean {
            val settings=settings(context)
            return capabilities.admitted(operation,epoch,(callerApproval?.invoke() ?: childApproved(context)),settings.connected,
                settings.screen,settings.clipboard,scope(context) == admittedScope && admitted())
        }
        check(allowed()) { "permission" }
        val broker = if (existingOwner == null) ensure(context, ::allowed, operation) else {
            val bound = scope(context)
            synchronized(lock) { active?.takeIf { it.start === existingOwner && current(it,bound) && updating !== it } }
                ?: error("unavailable")
        }
        check(allowed() && synchronized(lock) { capabilities.current(operation, epoch) && active === broker }) { "permission" }
        lateinit var child: RetainedShellChild
        child = RetainedShellChild(broker.broker, broker.start.nonce, broker.sequence.incrementAndGet().toString(), broker.start, operation) { children.remove(child) }
        synchronized(lock) {
            check(capabilities.current(operation, epoch) && active === broker && !retirementFence.isBusy()) { "permission" }
            children.add(child)
        }
        try {
            owner(child)
            check(allowed() && synchronized(lock) { capabilities.current(operation, epoch) && active === broker }) { "permission" }
            openChild(child, operation, config)
            if (!allowed() || !alive(context) || synchronized(lock) { !capabilities.current(operation, epoch) || active !== broker }) {
                child.close(); error("permission")
            }
            return child
        } catch (error: Exception) { child.close(); throw error }
    }
    private var clipboardRecovery: java.util.concurrent.FutureTask<Boolean>? = null
    fun recoverClipboard(context: Context): Boolean {
        val completion = synchronized(lock) {
            clipboardRecovery ?: java.util.concurrent.FutureTask { recoverClipboardNow(context) }.also { clipboardRecovery = it }
        }
        completion.run()
        return try { completion.get() }
        finally { synchronized(lock) { if (clipboardRecovery === completion && completion.isDone) clipboardRecovery = null } }
    }
    private fun recoverClipboardNow(context: Context): Boolean {
        val bound=scope(context)
        val expected=synchronized(lock) { active?.takeIf { current(it,bound) && updating !== it } } ?: return false
        val app = context.applicationContext
        if (!ProductSettings(app).allows("clipboard")) return true
        if (local.androidrelay.companion.clipboard.NativeClipboardBridge.locallyOwned) return true
        var start: local.androidrelay.companion.clipboard.NativeClipboardBridge.LocalStart? = null
        var child: RetainedShellChild? = null
        try {
            check(ProductSettings(app).allows("clipboard") && alive(app)) { "permission" }
            start = local.androidrelay.companion.clipboard.NativeClipboardBridge.beginLocalStart()
            val exact = start
            child = open(app, RetainedShellProtocol.CLIPBOARD, exact.nonce.toByteArray(Charsets.US_ASCII),
                { ProductSettings(app).allows("clipboard") && local.androidrelay.companion.clipboard.NativeClipboardBridge.currentLocalStart(exact) }, {}, existingOwner=expected.start)
            check(exact.await() && local.androidrelay.companion.clipboard.NativeClipboardBridge.locallyOwned && ProductSettings(app).allows("clipboard")) { "unavailable" }
            return true
        } catch (_: Exception) {
            child?.close()
            if (ProductSettings(app).allows("clipboard") && start?.let(local.androidrelay.companion.clipboard.NativeClipboardBridge::currentLocalStart) == true) local.androidrelay.companion.clipboard.BackgroundClipboard.health.failed(local.androidrelay.companion.clipboard.ClipboardCaptureHealth.State.CAPTURE_FAILED)
            local.androidrelay.companion.product.ProductSignals.changed()
            return false
        } finally {
            start?.let(local.androidrelay.companion.clipboard.NativeClipboardBridge::endLocalStart)
        }
    }
    private fun restoreSuccessor(context: Context, nonce: String, apk: String) {
        val receipt=RetainedUpdateHandoffStore.read(context) ?: error("not_requested")
        try {
            val bound=scope(context) ?: error("permission")
            val identity=RetainedSelfUpdateInstaller.identity(context.packageManager.getPackageInfo(context.packageName,android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES))
            check(receipt.profile.successorNonce==nonce && receipt.profile.principal==bound.principal && bound.apk==apk &&
                bound.uid==receipt.uid && receipt.profile.grantGeneration==RetainedUpdateHandoffStore.generation(context)) { "authentication" }
            RetainedSelfUpdateContract.verifySuccessor(identity,receipt.uid,receipt.signers,receipt.profile)
            check(RetainedSelfUpdateInstaller.hash(java.io.File(apk))==receipt.profile.hash) { "corrupt" }
            synchronized(lock) {
                check(active==null && pending==null && updating==null && !workerBusy && !retirementFence.isBusy()) { "busy" }
                val start=Start(bound,generation,minOf(SystemClock.elapsedRealtime()+8000,receipt.profile.expires),nonce)
                start.successor=true
                pending=start
                deadlines.schedule({
                    fail(start,java.util.concurrent.TimeoutException("timeout"))
                    if (synchronized(lock) { active?.start !== start }) {
                        RetainedUpdateHandoffStore.clear(context)
                        OnDeviceAdb.recover(context,freshEvent=true)
                    }
                },retainedShellRemaining(start.expires,SystemClock.elapsedRealtime()),TimeUnit.MILLISECONDS)
            }
        } catch(error:Exception) { RetainedUpdateHandoffStore.clear(context);throw error }
    }
    fun installSelfUpdate(context: Context, command: local.androidrelay.companion.protocolv2.V2GatewayOperation,
        file: java.io.File, admitted: () -> Boolean): String {
        val bound=scope(context) ?: error("permission")
        val broker=synchronized(lock) { check(updating==null) { "busy" };active?.takeIf { current(it,bound) } } ?: throw RetainedShellBrokerOwner.NoLiveUpdateBroker()
        check(admitted()) { "permission" }
        val identity=RetainedSelfUpdateInstaller.identity(context.packageManager.getPackageInfo(context.packageName,android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES))
        val profile=RetainedSelfUpdateProfile((command.parameters["versionCode"] as Number).toLong(),file.length(),command.parameters["sha256"] as String,
            ByteArray(32).also(java.security.SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) },
            bound.principal,RetainedUpdateHandoffStore.generation(context),SystemClock.elapsedRealtime()+RetainedSelfUpdateProfile.BUDGET_MS)
        check(profile.version>identity.version) { "invalid" }
        synchronized(lock) { check(active===broker && updating==null && current(broker,bound)) { "permission" };updating=broker }
        var submitted=false
        try {
            RetainedUpdateHandoffStore.save(context,RetainedUpdateHandoffStore.Receipt(profile,bound.uid,identity.signers))
            check(admitted() && current(broker,scope(context))) { "permission" }
            val fd=ParcelFileDescriptor.open(file,ParcelFileDescriptor.MODE_READ_ONLY)
            val result=fd.use {
                submitted=true
                broker.broker.installSelfUpdate(broker.start.nonce,broker.sequence.incrementAndGet().toString(),profile.encode(),it)
            }
            val code=result.getString("code") ?: "unavailable"
            if(!result.getBoolean("ok")) { RetainedUpdateHandoffStore.clear(context);return code }
            return "success"
        } catch(error:Exception) {
            if(!submitted) RetainedUpdateHandoffStore.clear(context)
            throw error
        } finally { synchronized(lock) { if(updating===broker) updating=null } }
    }
    protected open fun lifecycle(code: Int) {
        local.androidrelay.companion.relay.RelayFailureDiagnostics.shellBroker(code)
        android.util.Log.i("RelayShellBroker", "lifecycle=$code")
    }
}

internal class RetainedShellChild(private val broker: IRetainedShellBroker, private val nonce: String,
    private val id: String, val ownerIdentity: Any, val operation: Int, private val ended: () -> Unit) : Closeable {
    private val closed = AtomicBoolean()
    val retiring get() = closed.get()
    private var lifetime: ParcelFileDescriptor? = null
    private var output: ParcelFileDescriptor.AutoCloseInputStream? = null
    fun open(operation: Int, config: ByteArray) {
        check(!closed.get()) { "cancelled" }
        val reply = broker.openChild(nonce, id, operation, config)
        val input = reply.getParcelable<ParcelFileDescriptor>("lifetime")
        val read = reply.getParcelable<ParcelFileDescriptor>("output")
        if (input == null || read == null) { input?.close(); read?.close(); error("invalid") }
        synchronized(this) {
            if (closed.get() || reply.getString("childID") != id) { input.close(); read.close(); error("cancelled") }
            lifetime = input; output = ParcelFileDescriptor.AutoCloseInputStream(read)
        }
        broker.acknowledgeChild(nonce, id)
        if (closed.get()) error("cancelled")
    }
    fun read(handler: (ByteArray) -> Boolean) {
        val stream = synchronized(this) { checkNotNull(output) { "closed" } }
        val bytes = ByteArray(8192)
        while (!closed.get()) {
            val n = stream.read(bytes); if (n < 0) return
            if (n > 0 && handler(bytes.copyOf(n))) return
        }
    }
    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        val owned = synchronized(this) { (lifetime to output).also { lifetime = null; output = null } }
        RetainedShellBrokerOwner.cleanup(this) {
            try {
                runCatching { owned.first?.close() }; runCatching { owned.second?.close() }
                runCatching { broker.closeChild(nonce, id) }
            } finally { ended() }
        }
    }
}
