package local.androidrelay.companion.maccontrol

data class MacMediaInput(val playerID: String, val revision: String, val operation: String, val position: Double? = null) {
    fun valid(): Boolean = playerID in PLAYERS && revision.matches(Regex("[0-9a-f]{64}")) &&
        operation in setOf("play", "pause", "next", "previous", "seek") &&
        if (operation == "seek") position != null && position.isFinite() && position in 0.0..604800.0 else position == null
    companion object { val PLAYERS = setOf("com.apple.Music", "com.spotify.client") }
}
data class MacMediaPlayer(val id: String, val name: String, val revision: String?, val title: String?, val artist: String?,
    val playing: Boolean?, val position: Double?, val duration: Double?, val error: MacControlRemoteError?) {
    fun valid(): Boolean = id in MacMediaInput.PLAYERS && name.toByteArray(Charsets.UTF_8).size <= 96 &&
        (title?.toByteArray(Charsets.UTF_8)?.size ?: 0) <= 256 && (artist?.toByteArray(Charsets.UTF_8)?.size ?: 0) <= 256 &&
        (revision == null || revision.matches(Regex("[0-9a-f]{64}"))) &&
        (duration == null || duration.isFinite() && duration in 0.0..604800.0) &&
        (position == null || position.isFinite() && position >= 0 && position <= (duration ?: 604800.0)) &&
        (error != null || revision != null && playing != null && position != null && duration != null)
}
