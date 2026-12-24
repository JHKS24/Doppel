package local.androidrelay.companion.adb

import local.androidrelay.companion.RelayIdentity

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean

internal class RetainedShellHelperBootstrap(
    private val installed: () -> Installed,
    private val classpath: () -> String?,
    private val spawn: (List<String>, String) -> Process = { argv, apk ->
        ProcessBuilder(argv).apply { environment()["CLASSPATH"] = apk; redirectErrorStream(true) }.start()
    }
) {
    data class Installed(val packageName: String, val uid: Int, val apk: String)
    private val starting = AtomicBoolean()
    fun available(caller: Int, registered: Int?, requested: Int, apk: String): Boolean {
        validateOwner(caller, registered, requested, apk, installed(), classpath())
        return true
    }
    fun start(caller: Int, registered: Int?, requested: Int, apk: String, nonce: String): Boolean {
        validate(caller, registered, requested, apk, nonce, installed(), classpath())
        check(starting.compareAndSet(false, true)) { "busy" }
        var process: Process? = null
        var accepted = false
        var deadline: java.util.concurrent.ScheduledFuture<*>? = null
        val expired = AtomicBoolean()
        try {
            val child = spawn(argv(apk, nonce, requested), apk).also { process = it }
            child.outputStream.close()
            deadline = deadlines.schedule({
                synchronized(expired) {
                    if (!accepted) { expired.set(true); child.destroyForcibly() }
                }
            }, STARTUP_MS, TimeUnit.MILLISECONDS)
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(512)
            while (true) {
                val count = child.inputStream.read(buffer)
                if (expired.get()) throw TimeoutException("timeout")
                if (count < 0) throw IOException("helper_start_failed")
                check(output.size() + count <= MAX_OUTPUT) { "size" }
                output.write(buffer, 0, count)
                if (output.toString("US-ASCII").contains(READY)) break
            }
            validate(caller, registered, requested, apk, nonce, installed(), classpath())
            synchronized(expired) {
                check(!expired.get()) { "timeout" }
                accepted = true
                deadline.cancel(false)
            }
            return true
        } catch (error: Exception) {
            if (expired.get()) throw TimeoutException("timeout")
            throw error
        } finally {
            deadline?.cancel(false)
            process?.let { child ->
                if (!accepted) RetainedShellProcessCleanupExecutor.finish(child) { }
                runCatching { child.inputStream.close() }
                runCatching { child.errorStream.close() }
            }
            starting.set(false)
        }
    }
    companion object {
        const val PACKAGE = RelayIdentity.packageName
        const val STARTUP_MS = 5000L
        const val MAX_OUTPUT = 4096
        private const val READY = "{\"shellBrokerReady\":true}"
        private val deadlines = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "clipboard-broker-start-deadline").apply { isDaemon = true }
        }
        fun validate(caller: Int, registered: Int?, requested: Int, apk: String, nonce: String,
                     installed: Installed, classpath: String?) {
            RetainedShellProtocol.nonce(nonce)
            validateOwner(caller, registered, requested, apk, installed, classpath)
        }
        private fun validateOwner(caller: Int, registered: Int?, requested: Int, apk: String,
                                  installed: Installed, classpath: String?) {
            check(caller >= 10000 && caller == registered && caller == requested) { "owner_only" }
            RetainedShellProtocol.apk(apk)
            check(installed.packageName == PACKAGE && installed.uid == caller && installed.apk == apk && classpath == apk) { "apk_owner_only" }
        }
        fun argv(apk: String, nonce: String, owner: Int): List<String> {
            RetainedShellProtocol.apk(apk); RetainedShellProtocol.nonce(nonce); require(owner >= 10000)
            return listOf("/system/bin/app_process", "/", "local.androidrelay.companion.adb.RetainedShellMain", apk, nonce, owner.toString())
        }
    }
}

internal object RetainedShellBootstrapRoute {
    fun start(helper: () -> Boolean, adb: () -> Unit) { if (!helper()) adb() }
}

internal fun shellRecoveryReason(error: Exception): Int = when {
    error is TimeoutException || error is java.net.SocketTimeoutException || error.message == "timeout" -> 2
    error is SecurityException || error.message in setOf("owner_only", "apk_owner_only", "permission", "phone_adb_setup_required") -> 4
    error is java.util.concurrent.CancellationException || error is InterruptedException || error.message == "cancelled" -> 5
    error is IOException -> 3
    else -> 9
}

internal fun readRetainedShellApplicationInfo(manager: Any, userId: Int): Any {
    val method = manager.javaClass.methods.first { it.name == "getApplicationInfo" && it.parameterTypes.size == 3 }
        .apply { isAccessible = true }
    val flags: Any = if (method.parameterTypes[1] == Long::class.javaPrimitiveType) 0L else 0
    return checkNotNull(method.invoke(manager, RetainedShellHelperBootstrap.PACKAGE, flags, userId)) { "apk_owner_only" }
}

internal fun retainedShellOwnSession(stat: String, pid: Int): Boolean {
    if (stat.length > 4096 || pid <= 0 || stat.substringBefore(' ').toIntOrNull() != pid) return false
    val end = stat.lastIndexOf(')')
    if (end < 0) return false
    val fields = stat.substring(end + 1).trim().split(Regex("\\s+"))
    return fields.size >= 4 && fields[2].toIntOrNull() == pid && fields[3].toIntOrNull() == pid
}
