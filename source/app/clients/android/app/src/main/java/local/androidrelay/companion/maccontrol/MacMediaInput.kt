package local.androidrelay.companion.maccontrol

data class MacMediaInput(val playerID: String, val revision: String, val operation: String, val position: Double? = null) {
    fun valid(): Boolean = acceptsPlayerID(playerID) && revision.matches(Regex("[0-9a-f]{64}")) &&
        operation in OPERATIONS &&
        if (operation == "seek") position != null && position.isFinite() && position in 0.0..604800.0 else position == null
    companion object {
        val PLAYERS = setOf("com.apple.Music", "com.spotify.client")
        val OPERATIONS = setOf("play", "pause", "next", "previous", "seek")
        private val component = Regex("[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?")
        fun acceptsPlayerID(id: String) = id.length <= 255 && '.' in id && id.split('.').all(component::matches)
    }
}
data class MacMediaPlayer(val id: String, val name: String, val revision: String?, val title: String?, val artist: String?,
    val playing: Boolean?, val position: Double?, val duration: Double?, val error: MacControlRemoteError?,
    val commands: List<String>? = null, val playbackRate: Double? = null, val artwork: MacMediaArtwork? = null) {
    override fun toString() = "MacMediaPlayer($id)"

    fun supports(operation: String): Boolean = error == null && operation in MacMediaInput.OPERATIONS &&
        (commands?.contains(operation) ?: (id in MacMediaInput.PLAYERS)) &&
        (operation != "seek" || (duration ?: 0.0) > 0)

    private fun validCommands(): Boolean {
        if (commands == null) return id in MacMediaInput.PLAYERS && playbackRate == null
        return error == null && name.isNotEmpty() && commands.size <= MacMediaInput.OPERATIONS.size &&
            commands.toSet().size == commands.size && commands.all(::supports) &&
            (id !in MacMediaInput.PLAYERS || commands.isEmpty()) &&
            (playbackRate == null || playbackRate.isFinite() && playbackRate in 0.0..16.0)
    }

    fun valid(): Boolean = MacMediaInput.acceptsPlayerID(id) && validCommands() && name.toByteArray(Charsets.UTF_8).size <= 96 &&
        (artwork == null || error == null) &&
        (title?.toByteArray(Charsets.UTF_8)?.size ?: 0) <= 256 && (artist?.toByteArray(Charsets.UTF_8)?.size ?: 0) <= 256 &&
        (revision == null || revision.matches(Regex("[0-9a-f]{64}"))) &&
        (duration == null || duration.isFinite() && duration in 0.0..604800.0) &&
        (position == null || position.isFinite() && position >= 0 && position <= (duration ?: 604800.0)) &&
        (error != null || revision != null && playing != null && position != null && duration != null)
}
