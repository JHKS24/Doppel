package local.androidrelay.companion.sharing

import android.content.Context
import android.content.res.AssetFileDescriptor
import android.net.Uri
import android.provider.MediaStore
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes
import java.util.concurrent.TimeUnit
import local.androidrelay.companion.product.TransferFailure

internal interface OutgoingOriginal : AutoCloseable {
    val size: Long
    val stamp: String
    fun current(): Boolean
    fun read(offset: Long, buffer: ByteArray, start: Int, length: Int): Int

    fun stream(): InputStream = object : InputStream() {
        private var offset = 0L
        override fun read(): Int = ByteArray(1).let { if (read(it, 0, 1) < 0) -1 else it[0].toInt() and 0xff }
        override fun read(buffer: ByteArray, start: Int, length: Int): Int {
            if (length == 0) return 0
            val count = if (offset < size) this@OutgoingOriginal.read(offset, buffer, start, minOf(length.toLong(), size - offset).toInt()) else -1
            if (count > 0) offset += count else if (offset < size || !current()) throw TransferFailure("source_changed")
            return count
        }
        override fun close() = this@OutgoingOriginal.close()
    }

    companion object {
        private val SEEKABLE = setOf(MediaStore.AUTHORITY, "com.android.externalstorage.documents")

        fun open(context: Context, uri: Uri): OutgoingOriginal? = when {
            uri.scheme == "file" -> open(File(requireNotNull(uri.path)))
            uri.authority in SEEKABLE -> context.contentResolver.openAssetFileDescriptor(uri, "r")?.let(::document)
            else -> null
        }

        fun open(file: File): OutgoingOriginal {
            val path = file.toPath()
            fun stamp(): Pair<Long, String> {
                val now = Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
                check(now.isRegularFile) { "unavailable" }
                return now.size() to "${now.size()}:${now.lastModifiedTime().to(TimeUnit.NANOSECONDS)}:${now.fileKey()}"
            }
            val channel = FileChannel.open(path, setOf(StandardOpenOption.READ, LinkOption.NOFOLLOW_LINKS))
            val (length, first) = try { stamp() } catch (error: Exception) { channel.close(); throw error }
            return object : OutgoingOriginal {
                override val size = length
                override val stamp = first
                override fun current() = runCatching { stamp().second == first }.getOrDefault(false)
                override fun read(offset: Long, buffer: ByteArray, start: Int, length: Int) =
                    channel.read(ByteBuffer.wrap(buffer, start, length), offset)
                override fun close() = channel.close()
            }
        }

        private fun document(asset: AssetFileDescriptor): OutgoingOriginal? {
            fun stamp() = Os.fstat(asset.fileDescriptor).let {
                "${it.st_size}:${it.st_mtim.tv_sec}:${it.st_mtim.tv_nsec}:${asset.startOffset}"
            }
            val opened = runCatching {
                val stat = Os.fstat(asset.fileDescriptor)
                check(OsConstants.S_ISREG(stat.st_mode))
                Os.lseek(asset.fileDescriptor, 0, OsConstants.SEEK_CUR)
                val length = if (asset.declaredLength >= 0) asset.declaredLength else stat.st_size - asset.startOffset
                check(asset.startOffset >= 0 && length >= 0 && length <= stat.st_size - asset.startOffset)
                length to stamp()
            }.getOrNull()
            if (opened == null) { asset.close(); return null }
            return object : OutgoingOriginal {
                override val size = opened.first
                override val stamp = opened.second
                override fun current() = runCatching { stamp() == opened.second }.getOrDefault(false)
                override fun read(offset: Long, buffer: ByteArray, start: Int, length: Int) =
                    Os.pread(asset.fileDescriptor, buffer, start, length, Math.addExact(asset.startOffset, offset))
                        .let { if (it == 0) -1 else it }
                override fun close() = asset.close()
            }
        }
    }
}

internal class HeldOriginal(
    private val later: (Long, () -> Unit) -> Unit = { delay, block -> RequestedPreparations.shared.later(delay, block) },
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    private class Held(val id: String, val original: OutgoingOriginal, val opened: Long)
    private var held: Held? = null

    @Synchronized fun <T> use(id: String, open: () -> OutgoingOriginal, read: (OutgoingOriginal) -> T): T {
        val current = held?.takeIf { it.id == id && now() - it.opened < REOPEN_MILLIS } ?: run {
            close()
            Held(id, open(), now()).also { fresh -> held = fresh; later(IDLE_MILLIS) { closeIfHeld(fresh) } }
        }
        return try { read(current.original) } catch (error: Exception) { close(); throw error }
    }
    @Synchronized fun release(id: String) { if (held?.id == id) close() }
    @Synchronized private fun closeIfHeld(value: Held) { if (held === value) close() }
    private fun close() { held?.let { runCatching { it.original.close() } }; held = null }

    companion object {
        const val REOPEN_MILLIS = 1_000L
        const val IDLE_MILLIS = 5_000L
        val shared = HeldOriginal()
    }
}
