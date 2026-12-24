package local.androidrelay.companion.adb

internal class RetainedShellOwnerRenewal<B : Any>(
    private val expected: B,
    private val current: () -> Boolean,
    private val asOwner: (() -> Boolean) -> Boolean = { it() },
) {
    private var sequence = 0L
    fun renew(callerUid: Int, broker: B, next: Long): Boolean {
        if (callerUid != 2000 || broker != expected) return false
        return asOwner {
            synchronized(this) {
                if (!current() || sequence == Long.MAX_VALUE || next != sequence + 1) false
                else { sequence = next; true }
            }
        }
    }
}
