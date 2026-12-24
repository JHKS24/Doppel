package local.androidrelay.companion.maccontrol

import kotlin.math.*

object MacFindSamples {
    const val RATE = 48_000
    const val PERIOD_MS = 1_600
    const val PREVIEW_GAIN = 0.2f

    fun mono(tone: MacFindTone): FloatArray {
        val samples = DoubleArray(RATE * PERIOD_MS / 1000)
        fun note(offset: Double, frequency: Double, duration: Double, gain: Double = 1.0,
                 to: Double = frequency, triangle: Boolean = false) {
            val start = (offset * RATE).roundToInt()
            val end = min(samples.size, start + ((duration + 0.02) * RATE).roundToInt())
            val ramp = duration * 0.9
            val slope = ln(to / frequency) / ramp
            val peak = 0.012
            val attack = ln(gain / 0.0001) / peak
            val decay = ln(0.0001 / gain) / (duration - peak)
            for (i in start until end) {
                val t = (i - start).toDouble() / RATE
                val cycles = if (slope == 0.0) frequency * t else
                    frequency * expm1(slope * min(ramp, t)) / slope + to * max(0.0, t - ramp)
                val wave = sin(2 * PI * cycles)
                val amplitude = if (t < peak) 0.0001 * exp(attack * t) else gain * exp(decay * (min(duration, t) - peak))
                samples[i] += amplitude * if (triangle) 2 / PI * asin(wave) else wave
            }
        }
        when (tone) {
            MacFindTone.BELL -> listOf(1318.5, 1760.0).forEachIndexed { n, hz ->
                val t = n * 0.22
                note(t, hz, 0.9)
                note(t, hz * 2.76, 0.4, gain = 0.35)
                note(t, hz * 5.4, 0.18, gain = 0.15)
            }
            MacFindTone.DROP -> repeat(3) { n -> note(n * 0.17, 620.0 + n * 160, 0.15, to = 1500.0 + n * 260) }
            MacFindTone.SIGNAL -> listOf(0.0, 0.16, 0.32).forEach { note(it, 2093.0, 0.11, gain = 0.9, triangle = true) }
            MacFindTone.WHISTLE -> {
                note(0.0, 1250.0, 0.32, gain = 0.9, to = 2250.0)
                note(0.36, 2250.0, 0.42, gain = 0.9, to = 1350.0)
            }
        }
        val divisor = samples.fold(1.0) { peak, value -> max(peak, abs(value)) }
        return FloatArray(samples.size) { (samples[it] / divisor).toFloat() }
    }

    fun preview(tone: MacFindTone): FloatArray {
        val source = mono(tone)
        return FloatArray(source.size * 2) { source[it % source.size] * PREVIEW_GAIN }
    }
}
