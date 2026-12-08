package local.androidrelay.companion.clipboard

import java.io.File
import java.nio.file.Files
import java.util.UUID

internal object ClipboardOwnedUploadCleanup {
    fun clear(root: File, id: String? = null): Int {
        if (!root.exists()) return 0
        check(root.isDirectory && !Files.isSymbolicLink(root.toPath())) { "clipboard_storage_failed" }
        val files = checkNotNull(root.listFiles()) { "clipboard_storage_failed" }
        var removed = 0
        files.forEach { file ->
            val owner = owner(file.name) ?: return@forEach
            if (id != null && owner != id) return@forEach
            check(!file.isDirectory && !Files.isSymbolicLink(file.toPath())) { "clipboard_storage_failed" }
            check(file.delete() || !file.exists()) { "clipboard_storage_failed" }
            removed += 1
        }
        return removed
    }
    fun expire(root: File, now: Long = System.currentTimeMillis()): Int {
        if (!root.exists()) return 0
        check(root.isDirectory && !Files.isSymbolicLink(root.toPath())) { "clipboard_storage_failed" }
        val files = checkNotNull(root.listFiles()) { "clipboard_storage_failed" }
        val expired = files.filter { file ->
            (file.name.endsWith(".in") || file.name.endsWith(".in.tmp"))
                && ClipboardPendingLifetime.expired(file.lastModified(), now)
        }.mapNotNull { owner(it.name) }.toSet()
        return expired.sumOf { clear(root, it) }
    }
    private fun owner(name: String): String? {
        if (name.length <= 37 || name[36] != '.') return null
        val id = name.substring(0, 36)
        if (runCatching { UUID.fromString(id).toString().equals(id, true) }.getOrDefault(false).not()) return null
        return id.takeIf { name.substring(37) in setOf("in", "part", "done", "cancel", "in.tmp", "done.tmp", "cancel.tmp") }
    }
}
