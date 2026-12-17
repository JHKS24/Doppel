package local.androidrelay.companion.sharing

import java.io.File
import java.io.InputStream
import java.io.InterruptedIOException
import java.security.MessageDigest

internal object OutgoingFileCopy {
    data class Result(val size: Long, val sha256: String)
    fun copy(directory: File, authorize: () -> Unit, open: () -> InputStream): Result {
        val body = File(directory, "body")
        var copied = 0L
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            authorize()
            open().use { input -> body.outputStream().use { output ->
                val buffer = ByteArray(1024 * 1024)
                while (true) {
                    if (Thread.currentThread().isInterrupted) throw InterruptedIOException("cancelled")
                    authorize()
                    val count = input.read(buffer)
                    if (count < 0) break
                    output.write(buffer, 0, count)
                    digest.update(buffer, 0, count)
                    copied += count
                }
                output.fd.sync()
            } }
            authorize()
            return Result(copied, digest.digest().joinToString("") { "%02x".format(it) })
        } catch (error: Exception) { directory.deleteRecursively(); throw error }
    }
}

internal object OutgoingFileWindow {
    fun <T> read(file: java.io.File, size: Long, allowed: () -> Unit,
        open: () -> java.io.RandomAccessFile = { java.io.RandomAccessFile(file, "r") },
        consume: ((Long, Int) -> ByteArray) -> T): T = open().use { handle ->
        consume { offset, length ->
            allowed()
            require(offset >= 0 && offset <= size)
            require(length in 1..32_768 && length.toLong() <= size - offset)
            handle.seek(offset)
            ByteArray(length).also(handle::readFully)
        }
    }
}
