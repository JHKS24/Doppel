package local.androidrelay.companion.bridge

import local.androidrelay.companion.product.ProductSignals

internal class NativeLANHoldConnections(private val changed: () -> Unit = {}) {
    private data class Entry(val owner: Any, val close: () -> Unit)
    private val entries = mutableMapOf<String, Entry>()
    fun claim(pairingID: String, owner: Any, close: () -> Unit) {
        val previous = synchronized(entries) { entries.put(pairingID, Entry(owner, close)) }
        if (previous?.owner !== owner) previous?.close?.invoke()
        changed()
    }
    fun release(pairingID: String, owner: Any) {
        val removed = synchronized(entries) {
            if (entries[pairingID]?.owner !== owner) false else { entries.remove(pairingID); true }
        }
        if (removed) changed()
    }
    fun contains(pairingID: String): Boolean = synchronized(entries) { entries.containsKey(pairingID) }
    companion object { val shared = NativeLANHoldConnections(ProductSignals::changed) }
}
