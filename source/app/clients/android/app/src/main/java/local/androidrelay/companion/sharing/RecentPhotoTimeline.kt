package local.androidrelay.companion.sharing

object RecentPhotoTimeline {
    const val THIRTY_DAYS = 30L * 24 * 60 * 60 * 1_000
    fun timestamp(takenMilliseconds: Long, addedSeconds: Long): Long =
        if (takenMilliseconds > 0) takenMilliseconds else addedSeconds.coerceAtLeast(0) * 1_000
    fun includes(timestamp: Long, period: LongRange?): Boolean = period == null || timestamp in period

    fun accepts(range: String): Boolean = range == "all" || range == "30d" || dates(range) != null

    fun period(range: String, now: Long): LongRange? = when (range) {
        "all" -> null
        "30d" -> (now - THIRTY_DAYS)..now
        else -> requireNotNull(dates(range)) { "invalid" }
    }

    private fun dates(range: String): LongRange? {
        val (from, to) = Regex("([0-9]{1,15})-([0-9]{1,15})").matchEntire(range)?.destructured ?: return null
        return (from.toLong()..to.toLong()).takeIf { !it.isEmpty() }
    }
}
