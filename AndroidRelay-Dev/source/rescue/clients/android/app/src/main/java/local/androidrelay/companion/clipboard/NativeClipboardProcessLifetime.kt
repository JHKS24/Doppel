package local.androidrelay.companion.clipboard

import java.io.InputStream
import java.io.OutputStream

internal class NativeClipboardProcessLifetime(
    private val detached: Boolean,
    private val input: InputStream,
    private val output: OutputStream,
    private val detach: () -> OutputStream,
    private val awaitOwner: () -> Unit,
) {
    private fun ready(stream: OutputStream) {
        stream.write("{\"clipboardReady\":true}\n".toByteArray(Charsets.US_ASCII))
        stream.flush()
    }
    fun run(attach: () -> Unit) {
        if (detached) {
            detach().use { privateReady -> attach(); ready(privateReady) }
            awaitOwner()
        } else {
            attach()
            ready(output)
            while (input.read() != -1) {  }
        }
    }
}
