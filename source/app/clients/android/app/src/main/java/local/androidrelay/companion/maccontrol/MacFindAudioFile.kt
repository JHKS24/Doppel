package local.androidrelay.companion.maccontrol

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.SystemClock
import android.provider.OpenableColumns
import local.androidrelay.companion.UiText
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.roundToInt

internal class MacFindMono {
    private val pcm = ShortArray(MacFindSamples.RATE * 20)
    private var previous = 0.0
    private var phase = 0
    private var audible = false
    private var count = 0
    val full get() = count == pcm.size

    fun append(bytes: ByteBuffer, rate: Int, channels: Int, encoding: Int) {
        require(rate in 1..384_000 && channels in 1..32)
        val width = when (encoding) {
            AudioFormat.ENCODING_PCM_8BIT -> 1
            AudioFormat.ENCODING_PCM_16BIT -> 2
            AudioFormat.ENCODING_PCM_24BIT_PACKED -> 3
            AudioFormat.ENCODING_PCM_FLOAT, AudioFormat.ENCODING_PCM_32BIT -> 4
            else -> error("pcm")
        }
        bytes.order(ByteOrder.LITTLE_ENDIAN)
        require(bytes.remaining() % (channels * width) == 0)
        while (bytes.hasRemaining() && !full) {
            var total = 0.0
            repeat(channels) {
                total += when (encoding) {
                    AudioFormat.ENCODING_PCM_8BIT -> ((bytes.get().toInt() and 255) - 128) * 256.0
                    AudioFormat.ENCODING_PCM_16BIT -> bytes.short.toDouble()
                    AudioFormat.ENCODING_PCM_FLOAT -> bytes.float.coerceIn(-1f, 1f) * 32768.0
                    AudioFormat.ENCODING_PCM_32BIT -> bytes.int / 65536.0
                    else -> {
                        val low = bytes.get().toInt() and 255
                        bytes.short + low / 256.0
                    }
                }
            }
            val sample = total / channels
            require(sample.isFinite())
            if (count == 0) previous = sample
            phase += MacFindSamples.RATE
            while (phase >= rate && !full) {
                phase -= rate
                val value = (sample + (previous - sample) * phase / MacFindSamples.RATE).roundToInt().coerceIn(-32768, 32767)
                if (abs(value) > 3) audible = true
                pcm[count++] = value.toShort()
            }
            previous = sample
        }
    }

    fun finish(): ShortArray {
        require(audible)
        return if (full) pcm else pcm.copyOf(count)
    }
}

internal object MacFindAudioFile {
    private const val RATE = MacFindSamples.RATE
    private const val EOS = MediaCodec.BUFFER_FLAG_END_OF_STREAM
    private const val WAIT_US = 10_000L

    fun prepare(context: Context, source: Uri): MacFindInput {
        require(source.scheme == "content")
        val name = context.contentResolver.query(source, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(it.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME)) else null
        }
        val file = File.createTempFile("find-", ".m4a", context.cacheDir)
        try {
            val pcm = decode(context, source)
            encode(pcm, file)
            require(file.length() in 1..MacFindContract.MAX_BYTES.toLong())
            return importedSound(name, file.readBytes())
        } finally {
            file.delete()
        }
    }

    fun importedSound(name: String?, audio: ByteArray) = MacFindInput(
        MacFindInput.Operation.ADD,
        name = name?.filterNot { it.isISOControl() || it.category == CharCategory.FORMAT }
            ?.takeIf(MacFindContract::name) ?: UiText.text("소리") + ".m4a",
        audio = audio
    )

    private fun MacFindMono.append(bytes: ByteBuffer, format: MediaFormat) {
        append(bytes, format.getInteger(MediaFormat.KEY_SAMPLE_RATE),
            format.getInteger(MediaFormat.KEY_CHANNEL_COUNT),
            format.getInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT))
    }

    private fun decode(context: Context, source: Uri): ShortArray {
        val input = MediaExtractor()
        try {
            input.setDataSource(context, source, null)
            val track = (0 until input.trackCount).first {
                input.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            }
            input.selectTrack(track)
            val format = input.getTrackFormat(track)
            val mime = checkNotNull(format.getString(MediaFormat.KEY_MIME))
            val mono = MacFindMono()
            if (mime == MediaFormat.MIMETYPE_AUDIO_RAW) {
                var buffer = ByteBuffer.allocateDirect(65536)
                while (!mono.full && input.sampleTime >= 0 && !Thread.currentThread().isInterrupted) {
                    val size = input.sampleSize
                    require(size in 1..4_194_304L)
                    if (size > buffer.capacity()) buffer = ByteBuffer.allocateDirect(size.toInt())
                    buffer.clear()
                    val length = input.readSampleData(buffer, 0)
                    if (length <= 0) break
                    buffer.position(0).limit(length)
                    mono.append(buffer, format)
                    if (!input.advance()) break
                }
            } else {
                process(MediaCodec.createDecoderByType(mime), format, false, input = { buffer ->
                    val length = input.readSampleData(buffer, 0)
                    if (length < 0) null else {
                        val time = input.sampleTime
                        input.advance()
                        length to time
                    }
                }, output = { bytes, _, decoded ->
                    mono.append(bytes, decoded)
                    !mono.full
                })
            }
            return mono.finish()
        } finally {
            input.release()
        }
    }

    private fun encode(samples: ShortArray, file: File) {
        val codecType = MediaFormat.MIMETYPE_AUDIO_AAC
        val format = MediaFormat.createAudioFormat(codecType, RATE, 1).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 64_000)
        }
        val muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var track = -1
        var index = 0
        try {
            process(MediaCodec.createEncoderByType(codecType), format, true, input = { buffer ->
                if (index >= samples.size) null else {
                    val n = minOf(buffer.remaining() / 2, samples.size - index)
                    require(n > 0)
                    val time = index * 1_000_000L / RATE
                    buffer.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().put(samples, index, n)
                    index += n
                    2 * n to time
                }
            }, output = { bytes, info, encoded ->
                if (track < 0) {
                    track = muxer.addTrack(encoded)
                    muxer.start()
                }
                muxer.writeSampleData(track, bytes, info)
                true
            })
            require(track >= 0)
            muxer.stop()
        } finally {
            muxer.release()
        }
    }

    private fun process(codec: MediaCodec, format: MediaFormat, encoding: Boolean, input: (ByteBuffer) -> Pair<Int, Long>?,
                        output: (ByteBuffer, MediaCodec.BufferInfo, MediaFormat) -> Boolean) {
        try {
            codec.configure(format, null, null, if (encoding) MediaCodec.CONFIGURE_FLAG_ENCODE else 0)
            codec.start()
            val info = MediaCodec.BufferInfo()
            var ended = false
            var lastProgress = SystemClock.elapsedRealtime()
            while (true) {
                check(!Thread.currentThread().isInterrupted && SystemClock.elapsedRealtime() - lastProgress < 10_000)
                if (!ended) {
                    val id = codec.dequeueInputBuffer(WAIT_US)
                    if (id >= 0) {
                        val data = input(checkNotNull(codec.getInputBuffer(id)))
                        ended = data == null
                        codec.queueInputBuffer(id, 0, data?.first ?: 0, data?.second ?: 0, if (ended) EOS else 0)
                        lastProgress = SystemClock.elapsedRealtime()
                    }
                }
                val id = codec.dequeueOutputBuffer(info, if (ended) WAIT_US else 0L)
                if (id < 0) continue
                try {
                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                        val bytes = checkNotNull(codec.getOutputBuffer(id))
                        bytes.position(info.offset).limit(info.offset + info.size)
                        if (!output(bytes, info, codec.outputFormat)) return
                    }
                    if (info.flags and EOS != 0) return
                    lastProgress = SystemClock.elapsedRealtime()
                } finally {
                    codec.releaseOutputBuffer(id, false)
                }
            }
        } finally {
            codec.release()
        }
    }
}
