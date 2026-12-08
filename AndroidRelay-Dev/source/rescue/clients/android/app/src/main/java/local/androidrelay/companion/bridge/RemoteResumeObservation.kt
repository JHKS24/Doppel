package local.androidrelay.companion.bridge

import local.androidrelay.companion.product.ProductSignals

internal class RemoteResumeObservation(
    private val pairingValid: () -> Boolean,
    private val connected: () -> Boolean,
    private val resumed: () -> Unit,
    private val revoked: () -> Unit,
    private val execute: (() -> Unit) -> Unit,
) : AutoCloseable {
    private val lock = Any()
    private var started = false
    private var closed = false
    private var queued = false
    private var revision = 0L
    private val changed: () -> Unit = { checkLater() }

    fun start() {
        synchronized(lock) {
            if (started || closed) return
            started = true
            ProductSignals.addSharingStateListener(changed)
            ProductSignals.addPairingListener(changed)
        }
        checkLater()
    }
    private fun checkLater() {
        synchronized(lock) {
            if (closed) return
            revision++
            if (queued) return
            queued = true
        }
        execute {
            val checkedRevision = synchronized(lock) {
                if (closed) return@execute
                revision
            }
            val result = try {
                if (!pairingValid()) false else if (connected()) true else null
            } catch (_: Exception) { false }
            val changedDuringRead = synchronized(lock) {
                queued = false
                if (closed) return@execute
                (checkedRevision != revision).also { stale -> if (!stale && result != null) close() }
            }
            if (changedDuringRead) checkLater()
            else if (result == true) resumed()
            else if (result == false) revoked()
        }
    }
    override fun close() {
        synchronized(lock) {
            closed = true
            ProductSignals.removeSharingStateListener(changed)
            ProductSignals.removePairingListener(changed)
        }
    }
}
