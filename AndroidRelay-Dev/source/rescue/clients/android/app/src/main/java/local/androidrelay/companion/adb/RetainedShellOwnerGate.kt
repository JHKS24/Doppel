package local.androidrelay.companion.adb

internal class RetainedShellOwnerGate(private val ownerUid: Int, private val nonce: String) {
    init { require(ownerUid >= 10000); RetainedShellProtocol.nonce(nonce) }
    private var claimed = false
    private var closed = false
    fun authorize(uid: Int, value: String) {
        check(uid == ownerUid && value == nonce) { "owner_only" }
    }
    @Synchronized fun claim(uid: Int) {
        check(uid == ownerUid && !claimed && !closed) { "owner_only" }
        claimed = true
    }
    @Synchronized fun requireReady() { check(claimed && !closed) { "closed" } }
    @Synchronized fun close() { closed = true }
}

internal fun retainedShellRemaining(expires: Long, now: Long): Long = (expires - now).coerceAtLeast(0)
