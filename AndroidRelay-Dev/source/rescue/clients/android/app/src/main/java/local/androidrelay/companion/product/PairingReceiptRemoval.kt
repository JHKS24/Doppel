package local.androidrelay.companion.product

import java.util.concurrent.Executor

internal class PairingReceiptRemoval(private val worker: Executor, private val ui: Executor,
    private val remove: (String) -> Unit) {
    private val pending = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    fun contains(pairingID: String) = pairingID in pending
    fun start(pairingID: String, completed: (Result<Unit>) -> Unit): Boolean {
        if (!pending.add(pairingID)) return false
        try {
            worker.execute {
                val result = runCatching { remove(pairingID) }
                ui.execute { pending.remove(pairingID); completed(result) }
            }
        } catch (error: Exception) {
            pending.remove(pairingID)
            ui.execute { completed(Result.failure(error)) }
        }
        return true
    }
}
