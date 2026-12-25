package local.androidrelay.companion.sharing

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

    fun albumInTree(treeID: String, album: String): String? {
        if (!treeID.startsWith("primary:")) return null
        val root = treeID.removePrefix("primary:").trim('/')
        return when {
            root.isEmpty() -> album
            root == album -> ""
            album.startsWith("$root/") -> album.removePrefix("$root/")
            else -> null
        }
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
