package local.androidrelay.companion.clipboard

import java.io.File
import java.io.FileOutputStream

internal object ReceivedClipboardFiles {
    const val MAX_FILES = 8
    const val MAX_BYTES = MAX_FILES.toLong() * ImageClipboardStore.MAX_BYTES

    fun reclaimExpired(root: File, currentID: String?, now: Long = System.currentTimeMillis(),
        currentKnown: Boolean = false, revoke: (String) -> Unit = {}) {
        if (!root.exists()) return
        root.listFiles().orEmpty().filter { it.extension == "tmp" }.forEach { it.delete() }
        val other = checkNotNull(root.listFiles()) { "clipboard_write_unverified" }
            .filter { it.extension == "png" && it.nameWithoutExtension != currentID }
            .sortedByDescending { it.lastModified() }
        for ((index, file) in other.withIndex()) {
            if ((!currentKnown || index < 3) && !ClipboardPendingLifetime.expired(file.lastModified(), now)) continue
            if (file.delete()) revoke(file.nameWithoutExtension)
        }
    }

    fun requireCapacity(root: File, id: String, incomingBytes: Long) {
        val files = if (root.exists()) checkNotNull(root.listFiles()) { "clipboard_write_unverified" }
            .filter { it.extension == "png" && it.nameWithoutExtension != id } else emptyList()
        check(files.size < MAX_FILES) { "busy" }
        check(incomingBytes in 1..ImageClipboardStore.MAX_BYTES) { "space" }
        var remaining = MAX_BYTES - incomingBytes
        for (file in files) {
            val size = file.length()
            check(size <= remaining) { "space" }
            remaining -= size
        }
    }

    fun write(root: File, id: String, bytes: ByteArray): File {
        requireCapacity(root, id, bytes.size.toLong())
        root.mkdirs()
        val destination = File(root, "$id.png")
        if (destination.exists()) {
            check(destination.length() == bytes.size.toLong() && destination.readBytes().contentEquals(bytes)) {
                "clipboard_write_unverified"
            }
            return destination
        }
        val partial = File(root, "$id.tmp")
        try {
            FileOutputStream(partial).use { output -> output.write(bytes); output.fd.sync() }
            java.nio.file.Files.move(partial.toPath(), destination.toPath())
            return destination
        } finally {
            partial.delete()
        }
    }
}
