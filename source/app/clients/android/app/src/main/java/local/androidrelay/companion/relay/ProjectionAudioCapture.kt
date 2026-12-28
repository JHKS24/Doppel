package local.androidrelay.companion.relay

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.os.Handler
import android.os.Looper
import java.io.Closeable
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.CancellationException

internal class ProjectionAudioCapture(private val projection: MediaProjection, ended: () -> Unit) : Closeable {
    private val callback = object : MediaProjection.Callback() {
        override fun onStop() = ended()
    }
    private var record: AudioRecord? = null
    private var encoder: MediaCodec? = null
    private var closed = false
    private var reading = false
    private var channels = 2
    private var frames = 0L
    private val info = MediaCodec.BufferInfo()

    @android.annotation.SuppressLint("MissingPermission")
    @Synchronized fun prepare(channels: Int) {
        check(!closed) { "cancelled" }
        this.channels = channels
        projection.registerCallback(callback, Handler(Looper.getMainLooper()))
        val channelMask = if (channels == 1) AudioFormat.CHANNEL_IN_MONO else AudioFormat.CHANNEL_IN_STEREO
        val configuration = AudioPlaybackCaptureConfiguration.Builder(projection)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build()
        record = AudioRecord.Builder().setAudioPlaybackCaptureConfig(configuration)
            .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(48000).setChannelMask(channelMask).build())
            .setBufferSizeInBytes(maxOf(19200, AudioRecord.getMinBufferSize(48000, channelMask, AudioFormat.ENCODING_PCM_16BIT)))
            .build()
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        encoder = codec
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, 48000, channels).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 128000)
        }
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        record!!.startRecording()
    }

    fun read(bytes: ByteArray): Int {
        synchronized(this) {
            if (closed) throw CancellationException()
            reading = true
        }
        try { return encode(bytes) } finally {
            synchronized(this) {
                reading = false
                if (closed) release()
            }
        }
    }

    private fun encode(bytes: ByteArray): Int {
        val codec = encoder!!
        val input = codec.dequeueInputBuffer(10000)
        if (input >= 0) {
            val buffer = codec.getInputBuffer(input)!!
            buffer.clear()
            val count = record!!.read(buffer, minOf(buffer.capacity(), 960 * channels * 2), AudioRecord.READ_BLOCKING)
            if (count < 0) throw IOException("audio_read_failed")
            codec.queueInputBuffer(input, 0, count, frames * 1_000_000 / 48000, 0)
            frames += count / (channels * 2)
        }
        val output = codec.dequeueOutputBuffer(info, 10000)
        if (output < 0) return 0
        try {
            if (info.size == 0) return 0
            val buffer = codec.getOutputBuffer(output)!!
            buffer.position(info.offset); buffer.limit(info.offset + info.size)
            val pts = if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) 1L shl 62 else info.presentationTimeUs
            ByteBuffer.wrap(bytes).putLong(pts).putInt(info.size).put(buffer)
            return 12 + info.size
        } finally { codec.releaseOutputBuffer(output, false) }
    }

    @Synchronized override fun close() {
        if (closed) return
        closed = true
        projection.unregisterCallback(callback)
        try { record?.stop() } finally { if (!reading) release() }
    }

    private fun release() {
        record?.release(); encoder?.release()
        record = null; encoder = null
    }
}
