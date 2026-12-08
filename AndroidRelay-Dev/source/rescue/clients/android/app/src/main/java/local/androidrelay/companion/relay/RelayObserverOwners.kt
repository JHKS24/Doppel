package local.androidrelay.companion.relay

internal class RelayObserverOwners {
    private val owners = mutableSetOf<Any>()
    @Synchronized fun acquire(owner: Any): Boolean = owners.add(owner) && owners.size == 1
    @Synchronized fun release(owner: Any): Boolean = owners.remove(owner) && owners.isEmpty()
}
