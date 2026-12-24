package local.androidrelay.companion.messages

import java.io.File

object MmsStagingHygiene {
    const val MAX_AGE_MS = 7 * 24 * 60 * 60_000L
    const val MAX_BYTES = 100L * 1024 * 1024
    private val suffixes = setOf("in", "part", "offset", "offset.tmp", "done", "cancel", "out", "source", "asset", "manifest", "pdu")

    fun hasUploadSlot(root: File) = root.listFiles().orEmpty().count {
        it.extension == "in" && !File(root, it.nameWithoutExtension + ".done").isFile &&
            !File(root, it.nameWithoutExtension + ".cancel").isFile
    } < 20

    fun discard(root: File, id: String) {
        for (suffix in suffixes) {
            val file = File(root, "$id.$suffix")
            if (file.exists()) check(file.delete()) { "space" }
        }
    }

    fun reconcile(root: File, now: Long, protected: Set<String> = emptySet()): Int {
        val files = root.listFiles().orEmpty().filter { it.isFile && !java.nio.file.Files.isSymbolicLink(it.toPath()) }
        val groups = files.filter { it.name.substringAfter('.') in suffixes }
            .groupBy { it.name.substringBefore('.') }
        var removed = 0
        var bytes = files.sumOf { it.length() }
        for ((id, group) in groups.entries.sortedBy { it.value.maxOf { file -> file.lastModified() } }) {
            if (id in protected) continue
            val expired = now - group.maxOf { it.lastModified() } >= MAX_AGE_MS
            val orphan = group.any { it.extension == "asset" } && group.none { it.extension == "manifest" }
            if (expired || orphan || bytes > MAX_BYTES) for (file in group) {
                val size = file.length()
                check(file.delete()) { "space" }
                bytes -= size
                removed++
            }
        }
        return removed
    }
}
