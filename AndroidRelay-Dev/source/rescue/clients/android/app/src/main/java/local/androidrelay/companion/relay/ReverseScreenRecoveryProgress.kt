package local.androidrelay.companion.relay

internal class ReverseScreenRecoveryProgress {
    private var revision = 0L
    private var requestedRevision: Long? = null
    val waiting: Boolean get() = requestedRevision != null
    fun checkpoint(): Long = revision
    fun requested(): Long { requestedRevision = revision; return revision }
    fun presented() { revision++; requestedRevision = null }
    fun recovered(checkpoint: Long): Boolean = revision > checkpoint
}
