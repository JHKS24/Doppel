package local.androidrelay.companion.product.v4

import android.graphics.Bitmap
import local.androidrelay.companion.maccontrol.MacArtworkSize
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacMediaArtwork
import local.androidrelay.companion.maccontrol.MacMediaPlayer

internal class V4CoverNotes {
    private val notes = object : LinkedHashMap<V4SongMark, MacMediaArtwork>(KEPT, .75f, true) {
        override fun removeEldestEntry(eldest: Map.Entry<V4SongMark, MacMediaArtwork>) = size > KEPT
    }

    fun of(player: MacMediaPlayer): MacMediaArtwork? {
        val mark = V4SongMark(player.id, player.revision)
        player.artwork?.let { notes[mark] = it }
        return notes[mark]
    }

    private companion object { const val KEPT = 8 }
}

internal object V4Covers {
    private val notes = V4CoverNotes()

    fun of(player: MacMediaPlayer): Bitmap? = notes.of(player)?.let { MacControlClient.artwork(it.id) }

    fun coming(player: MacMediaPlayer): Boolean = player.artwork?.pixels == MacArtworkSize.HOME.pixels
}
