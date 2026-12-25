package local.androidrelay.companion.helper

import android.content.Context
import android.os.SystemClock
import android.util.AtomicFile
import android.util.Base64
import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom

internal object HelperPhoneShellManagementDoor {
    private const val SHELL_UID = 2000
    private const val LEASE_SLACK_MS = 3_000L
    private const val RECORD_FILE = "helper-phone-shell-management-v1"
    private const val TOKEN_FILE = "helper-internal-command-token-v1"
    internal const val INTERNAL_TOKEN_EXTRA = "local.androidrelay.helper.INTERNAL_COMMAND_TOKEN"
    private val localLock = Any()

    internal data class Record(val bootID: String, val expiresAtElapsedMs: Long) {
        fun encode(): ByteArray = "$bootID\n$expiresAtElapsedMs\n".toByteArray(Charsets.UTF_8)
        fun active(currentBootID: String, nowElapsedMs: Long): Boolean =
            bootID == currentBootID && expiresAtElapsedMs > nowElapsedMs

        companion object {
            fun parse(bytes: ByteArray): Record? {
                if (bytes.size !in 38..160) return null
                val rows = runCatching { String(bytes, Charsets.UTF_8).trim().split('\n') }.getOrNull() ?: return null
                if (rows.size != 2 || !rows[0].matches(Regex("[0-9a-fA-F-]{36}"))) return null
                val expiry = rows[1].toLongOrNull()?.takeIf { it >= 0 } ?: return null
                return Record(rows[0], expiry)
            }
        }
    }

    fun open(context: Context) = renew(context)

    fun renew(context: Context) {
        val now = SystemClock.elapsedRealtime()
        val lifetime = maxOf(HelperPhoneShellProtocol.STARTUP_MS,
            HelperPhoneShellProtocol.LEASE_MS + HelperPhoneShellProtocol.TERM_GRACE_MS) + LEASE_SLACK_MS
        writeAtomic(recordFile(context), Record(bootID(), Math.addExact(now, lifetime)).encode())
    }

    fun close(context: Context) {
        synchronized(localLock) { AtomicFile(recordFile(context)).delete() }
    }

    fun blocks(context: Context, callerUID: Int): Boolean {
        if (callerUID != SHELL_UID) return false
        return isActive(context)
    }

    fun isActive(context: Context): Boolean {
        val file = recordFile(context)
        if (!file.isFile) return false
        val bytes = runCatching { AtomicFile(file).readFully() }.getOrNull() ?: return true
        val record = Record.parse(bytes) ?: return true
        val currentBoot = runCatching(::bootID).getOrNull() ?: return true
        return record.active(currentBoot, SystemClock.elapsedRealtime())
    }

    fun internalCommandToken(context: Context): String = synchronized(localLock) {
        val file = tokenFile(context)
        readToken(file) ?: ByteArray(32).also(SecureRandom()::nextBytes).let { bytes ->
            val value = Base64.encodeToString(bytes, Base64.NO_WRAP or Base64.URL_SAFE)
            writeAtomic(file, value.toByteArray(Charsets.US_ASCII))
            value
        }
    }

    fun acceptsInternalCommand(context: Context, supplied: String?): Boolean {
        val expected = readToken(tokenFile(context)) ?: return false
        val actual = supplied?.takeIf { it.length in 40..48 } ?: return false
        return MessageDigest.isEqual(expected.toByteArray(Charsets.US_ASCII), actual.toByteArray(Charsets.US_ASCII))
    }

    private fun readToken(file: File): String? {
        if (!file.isFile) return null
        val bytes = runCatching { AtomicFile(file).readFully() }.getOrNull() ?: return null
        if (bytes.size !in 40..48) return null
        return runCatching { String(bytes, Charsets.US_ASCII) }
            .getOrNull()?.takeIf { it.matches(Regex("[A-Za-z0-9_-]+={0,2}")) }
    }

    private fun writeAtomic(file: File, bytes: ByteArray) = synchronized(localLock) {
        file.parentFile?.mkdirs()
        val atomic = AtomicFile(file)
        val stream = atomic.startWrite()
        try {
            stream.write(bytes)
            stream.fd.sync()
            atomic.finishWrite(stream)
        } catch (error: Throwable) {
            atomic.failWrite(stream)
            throw error
        }
    }

    private fun recordFile(context: Context) = File(context.noBackupFilesDir, RECORD_FILE)
    private fun tokenFile(context: Context) = File(context.noBackupFilesDir, TOKEN_FILE)
    private fun bootID(): String = File("/proc/sys/kernel/random/boot_id").readText().trim()
        .also { check(it.matches(Regex("[0-9a-fA-F-]{36}"))) { "boot_id" } }
}
