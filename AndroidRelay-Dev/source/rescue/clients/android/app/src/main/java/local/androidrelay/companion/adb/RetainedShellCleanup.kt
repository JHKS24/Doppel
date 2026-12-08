package local.androidrelay.companion.adb

import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal class RetainedShellCleanupQueue(private val execute: ((() -> Unit) -> Unit) = defaultExecutor()) {
    companion object {
        private fun defaultExecutor(): ((() -> Unit) -> Unit) {
            val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "shell-owner-cleanup").apply { isDaemon = true } }
            return { task -> worker.execute(task) }
        }
    }
    private val pending = linkedMapOf<Any, () -> Unit>()
    private var running = false
    private var activeKey: Any? = null
    @Synchronized fun isBusy() = running
    fun enqueue(key: Any, action: () -> Unit) {
        val start = synchronized(this) {
            if (activeKey == key || pending.containsKey(key)) return
            pending[key] = action
            if (running) false else { running = true; true }
        }
        if (start) execute { drain() }
    }
    private fun drain() {
        while (true) {
            val action = synchronized(this) {
                if (pending.isEmpty()) { running = false; return }
                val first = pending.entries.first()
                activeKey = first.key; pending.remove(first.key); first.value
            }
            try { runCatching { action() } }
            finally { synchronized(this) { activeKey = null } }
        }
    }
}

internal object RetainedShellProcessCleanup {
    fun finish(process: Process): Boolean = finish(
        wait = { millis -> process.waitFor(millis, TimeUnit.MILLISECONDS) },
        terminate = { process.destroy() }, force = { process.destroyForcibly() })
    fun finish(wait: (Long) -> Boolean, terminate: () -> Unit, force: () -> Unit): Boolean {
        try {
            if (wait(750)) return true
            terminate()
            if (wait(250)) return true
            force()
            return wait(500)
        } catch (interrupted: InterruptedException) {
            terminate(); force(); Thread.currentThread().interrupt()
            return false
        }
    }
    fun awaitDeath(process: Process) {
        var interrupted = false
        while (true) {
            try { process.waitFor(); break }
            catch (_: InterruptedException) { interrupted = true }
        }
        check(!process.isAlive) { "process_alive" }
        if (interrupted) Thread.currentThread().interrupt()
    }
}

internal object RetainedShellProcessCleanupExecutor {
    fun finish(process: Process, confirmed: () -> Unit) {
        runCatching { process.outputStream.close() }
        executor.execute {
            if (!runCatching { RetainedShellProcessCleanup.finish(process) }.getOrDefault(false)) RetainedShellProcessCleanup.awaitDeath(process)
            check(!process.isAlive) { "process_alive" }
            confirmed()
        }
    }
    val executor = java.util.concurrent.Executors.newCachedThreadPool { task ->
        Thread(task, "shell-child-cleanup").apply { isDaemon = true }
    }
}
