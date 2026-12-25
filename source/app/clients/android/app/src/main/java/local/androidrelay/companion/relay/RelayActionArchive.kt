package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.V2Bytes
import local.androidrelay.companion.protocolv2.V2KeySchedule
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.StandardCopyOption
import java.nio.file.LinkOption
import java.util.concurrent.Executor

internal interface RelayActionArchive {
    fun read(id: String): String?
    fun write(records: Map<String, String>)
}

internal class FileRelayActionArchive(private val directory: File, private val cipher: PairingStorageEnvelope,
    private val syncDirectory: (File) -> Unit,
    cleanupExecutor: Executor = RelayExecution.inbound,
    cleanupFailed: () -> Unit = { android.util.Log.w("RelayActionArchive", "receipt_temporary_cleanup_failed"); Unit },
) : RelayActionArchive {
    companion object {
        internal const val KEPT_MS = 7L * 24 * 60 * 60 * 1000
        internal val temporaryPrefix = ".receipt-" + java.util.UUID.randomUUID().toString() + "-"
        fun directory(root: File, pairingID: String) = File(root, "action-receipts-" +
            V2Bytes.hex(V2KeySchedule.hash(pairingID.toByteArray(Charsets.UTF_8))))
    }
    init {
        val reportFailure = { runCatching(cleanupFailed); Unit }
        try {
            cleanupExecutor.execute {
                try { cleanAbandonedTemporaries(); removeOldReceipts() }
                catch (_: Exception) { reportFailure() }
            }
        } catch (_: Exception) { reportFailure() }
    }
    private fun cleanAbandonedTemporaries() {
        if (!directory.exists()) return
        Files.newDirectoryStream(directory.toPath(), ".receipt-*.tmp").use { paths ->
            for (path in paths) {
                if (!path.fileName.toString().startsWith(temporaryPrefix) &&
                    Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)) Files.deleteIfExists(path)
            }
        }
    }
    private fun removeOldReceipts() {
        val oldest = System.currentTimeMillis() - KEPT_MS
        directory.listFiles { file -> file.name.endsWith(".receipt") && file.lastModified() < oldest }?.forEach { it.delete() }
    }
    private fun file(id: String) = File(directory,
        V2Bytes.hex(V2KeySchedule.hash(id.toByteArray(Charsets.UTF_8))) + ".receipt")

    override fun read(id: String): String? {
        val path = file(id).toPath()
        return try {
            check(Files.size(path) <= PairingStorageEnvelope.MAXIMUM_RECEIPT_RECORD_CHARS) { "receipt_archive_size" }
            cipher.openReceipt(String(Files.readAllBytes(path), Charsets.UTF_8))
        } catch (_: NoSuchFileException) { null }
    }

    override fun write(records: Map<String, String>) {
        if (!directory.exists()) {
            check(directory.mkdir() || directory.isDirectory) { "receipt_archive_directory" }
        }
        syncDirectory(directory.parentFile)
        for ((id, raw) in records) {
            val existing = read(id)
            if (existing != null) {
                check(existing == raw) { "receipt_archive_conflict" }
                continue
            }
            val encrypted = cipher.sealReceipt(raw).toByteArray(Charsets.UTF_8)
            val temporary = File.createTempFile(temporaryPrefix, ".tmp", directory)
            try {
                FileOutputStream(temporary).use { it.write(encrypted); it.fd.sync() }
                Files.move(temporary.toPath(), file(id).toPath(), StandardCopyOption.ATOMIC_MOVE)
            } finally { temporary.delete() }
        }
        syncDirectory(directory)
    }
}
