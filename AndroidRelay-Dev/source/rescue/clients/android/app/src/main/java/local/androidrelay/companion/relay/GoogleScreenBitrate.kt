package local.androidrelay.companion.relay

import org.webrtc.RtpParameters

internal object GoogleScreenBitrate {
    fun apply(value: Int, encodings: List<RtpParameters.Encoding>, commit: () -> Boolean,
              transport: (Int?, Int?, Int?) -> Boolean) {
        require(value in 2_000_000..20_000_000) { "invalid" }
        val raising = encodings.any { value > (it.maxBitrateBps ?: value) }
        encodings.forEach { it.maxBitrateBps = value }
        check(commit()) { "unavailable" }
        check(transport(null, if (raising) value else null, value)) { "unavailable" }
    }
}
