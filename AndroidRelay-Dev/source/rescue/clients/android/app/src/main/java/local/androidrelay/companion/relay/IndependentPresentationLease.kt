package local.androidrelay.companion.relay

internal class IndependentPresentationLease(private val invalidated: () -> Unit) {
    var epoch = 0L; private set
    private var reported = false
    fun invalidate() { epoch++; reported = false; invalidated() }
    fun admit(ticket: Long): Boolean {
        if (ticket != epoch || reported) return false
        reported = true; return true
    }
}
