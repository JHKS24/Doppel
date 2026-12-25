package local.androidrelay.companion.bridge

import java.util.concurrent.atomic.AtomicBoolean
import local.androidrelay.companion.relay.PathManager

internal object NativeLANFallbackPolicy {
    fun needsInspection(path: PathManager.Kind?, authenticatedHold: Boolean): Boolean =
        !authenticatedHold && path !in setOf(PathManager.Kind.USB, PathManager.Kind.LAN)
}

internal class NativeLANRuntimeOwners {
    private val owners = linkedSetOf<String>()
    fun acquire(owner: String) { require(owner.isNotEmpty()); owners.add(owner) }
    fun release(owner: String) { owners.remove(owner) }
    fun isEmpty() = owners.isEmpty()
    fun isNotEmpty() = owners.isNotEmpty()
}

internal class NativeLANSharingState {
    private var connected: Boolean? = null
    private var resumeAllowed: Boolean? = null
    fun reset() { connected = null; resumeAllowed = null }
    fun reconcile(nextConnected: Boolean, allowResume: Boolean): Boolean {
        val changed = connected != nextConnected || (!nextConnected && resumeAllowed != allowResume)
        connected = nextConnected
        resumeAllowed = allowResume
        return changed
    }
}

internal class NativeLANAdvertisementRefresh {
    private val pending = AtomicBoolean(true)
    fun networkChanged() { pending.set(true) }
    fun consume() = pending.getAndSet(false)
}

internal class NativeLANRegistrationBackoff {
    private var failures = 0
    private var nextAt = 0L
    fun failed(now: Long): Long {
        failures = minOf(10, failures + 1)
        val delay = if (failures <= 4) longArrayOf(500, 1_000, 2_000, 5_000)[failures - 1]
            else (10_000L shl (failures - 5)).coerceAtMost(300_000L)
        nextAt = now + delay; return delay
    }
    fun remaining(now: Long) = maxOf(0L, nextAt - now)
    fun reset() { failures = 0; nextAt = 0 }
}
