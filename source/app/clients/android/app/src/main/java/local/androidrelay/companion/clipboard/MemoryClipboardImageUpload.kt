package local.androidrelay.companion.clipboard

import local.androidrelay.companion.product.FileManifest
import local.androidrelay.companion.product.SafeTransferStore

internal class MemoryClipboardImageUpload(val manifest: FileManifest) {
    private var bytes: ByteArray?
    var offset = 0
        private set
    init {
        SafeTransferStore.validate(manifest)
        require(manifest.mime == "image/png" && manifest.size in 1..ImageClipboardStore.MAX_BYTES.toLong())
        bytes = ByteArray(manifest.size.toInt())
    }
    fun append(at: Long, chunk: ByteArray, digest: String) {
        val body = checkNotNull(bytes) { "expired" }
        require(chunk.size in 1..SafeTransferStore.CHUNK && at >= 0 && at <= body.size.toLong() - chunk.size) { "range" }
        require(SafeTransferStore.hash(chunk) == digest) { "corrupt" }
        when {
            at == offset.toLong() -> { chunk.copyInto(body, offset); offset += chunk.size }
            at < offset && at + chunk.size <= offset -> {
                require(chunk.indices.all { body[at.toInt() + it] == chunk[it] }) { "corrupt" }
            }
            else -> error("range")
        }
    }
    fun completedBytes(): ByteArray {
        val body = checkNotNull(bytes) { "expired" }
        check(offset == body.size && SafeTransferStore.hash(body) == manifest.sha256) { "corrupt" }
        return body
    }
    fun takeCompleted(): ByteArray = completedBytes().also { bytes = null }
    fun discard() { bytes?.fill(0); bytes = null }
}
