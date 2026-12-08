package local.androidrelay.companion.clipboard

import java.io.File
import java.io.FileOutputStream

internal object ReceivedClipboardFiles {
    const val MAX_FILES = 8
    const val MAX_BYTES = MAX_FILES.toLong() * ImageClipboardStore.MAX_BYTES

    fun reclaimExpired(root: File, currentID: String?, now: Long = System.currentTimeMillis(),
        revoke: (String) -> Unit = {}) {
        if (!root.exists()) return
        for (file in checkNotNull(root.listFiles()) { "clipboard_write_unverified" }) {
            if (file.extension != "png" || file.nameWithoutExtension == currentID ||
                !ClipboardPendingLifetime.expired(file.lastModified(), now)) continue
            if (file.delete()) revoke(file.nameWithoutExtension)
        }
    }

    fun requireCapacity(root: File, incomingBytes: Long) {
        val files = if (root.exists()) checkNotNull(root.listFiles()) { "clipboard_write_unverified" }
            .filter { it.extension == "png" } else emptyList()
        check(files.size < MAX_FILES && incomingBytes in 1..ImageClipboardStore.MAX_BYTES) { "clipboard_write_unverified" }
        var remaining = MAX_BYTES - incomingBytes
        for (file in files) {
            val size = file.length()
            check(size <= remaining) { "clipboard_write_unverified" }
            remaining -= size
        }
    }

    fun write(root: File, id: String, bytes: ByteArray): File {
        requireCapacity(root, bytes.size.toLong())
        root.mkdirs()
        val destination = File(root, "$id.png")
        check(!destination.exists()) { "clipboard_write_unverified" }
        FileOutputStream(destination).use { output -> output.write(bytes); output.fd.sync() }
        return destination
    }
}
