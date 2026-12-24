package local.androidrelay.companion.helper

internal class HelperExchangeSchedule(private val elapsed: () -> Long) {
    @Volatile var settledMonths = mutableSetOf<String>()
        private set
    private var settled: String? = null
    private var attempted: String? = null
    private var failures = 0
    private var notBefore = 0L

    @Synchronized fun due(peerDigest: String): Boolean {
        if (peerDigest == settled) return false
        if (failures > 0 && peerDigest == attempted && elapsed() < notBefore) return false
        attempted = peerDigest
        return true
    }

    @Synchronized fun settle(peerDigest: String) { settled = peerDigest }

    @Synchronized fun succeeded() { failures = 0; notBefore = 0 }

    @Synchronized fun failed() {
        settled = null
        notBefore = elapsed() + minOf(FIRST_WAIT_MS shl minOf(failures, 6), LONGEST_WAIT_MS)
        failures++
    }

    @Synchronized fun connected() { attempted = null; failures = 0; notBefore = 0; settledMonths = mutableSetOf() }

    companion object {
        const val FIRST_WAIT_MS = 60_000L
        const val LONGEST_WAIT_MS = 3_600_000L
    }
}

internal enum class HelperExchangeFailure(val code: Long) {
    NO_REPLY(962_000_001L),
    OTHER_MAC(962_000_002L),
    FORMAT(962_000_003L),
    SIZE(962_000_004L),
    STORE(962_000_005L),
    LEDGER(962_000_006L),
    OTHER(962_000_007L);

    companion object {
        fun of(error: Exception): HelperExchangeFailure = when ((error as? HelperFailure)?.code) {
            HelperError.UNAVAILABLE, HelperError.OFFLINE, HelperError.DEADLINE -> NO_REPLY
            HelperError.WRONG_PEER -> OTHER_MAC
            HelperError.INVALID, HelperError.PROTOCOL_MISMATCH, HelperError.UNSUPPORTED -> FORMAT
            HelperError.TOO_LARGE, HelperError.RESPONSE_TOO_LARGE -> SIZE
            HelperError.STORE_ERROR -> STORE
            HelperError.CORRUPT_STORE -> LEDGER
            null -> if (error is IllegalArgumentException || error is org.json.JSONException) FORMAT else OTHER
            else -> OTHER
        }
    }
}
