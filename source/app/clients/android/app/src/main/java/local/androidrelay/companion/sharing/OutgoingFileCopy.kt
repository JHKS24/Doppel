package local.androidrelay.companion.sharing

import android.os.CancellationSignal
import java.io.File
import java.io.InputStream
import java.io.InterruptedIOException
import java.security.MessageDigest
import local.androidrelay.companion.product.TransferFailure
import local.androidrelay.companion.product.isStorageFull

internal object OutgoingFileCopy {
    data class Result(val size: Long, val sha256: String)
    fun copy(directory: File, authorize: () -> Unit, open: () -> InputStream, progress: (Long) -> Unit = {}, cancellation: CancellationSignal? = null): Result {
        val body = File(directory, "body")
        var copied = 0L
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            authorize()
            open().use { input ->
                cancellation?.setOnCancelListener { runCatching { input.close() } }
                try { body.outputStream().use { output ->
                    val buffer = ByteArray(1024 * 1024)
                    while (true) {
                        if (Thread.currentThread().isInterrupted) throw InterruptedIOException("cancelled")
                        authorize()
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                        digest.update(buffer, 0, count)
                        copied += count
                        progress(copied)
                    }
                    output.fd.sync()
                } } finally { cancellation?.setOnCancelListener(null) }
            }
            authorize()
            return Result(copied, digest.digest().joinToString("") { "%02x".format(it) })
        } catch (error: Exception) {
            directory.deleteRecursively()
            if (error.isStorageFull()) throw TransferFailure("space")
            throw error
        }
    }

    fun digest(original: OutgoingOriginal, authorize: () -> Unit, progress: (Long) -> Unit = {}): Result {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(1024 * 1024)
        var offset = 0L
        while (offset < original.size) {
            if (Thread.currentThread().isInterrupted) throw InterruptedIOException("cancelled")
            authorize()
            val count = original.read(offset, buffer, 0, minOf(buffer.size.toLong(), original.size - offset).toInt())
            if (count <= 0) throw TransferFailure("source_changed")
            digest.update(buffer, 0, count)
            offset += count
            progress(offset)
        }
        authorize()
        if (!original.current()) throw TransferFailure("source_changed")
        return Result(offset, digest.digest().joinToString("") { "%02x".format(it) })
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

    fun <T> read(original: OutgoingOriginal, size: Long, allowed: () -> Unit, consume: ((Long, Int) -> ByteArray) -> T): T =
        consume { offset, length ->
            allowed()
            require(offset >= 0 && offset <= size)
            require(length in 1..32_768 && length.toLong() <= size - offset)
            val bytes = ByteArray(length)
            var count = 0
            while (count < length) {
                val read = original.read(offset + count, bytes, count, length - count)
                if (read <= 0) throw TransferFailure("source_changed")
                count += read
            }
            if (offset + length == size && !original.current()) throw TransferFailure("source_changed")
            bytes
        }
}
