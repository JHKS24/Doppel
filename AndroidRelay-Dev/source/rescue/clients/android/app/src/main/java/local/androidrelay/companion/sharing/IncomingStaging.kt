package local.androidrelay.companion.sharing

import java.io.File
import local.androidrelay.companion.product.TransferFailure
import local.androidrelay.companion.product.TransferStagingBudget

class IncomingStaging(private val root: File, private val now: () -> Long = System::currentTimeMillis) {
    fun sweep() = synchronized(TransferStagingBudget.lock) {
        root.listFiles().orEmpty().filter { it.isDirectory }.forEach { directory ->
            val completed = File(directory, "receipt.json").isFile
            val touched = (directory.listFiles().orEmpty().map { it.lastModified() } + directory.lastModified()).max()
            val lifetime = if (completed) 7 * 86_400_000L else 86_400_000L
            if (now() - touched >= lifetime && !directory.deleteRecursively()) throw TransferFailure("space")
        }
    }
}
