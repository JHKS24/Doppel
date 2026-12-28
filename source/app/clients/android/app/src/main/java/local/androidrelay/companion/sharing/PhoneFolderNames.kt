package local.androidrelay.companion.sharing

import android.provider.MediaStore
import local.androidrelay.companion.product.SafeTransferStore
import local.androidrelay.companion.product.TransferFailure
import java.io.File
import java.nio.file.Files
import java.nio.file.FileAlreadyExistsException

internal object PhoneFolderNames {
    fun validatePath(path: String) {
        if (path.isEmpty()) return
        require(path.split('/').none { it.isEmpty() || it == "." || it == ".." || '\u0000' in it }) { "permission" }
    }

    fun albumInTree(treeID: String, album: String, volume: String? = MediaStore.VOLUME_EXTERNAL_PRIMARY): String? {
        val storage = if (volume == MediaStore.VOLUME_EXTERNAL_PRIMARY) "primary" else volume
        if (storage == null || !treeID.startsWith("$storage:", ignoreCase = true)) return null
        val root = treeID.substringAfter(':').trim('/')
        return when {
            root.isEmpty() -> album
            root == album -> ""
            album.startsWith("$root/") -> album.removePrefix("$root/")
            else -> null
        }
    }

    private val externalReserved = Regex("""["*<>?|]""")
    fun externalName(name: String): String = name.replace(externalReserved, "_")

    fun availableInTree(name: String, readNames: ((String?) -> Unit) -> Unit): String {
        val taken = sortedSetOf(String.CASE_INSENSITIVE_ORDER)
        readNames { if (it != null) taken.add(it) }
        return available(name, taken::contains)
    }

    fun available(name: String, taken: (String) -> Boolean): String {
        if (!taken(name)) return name
        val split = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
        val base = name.substring(0, split)
        val suffix = name.substring(split)
        val suffixBytes = suffix.toByteArray().size
        var number = 1
        while (true) {
            val label = " (${number++})"
            val room = 240 - label.length
            val candidate = if (suffixBytes > room) shortened(name, room) + label
                else shortened(base, room - suffixBytes) + label + suffix
            if (!taken(candidate)) return candidate
        }
    }

    private fun shortened(text: String, bytes: Int): String {
        var end = text.length
        while (end > 0 && text.substring(0, end).toByteArray().size > bytes) end = text.offsetByCodePoints(end, -1)
        return text.substring(0, end)
    }

    fun createDirectory(parent: File, name: String): File {
        SafeTransferStore.validName(name)
        return try {
            Files.createDirectory(parent.toPath().resolve(name)).toFile()
        } catch (_: FileAlreadyExistsException) {
            throw TransferFailure("name_taken")
        }
    }
}
