package local.androidrelay.companion.sharing

import java.io.File
import java.nio.file.Files

internal object RecentFileContainment {
    fun forEachChild(root: File, folder: String, check: () -> Unit = {}, visit: (File) -> Unit) = RecentFolderFailure.read(check) {
        val directory = resolve(root, File(root, folder), directory = true)
        Files.newDirectoryStream(directory.toPath()).use { children ->
            for (path in children) {
                check()
                if (Files.isSymbolicLink(path)) continue
                val child = path.toFile()
                val resolved = try { resolve(root, child, directory = child.isDirectory) }
                catch (error: Exception) {
                    if (error !is java.nio.file.NoSuchFileException && error !is java.io.FileNotFoundException &&
                        error !is java.nio.file.AccessDeniedException && error !is SecurityException &&
                        !(error is IllegalStateException && error.message == "unavailable")) throw error
                    check()
                    resolve(root, directory, directory = true)
                    continue
                }
                visit(resolved)
            }
        }
    }

    fun resolve(root: File, file: File, directory: Boolean = false): File {
        val base = if (directory) root.toPath().toRealPath().toFile() else root.canonicalFile
        val value = if (directory) file.toPath().toRealPath().toFile() else file.canonicalFile
        require(value == base || value.path.startsWith(base.path + File.separator)) { "permission" }
        if (directory) {
            val attributes = Files.readAttributes(value.toPath(), java.nio.file.attribute.BasicFileAttributes::class.java)
            if (!attributes.isDirectory) throw RecentFolderFailure(RecentFolderFailure.Reason.FOLDER_MISSING)
        } else check(value.isFile) { "unavailable" }
        return value
    }
}
