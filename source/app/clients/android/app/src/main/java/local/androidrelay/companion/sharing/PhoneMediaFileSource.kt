package local.androidrelay.companion.sharing

import local.androidrelay.companion.protocolv2.V2Bytes
import android.content.Context
import android.content.res.AssetFileDescriptor
import android.net.Uri
import android.provider.DocumentsContract.Document
import android.system.Os
import android.system.OsConstants
import android.system.StructStat
import android.webkit.MimeTypeMap
import java.io.File
import java.security.MessageDigest

internal class PhoneMediaFileSource private constructor(private val asset: AssetFileDescriptor,
    override val size: Long, override val mime: String, private val stamp: String,
    private val authorized: () -> Boolean, private val path: String?, private val verifyProvider: () -> Boolean) : PhoneMediaSource {
    override val revision = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(stamp.toByteArray()))
    @Volatile private var closed = false
    override fun current(): Boolean = !closed && runCatching {
        authorized() && fingerprint(Os.fstat(asset.fileDescriptor), asset.startOffset, size) == stamp &&
            (path == null || fingerprint(Os.stat(path), asset.startOffset, size) == stamp)
    }.getOrDefault(false)
    override fun verifyRead(): Boolean = runCatching(verifyProvider).getOrDefault(false) && current()
    override fun read(offset: Long, length: Int): ByteArray {
        check(!closed) { "permission" }
        val bytes = ByteArray(length)
        val absolute = Math.addExact(asset.startOffset, offset)
        var count = 0
        while (count < length) {
            val read = Os.pread(asset.fileDescriptor, bytes, count, length - count, Math.addExact(absolute, count.toLong()))
            check(read > 0) { "content_changed" }; count += read
        }
        return bytes
    }
    override fun close() { if (!closed) { closed = true; asset.close() } }
    companion object {
        fun mediaMime(value: String?): String {
            val mime = value.orEmpty().substringBefore(';').trim().lowercase()
            require(mime.matches(Regex("(audio|video)/[a-z0-9.+-]{1,64}"))) { "unsupported" }
            return mime
        }

        fun open(context: Context, token: String, kind: String, expectedSize: Long, expectedModified: Long): PhoneMediaFileSource {
            require(kind == "files") { "unsupported" }
            val uri = RecentShareCatalog.authorizedSource(context, token, kind)
            val mime = mediaMime(if (uri.scheme == "file") {
                MimeTypeMap.getSingleton().getMimeTypeFromExtension(File(uri.path!!).extension.lowercase())
            } else context.contentResolver.getType(uri))
            val asset = context.contentResolver.openAssetFileDescriptor(uri, "r") ?: error("unsupported")
            try {
                val stat = Os.fstat(asset.fileDescriptor)
                require(OsConstants.S_ISREG(stat.st_mode)) { "unsupported" }
                runCatching { Os.lseek(asset.fileDescriptor, 0, OsConstants.SEEK_CUR) }.getOrElse { error("unsupported") }
                val length = if (asset.declaredLength >= 0) asset.declaredLength else stat.st_size - asset.startOffset
                require(asset.startOffset >= 0 && length > 0 &&
                    asset.startOffset <= stat.st_size && length <= stat.st_size - asset.startOffset) { "unsupported" }
                check(expectedSize == length) { "content_changed" }
                if (uri.scheme == "file") check(stat.st_mtim.tv_sec * 1000 + stat.st_mtim.tv_nsec / 1_000_000 == expectedModified) { "content_changed" }
                val document = if (uri.scheme == "file") null else documentStamp(context, uri)
                if (document != null) check(document == (expectedSize to expectedModified)) { "content_changed" }
                val (authorize, verifyScope) = RecentShareCatalog.fileSourceAuthority(context, token, uri)
                val verifyProvider = { verifyScope() && (document == null || documentStamp(context, uri) == document) }
                val source = PhoneMediaFileSource(asset, length, mime, fingerprint(stat, asset.startOffset, length), authorize,
                    uri.path.takeIf { uri.scheme == "file" }, verifyProvider)
                check(source.current()) { "permission" }; return source
            } catch (error: Exception) { asset.close(); throw error }
        }
        private fun fingerprint(stat: StructStat, offset: Long, length: Long) =
            "${stat.st_dev}:${stat.st_ino}:${stat.st_size}:${stat.st_mtim.tv_sec}:${stat.st_mtim.tv_nsec}:${stat.st_ctim.tv_sec}:${stat.st_ctim.tv_nsec}:$offset:$length"
        private fun documentStamp(context: Context, uri: Uri): Pair<Long, Long> =
            context.contentResolver.query(uri, arrayOf(Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED), null, null, null)?.use {
                require(it.moveToFirst() && !it.isNull(0) && !it.isNull(1)) { "unsupported" }
                it.getLong(0) to it.getLong(1)
            } ?: error("unsupported")
    }
}
