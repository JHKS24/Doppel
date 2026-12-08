package local.androidrelay.companion.adb

import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.ParcelFileDescriptor
import java.io.Closeable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicBoolean

internal class RetainedShellService(private val apk: String, private val nonce: String, private val ownerUid: Int,
    private val spawn: (String, Int) -> Process = { path, operation ->
        ProcessBuilder(RetainedShellProtocol.argv(path, operation)).apply {
            environment()["CLASSPATH"] = path; redirectErrorStream(true)
        }.start()
    }) : IRetainedShellBroker.Stub() {
    private val owner = RetainedShellOwnerGate(ownerUid, nonce)
    private val registry = RetainedShellChildren(ownerUid, nonce)
    private var callback: IBinder? = null
    private val finished = CountDownLatch(1)
    private val stopped = AtomicBoolean()
    private val powerActivity = local.androidrelay.companion.bridge.PowerActivityReader()
    private val activityDeadline = java.util.concurrent.Executors.newSingleThreadScheduledExecutor { task ->
        Thread(task, "shell-activity-deadline").apply { isDaemon = true }
    }
    private val successorPermit = RetainedSuccessorPermit(android.os.SystemClock::elapsedRealtime)
    private var updateTicket: RetainedShellChildren.Ticket? = null
    @Volatile private var successorOnly = false
    private var retirementStarted = false
    private val retiredChildren = java.util.concurrent.CompletableFuture<List<RetainedShellChildren.Ticket>>()
    private val successorDeadline = java.util.concurrent.Executors.newSingleThreadScheduledExecutor { task ->
        Thread(task,"shell-successor-deadline").apply { isDaemon=true }
    }
    private val death = IBinder.DeathRecipient { ownerDied() }
    private fun fenceSuccessor(ticket: RetainedShellChildren.Ticket) {
        val first=synchronized(this) {
            check(!stopped.get() && updateTicket===ticket) { "closed" }
            if(successorOnly) false else {
                check(successorPermit.ownerDied()) { "expired" }
                successorOnly=true;owner.close();true
            }
        }
        if(first) successorDeadline.schedule({ shutdown() },retainedShellRemaining(successorPermit.expires(),android.os.SystemClock.elapsedRealtime()),java.util.concurrent.TimeUnit.MILLISECONDS)
    }
    private fun retireChildren(ticket: RetainedShellChildren.Ticket): List<RetainedShellChildren.Ticket> {
        val first=synchronized(this) { if(retirementStarted) false else { retirementStarted=true;true } }
        if(first) try { retiredChildren.complete(registry.retireAndCollect(ticket)) }
            catch(error:Exception) { retiredChildren.completeExceptionally(error);throw error }
        return retiredChildren.get(retainedShellRemaining(successorPermit.expires(),android.os.SystemClock.elapsedRealtime()).coerceAtLeast(1),java.util.concurrent.TimeUnit.MILLISECONDS)
    }
    private fun ownerDied() {
        val ticket=synchronized(this) { if(successorOnly) return;updateTicket }
        if(ticket==null || !successorPermit.live()) { shutdown(RetainedShellEnd.OWNER_DIED);return }
        try { fenceSuccessor(ticket) } catch(_:Exception) { shutdown();return }
        Thread({ runCatching { retireChildren(ticket) }.onFailure { shutdown() } },"shell-successor-retirement")
            .apply { isDaemon=true;start() }
    }
    fun claim(ownerUid: Int, callback: IBinder) {
        callback.linkToDeath(death, 0)
        try {
            synchronized(this) {
                check(!stopped.get() && callback.isBinderAlive) { "closed" }
                owner.claim(ownerUid)
                this.callback = callback
            }
            check(callback.isBinderAlive && !stopped.get()) { "closed" }
        } catch (error: Exception) {
            runCatching { callback.unlinkToDeath(death, 0) }
            throw error
        }
    }
    fun await() = finished.await()
    fun awaitShutdown() {
        var interrupted = false
        while (true) {
            try { finished.await(); break } catch (_: InterruptedException) { interrupted = true }
        }
        if (interrupted) Thread.currentThread().interrupt()
    }
    override fun phoneActivity(ownerNonce: String, mediaEpoch: Long): String {
        fun admitted() = synchronized(this) {
            owner.authorize(Binder.getCallingUid(), ownerNonce)
            owner.requireReady()
            check(!stopped.get() && !successorOnly && updateTicket == null) { "closed" }
        }
        admitted()
        val identity = Binder.clearCallingIdentity()
        val result = try { powerActivity.read(activityDeadline, mediaEpoch).toString() }
            finally { Binder.restoreCallingIdentity(identity) }
        admitted()
        return result
    }
    override fun restoreGuardDoubleTap(ownerNonce: String, session: String): Boolean {
        synchronized(this) {
            owner.authorize(Binder.getCallingUid(), ownerNonce)
            owner.requireReady()
            check(!stopped.get() && !successorOnly && updateTicket == null) { "closed" }
        }
        val identity = Binder.clearCallingIdentity()
        return try {
            local.androidrelay.companion.guard.shell.GuardDoubleTapSettings.restoreAfterDeath(session)
            true
        } catch (_: Exception) { false }
        finally { Binder.restoreCallingIdentity(identity) }
    }
    override fun writeAccessibilityServices(ownerNonce: String, before: String, after: String): Boolean {
        synchronized(this) {
            owner.authorize(Binder.getCallingUid(), ownerNonce)
            owner.requireReady()
            check(!stopped.get() && !successorOnly && updateTicket == null) { "closed" }
        }
        val identity = Binder.clearCallingIdentity()
        return try { RetainedAccessibilitySettings.write(ownerUid, before, after) }
        finally { Binder.restoreCallingIdentity(identity) }
    }
    override fun openChild(ownerNonce: String, childID: String, operation: Int, config: ByteArray): Bundle {
        val children = registry
        val ticket = synchronized(this) {
            check(!stopped.get() && !successorOnly && updateTicket == null) { "closed" }
            owner.requireReady()
            children.reserve(Binder.getCallingUid(), ownerNonce, childID)
        }
        var lease: Child? = null
        var spawned: Process? = null
        try {
            RetainedShellProtocol.validate(operation, config)
            check(children.current(ticket)) { "closed" }
            val process = spawn(apk, operation).also { spawned = it }
            lease = Child(process, operation)
            lease.onEnd = { children.failed(ticket) }
            check(children.publish(ticket, lease)) { "closed" }
            process.outputStream.write(config); process.outputStream.flush()
            check(children.current(ticket)) { "closed" }
            val child = checkNotNull(lease)
            child.onEnd = { children.failed(ticket) }
            child.awaitClaim()
            return Bundle().apply {
                putString("childID", childID)
                putParcelable("lifetime", child.takeLifetime())
                putParcelable("output", child.takeOutput())
            }
        } catch (error: Exception) {
            val child = lease
            if (child != null) child.close()
            else spawned?.let { process -> Child.cleanupProcess(process) { children.failed(ticket) } }
                ?: children.failed(ticket)
            throw error
        }
    }
    override fun installSelfUpdate(ownerNonce: String, childID: String, profile: ByteArray, artifact: ParcelFileDescriptor): Bundle {
        val value = try {
            synchronized(this) { owner.authorize(Binder.getCallingUid(),ownerNonce);owner.requireReady();check(!stopped.get() && !successorOnly) { "closed" } }
            RetainedSelfUpdateProfile.decode(profile,android.os.SystemClock.elapsedRealtime())
        } catch(error:Exception) { artifact.close();throw error }
        val ticket = try { synchronized(this) {
            check(!stopped.get() && !successorOnly && updateTicket == null) { "busy" }
            owner.requireReady()
            registry.reserve(Binder.getCallingUid(),ownerNonce,childID).also { updateTicket=it }
        } } catch(error:Exception) { artifact.close();throw error }
        val owned=RetainedShellResources();owned.own(artifact)
        val cancelled=AtomicBoolean()
        registry.publish(ticket,Closeable { cancelled.set(true);owned.close() })
        val timer=successorDeadline.schedule({ cancelled.set(true);owned.close();shutdown() },
            retainedShellRemaining(value.expires,android.os.SystemClock.elapsedRealtime()),java.util.concurrent.TimeUnit.MILLISECONDS)
        var committed=false
        try {
            val code=RetainedSelfUpdateInstaller.run(apk,ownerUid,value,artifact,owned::own,
                live={ !cancelled.get() && !stopped.get() && android.os.SystemClock.elapsedRealtime()<value.expires },
                committing={ successorPermit.arm(value);committed=true },
                successor={ next ->
                    fenceSuccessor(ticket)
                    val retiring=retireChildren(ticket)
                    retiring.forEach { check(it.awaitCompletion(retainedShellRemaining(successorPermit.expires(),android.os.SystemClock.elapsedRealtime()))) { "timeout" } }
                    val handoff=successorPermit.consumeSuccessor()
                    launchSuccessor(next.apk,handoff.successorNonce,ownerUid,
                        minOf(successorPermit.expires(),android.os.SystemClock.elapsedRealtime()+8000))
                })
            return Bundle().apply { putBoolean("ok",code=="success");putString("code",code) }
        } catch(error:Exception) {
            val code=when(error.message) { "authentication","permission","invalid","corrupt","size","space","expired","timeout" -> error.message else -> "unavailable" }
            return Bundle().apply { putBoolean("ok",false);putString("code",code) }
        } finally {
            timer.cancel(false);owned.close();registry.failed(ticket)
            synchronized(this) { updateTicket=null }
            if(committed || successorOnly) shutdown()
        }
    }
    private fun launchSuccessor(nextAPK: String, nextNonce: String, uid: Int, expires: Long) {
        RetainedShellProtocol.apk(nextAPK);RetainedShellProtocol.nonce(nextNonce)
        val next=
        ProcessBuilder("/system/bin/app_process","/",
            "local.androidrelay.companion.adb.RetainedShellMain",nextAPK,nextNonce,uid.toString()).apply {
                environment()["CLASSPATH"]=nextAPK;redirectErrorStream(true)
            }.start()
        val complete=java.util.concurrent.CompletableFuture<Boolean>()
        Thread({
            try {
                val response=StringBuilder();val buffer=ByteArray(1024)
                while(true) {
                    val n=next.inputStream.read(buffer);if(n<0) break
                    check(response.length+n<=4096) { "size" };response.append(String(buffer,0,n,Charsets.US_ASCII))
                    if(response.contains("{\"shellBrokerReady\":true}")) { complete.complete(true);return@Thread }
                };complete.complete(false)
            } catch(error:Exception) { complete.completeExceptionally(error) }
        },"shell-successor-ready").apply { isDaemon=true;start() }
        try {
            check(complete.get(retainedShellRemaining(expires,android.os.SystemClock.elapsedRealtime()).coerceAtLeast(1),java.util.concurrent.TimeUnit.MILLISECONDS)) { "unavailable" }
        } catch(error:Exception) { RetainedShellProcessCleanupExecutor.finish(next) {};throw error }
        finally { runCatching { next.outputStream.close() };runCatching { next.inputStream.close() } }
    }
    override fun acknowledgeChild(ownerNonce: String, childID: String) {
        val child = registry.lookup(Binder.getCallingUid(), ownerNonce, childID) as? Child ?: error("closed")
        child.claimTransfer()
    }
    override fun closeChild(ownerNonce: String, childID: String) {
        registry.close(Binder.getCallingUid(), ownerNonce, childID)
    }
    override fun destroy(ownerNonce: String) {
        owner.authorize(Binder.getCallingUid(), ownerNonce)
        shutdown(RetainedShellEnd.EXPLICIT_REVOKE)
    }
    fun shutdown(reason: RetainedShellEnd = RetainedShellEnd.NORMAL) {
        val children = synchronized(this) {
            if (!stopped.compareAndSet(false, true)) return
            successorPermit.revoke();owner.close()
            registry
        }
        val retiring = (children.retireAndCollect() + children.pendingCompletion()).distinct()
        val oldCallback = synchronized(this) { callback.also { callback = null } }
        activityDeadline.shutdownNow()
        android.util.Log.i("RelayShellBroker", "end=${reason.code}")
        oldCallback?.let { runCatching { IRetainedShellOwner.Stub.asInterface(it).ended(asBinder(), reason.code) } }
        oldCallback?.let { runCatching { it.unlinkToDeath(death, 0) } }
        Thread({
            retiring.forEach { it.awaitCompletion() }
            finished.countDown()
        }, "shell-broker-shutdown").apply { isDaemon = true; start() }
    }
    private class Child(private val process: Process, private val operation: Int) : Closeable {
        private val closed = AtomicBoolean()
        private val lifetime = ParcelFileDescriptor.createPipe()
        private val output = try { ParcelFileDescriptor.createPipe() } catch (error: Exception) {
            lifetime.forEach { runCatching { it.close() } }; throw error
        }
        private val ownerInput = ParcelFileDescriptor.AutoCloseInputStream(lifetime[0])
        private val stdout = ParcelFileDescriptor.AutoCloseOutputStream(output[1])
        var onEnd: () -> Unit = {}
        private val claimed = AtomicBoolean()
        private var deadline: java.util.concurrent.ScheduledFuture<*>? = null
        fun takeLifetime(): ParcelFileDescriptor = lifetime[1]
        fun takeOutput(): ParcelFileDescriptor = output[0]
        fun awaitClaim() { deadline = deadlines.schedule({ close() }, 6, java.util.concurrent.TimeUnit.SECONDS) }
        fun claimTransfer() {
            check(!closed.get() && claimed.compareAndSet(false, true)) { "closed" }
            lifetime[1].close(); output[0].close(); deadline?.cancel(false)
            start()
        }
        private fun start() {
            Thread({
                try { while (ownerInput.read() != -1) {  } }
                catch (_: Exception) { } finally { close() }
            }, "shell-child-owner").apply { isDaemon = true; start() }
            Thread({
                try {
                    val bytes = ByteArray(8192)
                    while (!closed.get()) {
                        val n = process.inputStream.read(bytes)
                        if (n < 0) {
                            if (operation == RetainedShellProtocol.WAKE) {
                                val ok = process.waitFor() == 0
                                stdout.write("{\"ok\":$ok}".toByteArray(Charsets.US_ASCII)); stdout.flush()
                            }
                            break
                        }
                        if (n > 0) RetainedShellProcessIO.childOutput(operation, stdout, bytes, n)
                    }
                } catch (_: Exception) { } finally { close() }
            }, "shell-child-output").apply { isDaemon = true; start() }
        }
        override fun close() {
            if (!closed.compareAndSet(false, true)) return
            deadline?.cancel(false)
            runCatching { process.outputStream.close() }
            runCatching { ownerInput.close() }; runCatching { stdout.close() }
            lifetime.forEach { runCatching { it.close() } }; output.forEach { runCatching { it.close() } }
            cleanupProcess(process) { onEnd() }
        }
        companion object {
            fun cleanupProcess(process: Process, confirmed: () -> Unit) {
                RetainedShellProcessCleanupExecutor.finish(process, confirmed)
            }
            private val deadlines = java.util.concurrent.Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "shell-child-deadlines").apply { isDaemon = true }
            }
        }
    }
}
