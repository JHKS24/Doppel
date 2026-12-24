package local.androidrelay.companion.maccontrol

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

internal sealed interface MacFindClip {
    class Samples(val pcm: FloatArray) : MacFindClip
    class Recording(val file: File) : MacFindClip
}

internal interface MacFindPlayback {
    fun start(clip: MacFindClip, finished: (Boolean) -> Unit)
    fun stop()
}

internal class MacFindPreview(
    private val scope: CoroutineScope,
    private val load: suspend (String) -> MacFindClip,
    private val player: MacFindPlayback,
    private val changed: () -> Unit,
    private val failed: () -> Unit,
) {
    private var preparing: Job? = null
    private var generation = 0
    var playing: String? = null
        private set

    fun toggle(id: String) {
        val again = playing == id
        stop()
        if (again) return
        val request = generation
        playing = id
        changed()
        fun done(success: Boolean) {
            if (generation != request) return
            stop()
            if (!success) failed()
        }
        val task = scope.launch(start = CoroutineStart.LAZY) {
            try {
                val clip = load(id)
                if (generation == request) player.start(clip, ::done)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                done(false)
            }
        }
        preparing = task
        task.start()
    }

    fun stop() {
        generation++
        preparing?.cancel()
        preparing = null
        if (playing == null) return
        playing = null
        player.stop()
        changed()
    }
}

internal class MacFindMediaPlayback(context: Context) : MacFindPlayback {
    private val audio = context.applicationContext.getSystemService(AudioManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
    private var focus: AudioFocusRequest? = null
    private var track: AudioTrack? = null
    private var recording: MediaPlayer? = null

    private fun focus(finished: (Boolean) -> Unit) {
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(attributes)
            .setWillPauseWhenDucked(true)
            .setOnAudioFocusChangeListener({ change -> if (change < 0) finished(true) }, main)
            .build()
        check(audio.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
        focus = request
    }

    override fun start(clip: MacFindClip, finished: (Boolean) -> Unit) {
        when (clip) {
            is MacFindClip.Samples -> {
                val samples = clip.pcm
                val format = AudioFormat.Builder().setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setSampleRate(MacFindSamples.RATE).setEncoding(AudioFormat.ENCODING_PCM_FLOAT).build()
                val player = AudioTrack.Builder().setAudioAttributes(attributes).setAudioFormat(format)
                    .setTransferMode(AudioTrack.MODE_STATIC).setBufferSizeInBytes(samples.size * Float.SIZE_BYTES).build()
                track = player
                check(player.write(samples, 0, samples.size, AudioTrack.WRITE_BLOCKING) == samples.size)
                player.setPlaybackPositionUpdateListener(object : AudioTrack.OnPlaybackPositionUpdateListener {
                    override fun onMarkerReached(track: AudioTrack) = finished(true)
                    override fun onPeriodicNotification(track: AudioTrack) = Unit
                }, main)
                check(player.setNotificationMarkerPosition(samples.size) == AudioTrack.SUCCESS)
                focus(finished)
                player.play()
                main.postDelayed({ if (track === player) finished(true) }, MacFindSamples.PERIOD_MS * 2L + 250)
            }
            is MacFindClip.Recording -> {
                val player = MediaPlayer()
                recording = player
                var count = 0
                player.setAudioAttributes(attributes)
                player.setDataSource(clip.file.path)
                player.setVolume(MacFindSamples.PREVIEW_GAIN, MacFindSamples.PREVIEW_GAIN)
                player.setOnPreparedListener {
                    if (recording === it) {
                        runCatching { focus(finished); it.start() }.onFailure { finished(false) }
                    }
                }
                player.setOnCompletionListener {
                    if (recording === it) {
                        if (++count == 2) finished(true)
                        else runCatching { it.start() }.onFailure { finished(false) }
                    }
                }
                player.setOnErrorListener { _, _, _ -> finished(false); true }
                player.prepareAsync()
            }
        }
    }

    override fun stop() {
        track?.let { current ->
            track = null
            runCatching { current.pause() }
            current.release()
        }
        recording?.let { current ->
            recording = null
            current.release()
        }
        focus?.let { audio.abandonAudioFocusRequest(it) }
        focus = null
        main.removeCallbacksAndMessages(null)
    }
}
