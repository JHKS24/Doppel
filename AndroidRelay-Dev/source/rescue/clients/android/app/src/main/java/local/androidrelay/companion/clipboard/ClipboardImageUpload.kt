package local.androidrelay.companion.clipboard

import local.androidrelay.companion.product.FileAck
import local.androidrelay.companion.product.FileManifest

internal class ClipboardImageUpload {
    private var upload: MemoryClipboardImageUpload? = null
    private var manifest: FileManifest? = null
    private var completed: FileAck? = null
    @Synchronized fun begin(value: FileManifest): FileAck {
        if (manifest?.id == value.id) {
            require(manifest == value) { "conflict" }
            return completed ?: FileAck(value.id, checkNotNull(upload).offset.toLong(), "receiving")
        }
        val next = MemoryClipboardImageUpload(value)
        clear()
        manifest = value; upload = next
        return FileAck(value.id, 0, "receiving")
    }
    @Synchronized fun append(id: String, at: Long, bytes: ByteArray, digest: String): FileAck {
        check(manifest?.id == id) { "expired" }
        completed?.let { return it }
        val current = checkNotNull(upload)
        current.append(at, bytes, digest)
        return FileAck(id, current.offset.toLong(), "receiving")
    }
    @Synchronized fun finish(id: String, publish: (ByteArray) -> Unit): FileAck {
        val value = checkNotNull(manifest?.takeIf { it.id == id }) { "expired" }
        completed?.let { return it }
        val current = checkNotNull(upload)
        publish(current.completedBytes())
        current.discard(); upload = null
        return FileAck(id, value.size, "complete").also { completed = it }
    }
    @Synchronized fun clear() {
        upload?.discard(); upload = null; manifest = null; completed = null
    }
}
