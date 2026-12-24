package local.androidrelay.companion.relay

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.InputStream
import java.io.OutputStream

internal class GatewayEncoderControl(input: InputStream, output: OutputStream, private val ceiling: Int) {
    class Rejected : IllegalStateException("unavailable")
    private val input = DataInputStream(input)
    private val output = DataOutputStream(output)
    fun apply(bitrate: Int): Int {
        require(bitrate in 64000..ceiling) { "invalid" }
        output.writeInt(bitrate); output.flush()
        val admitted = input.readInt()
        if (admitted == 0) throw Rejected()
        check(admitted == bitrate) { "invalid" }
        return admitted
    }
    fun applySize(bitrate: Int, maxSize: Int): Int {
        require(bitrate in 64000..ceiling && maxSize in 320..2560) { "invalid" }
        output.writeInt(PROFILE_MAGIC); output.writeInt(bitrate); output.writeInt(maxSize); output.flush()
        val admittedBitrate = input.readInt()
        val admitted = input.readInt()
        if (admittedBitrate == 0 && admitted == 0) throw Rejected()
        check(admittedBitrate == bitrate && admitted == maxSize) { "invalid" }
        return admitted
    }
    fun requestKeyFrame(): Boolean {
        output.writeInt(SYNC_MAGIC); output.flush()
        val result = input.readInt()
        check(result in 0..1) { "invalid" }
        return result == 1
    }
    companion object {
        const val PROFILE_MAGIC = -1381192497
        const val SYNC_MAGIC = -1381192498
    }

}
