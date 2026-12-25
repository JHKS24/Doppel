package local.androidrelay.companion.sharing

object RecentPhotoTimeline {
    const val THIRTY_DAYS = 30L * 24 * 60 * 60 * 1_000
    fun timestamp(takenMilliseconds: Long, addedSeconds: Long): Long =
        if (takenMilliseconds > 0) takenMilliseconds else addedSeconds.coerceAtLeast(0) * 1_000
    fun includes(timestamp: Long, range: String, now: Long): Boolean =
        range == "all" || timestamp in (now - THIRTY_DAYS)..now
}
