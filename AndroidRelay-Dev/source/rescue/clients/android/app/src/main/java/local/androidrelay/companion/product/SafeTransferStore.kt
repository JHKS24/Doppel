package local.androidrelay.companion.product

import java.io.*
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID

data class FileManifest(val id: String, val name: String, val size: Long, val sha256: String, val mime: String)
data class FileAck(val id: String, val offset: Long, val state: String)
class TransferFailure(val reason: String) : IOException(reason)

class SafeTransferStore(val root: File, private val now: () -> Long = System::currentTimeMillis,
                        private val externalReserved: (() -> Long)? = null,
                        private val available: () -> Long = { root.usableSpace }) {
    init { if (!root.isDirectory && !root.mkdirs()) throw TransferFailure("space"); sweep() }
    @Synchronized fun offer(m: FileManifest): FileAck = synchronized(TransferStagingBudget.lock) {
        validate(m)
        sweep()
        if (path(m.id, "cancel").exists()) throw TransferFailure("cancelled")
        if (path(m.id, "in").exists() && metadata(m.id, "in") != m) throw TransferFailure("conflict")
        if (!path(m.id, "in").exists()) {
            if (root.listFiles().orEmpty().count { it.extension in listOf("in", "out") } >= 4096) throw TransferFailure("busy")
            val reserved = externalReserved?.invoke() ?: reservedBytes()
            if (m.size > MAX_STAGING_BYTES - reserved || m.size > (available() - reserved).coerceAtLeast(0) / 2) throw TransferFailure("space")
            save(m, "in")
        }
        if (path(m.id, "done").exists()) return@synchronized FileAck(m.id, m.size, "complete")
        val part = path(m.id, "part")
        if (!part.exists() && !part.createNewFile()) throw TransferFailure("space")
        val offset = durable(m.id)
        RandomAccessFile(part, "rw").use { it.setLength(offset); it.fd.sync() }
        if (offset > m.size) throw TransferFailure("corrupt")
        if (m.size > (available() - (m.size - offset)).coerceAtLeast(0)) throw TransferFailure("space")
        return@synchronized FileAck(m.id, offset, "receiving")
    }
    @Synchronized fun append(id: String, offset: Long, bytes: ByteArray, digest: String): FileAck {
        validID(id)
        if (path(id, "cancel").exists()) throw TransferFailure("cancelled")
        val m = metadata(id, "in")
        if (path(id, "done").exists()) return FileAck(id, m.size, "complete")
        if (bytes.isEmpty() || bytes.size > CHUNK || offset < 0 || offset > m.size || bytes.size.toLong() > m.size - offset) throw TransferFailure("range")
        if (hash(bytes) != digest) throw TransferFailure("corrupt")
        val part = path(id, "part")
        if (!part.isFile || Files.isSymbolicLink(part.toPath())) throw TransferFailure("missing")
        val durable = durable(id)
        RandomAccessFile(part, "rw").use { file ->
            file.setLength(durable)
            if (offset == file.length()) { file.seek(offset); file.write(bytes); file.fd.sync() }
            else if (offset < file.length() && bytes.size.toLong() <= file.length() - offset) {
                val previous = ByteArray(bytes.size); file.seek(offset); file.readFully(previous)
                if (!previous.contentEquals(bytes)) throw TransferFailure("corrupt")
            } else throw TransferFailure("range")
        }
        atomic(path(id, "offset")) { it.write(part.length().toString().toByteArray()) }
        return FileAck(id, part.length(), "receiving")
    }
    @Synchronized fun finish(id: String, publish: (FileManifest, File) -> String): FileAck {
        validID(id)
        val m = metadata(id, "in")
        if (path(id, "done").exists()) return FileAck(id, m.size, "complete")
        if (path(id, "cancel").exists()) throw TransferFailure("cancelled")
        val part = path(id, "part")
        if (!part.isFile || part.length() != m.size || hash(part) != m.sha256) throw TransferFailure("corrupt")
        val destination = publish(m, part)
        atomic(path(id, "done")) { it.write(destination.toByteArray(Charsets.UTF_8)) }
        part.delete()
        return FileAck(id, m.size, "complete")
    }
    @Synchronized fun status(id: String): FileAck {
        validID(id); val m = metadata(id, "in")
        return FileAck(id, if (path(id, "done").exists()) m.size else if (path(id, "cancel").exists()) 0 else durable(id),
            if (path(id, "done").exists()) "complete" else if (path(id, "cancel").exists()) "cancelled" else "receiving")
    }
    @Synchronized fun cancel(id: String): FileAck {
        validID(id)
        if (path(id, "done").exists()) return status(id)
        atomic(path(id, "cancel")) { it.write(1) }
        path(id, "part").delete()
        return FileAck(id, 0, "cancelled")
    }
    @Synchronized fun stage(name: String, mime: String, input: InputStream): FileManifest = synchronized(if (externalReserved == null) this else TransferStagingBudget.lock) {
        validName(name)
        sweep()
        if (root.listFiles().orEmpty().count { it.extension in listOf("in", "out") } >= 4096) throw TransferFailure("busy")
        val reserved = externalReserved?.invoke() ?: reservedBytes()
        val id = UUID.randomUUID().toString(); val staged = path(id, "source")
        try {
            val digest = MessageDigest.getInstance("SHA-256"); var total = 0L
            input.use { source -> FileOutputStream(staged).use { output ->
                val buffer = ByteArray(128 * 1024)
                while (true) { val count = source.read(buffer); if (count < 0) break
                    if (count > 0) { if (total + count > MAX_STAGING_BYTES - reserved) throw TransferFailure("space")
                        output.write(buffer, 0, count); digest.update(buffer, 0, count); total += count } }
                output.fd.sync()
            } }
            val manifest = FileManifest(id, name, total, hex(digest.digest()), mime.take(128))
            save(manifest, "out"); return@synchronized manifest
        } catch (error: Exception) { staged.delete(); throw error }
    }
    @Synchronized fun outgoing(): List<FileManifest> = root.listFiles().orEmpty().filter { it.extension == "out" }
        .sortedByDescending { it.lastModified() }.take(MAX_OUTGOING_FILES)
        .map { metadata(it.nameWithoutExtension, "out") }
    @Synchronized fun read(id: String, offset: Long, length: Int): ByteArray {
        val m = metadata(id, "out")
        path(id, "out").setLastModified(now())
        if (offset < 0 || offset > m.size || length !in 1..CHUNK || length.toLong() > m.size - offset) throw TransferFailure("range")
        return RandomAccessFile(path(id, "source"), "r").use { file ->
            file.seek(offset); ByteArray(length).also(file::readFully)
        }
    }
    @Synchronized fun reservedBytes(): Long = root.listFiles().orEmpty().filter {
        it.extension == "out" || (it.extension == "in" && !path(it.nameWithoutExtension, "done").exists() && !path(it.nameWithoutExtension, "cancel").exists())
    }.sumOf { metadata(it.nameWithoutExtension, it.extension).size }
    @Synchronized fun sweep() {
        root.listFiles().orEmpty().filter { it.extension in listOf("in", "out") }.forEach { manifest ->
            val id = manifest.nameWithoutExtension
            val terminal = path(id, "done").exists() || path(id, "cancel").exists()
            val progress = listOf(manifest, path(id, "offset"), path(id, "done"), path(id, "cancel")).maxOf { it.lastModified() }
            if (now() - progress >= if (terminal) 7 * 86_400_000L else 86_400_000L) {
                if (!terminal && manifest.extension == "in") {
                    atomic(path(id, "cancel")) { it.write(1) }; path(id, "part").delete()
                } else root.listFiles().orEmpty().filter { it.name.startsWith("$id.") }.forEach { if (!it.delete()) throw TransferFailure("space") }
            }
        }
        val files = root.listFiles().orEmpty()
        files.groupBy { it.name.substringBefore('.') }.forEach { (id, group) ->
            if (runCatching { validID(id) }.isFailure || File(root, "$id.in").exists() || File(root, "$id.out").exists()) return@forEach
            val owned = group.filter { it.name.removePrefix("$id.") in setOf("source", "part", "offset", "cancel", "done", "in.tmp", "out.tmp", "offset.tmp", "cancel.tmp", "done.tmp") }
            if (owned.isNotEmpty() && now() - owned.maxOf { it.lastModified() } >= 86_400_000L) {
                owned.forEach { if (!it.delete()) throw TransferFailure("space") }
            }
        }
    }
    private fun durable(id: String): Long {
        val part = path(id, "part"); val receipt = path(id, "offset")
        if (!receipt.exists()) {
            RandomAccessFile(part, "rw").use { it.fd.sync() }
            atomic(receipt) { it.write(part.length().toString().toByteArray()) }
        }
        val offset = receipt.readText().toLong()
        if (offset < 0 || offset > part.length()) throw TransferFailure("corrupt")
        return offset
    }
    private fun metadata(id: String, suffix: String): FileManifest {
        validID(id)
        return DataInputStream(FileInputStream(path(id, suffix))).use {
            if (it.readInt() != 1) throw TransferFailure("version")
            FileManifest(id, it.readUTF(), it.readLong(), it.readUTF(), it.readUTF()).also(::validate)
        }
    }
    private fun save(m: FileManifest, suffix: String) = atomic(path(m.id, suffix)) { raw ->
        val output = DataOutputStream(raw); output.writeInt(1); output.writeUTF(m.name); output.writeLong(m.size)
        output.writeUTF(m.sha256); output.writeUTF(m.mime); output.flush()
    }
    private fun atomic(file: File, write: (FileOutputStream) -> Unit) {
        val temp = File(root, file.name + ".tmp")
        FileOutputStream(temp).use { write(it); it.fd.sync() }
        Files.move(temp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        TransferDisk.syncDirectory(root)
    }
    private fun path(id: String, suffix: String): File { validID(id); return File(root, "$id.$suffix") }
    companion object {
        const val CHUNK = 32_768
        const val MAX_STAGING_BYTES = 2L * 1024 * 1024 * 1024
        private const val MAX_OUTGOING_FILES = 200
        fun validID(id: String) { if (runCatching { UUID.fromString(id).toString().equals(id, true) }.getOrDefault(false).not()) throw TransferFailure("id") }
        fun validName(name: String) {
            if (name.isEmpty() || name == "." || name == ".." || name.toByteArray(Charsets.UTF_8).size > 240 || name.any { Character.isISOControl(it) || it in "/\\:" }) throw TransferFailure("name")
        }
        fun validate(m: FileManifest) {
            validID(m.id); validName(m.name)
            if (m.size < 0 || m.size > MAX_STAGING_BYTES || m.sha256.length != 64 || m.sha256.any { it !in "0123456789abcdef" }) throw TransferFailure("manifest")
        }
        fun hash(bytes: ByteArray) = hex(MessageDigest.getInstance("SHA-256").digest(bytes))
        fun hash(file: File): String = file.inputStream().use { source ->
            val digest = MessageDigest.getInstance("SHA-256"); val buffer = ByteArray(128 * 1024)
            while (true) { val count = source.read(buffer); if (count < 0) break; if (count > 0) digest.update(buffer, 0, count) }
            hex(digest.digest())
        }
        private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
    }
}
