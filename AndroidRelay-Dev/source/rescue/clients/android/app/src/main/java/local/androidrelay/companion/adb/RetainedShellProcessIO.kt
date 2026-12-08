package local.androidrelay.companion.adb

import android.system.Os
import android.system.OsConstants
import android.annotation.TargetApi
import java.io.FileDescriptor
import java.io.FileOutputStream
import java.io.OutputStream

internal object RetainedShellProcessIO {
    fun childOutput(operation: Int, stdout: OutputStream, bytes: ByteArray, count: Int) {
        if (operation != RetainedShellProtocol.CLIPBOARD) { stdout.write(bytes, 0, count); stdout.flush() }
    }
    @TargetApi(30)
    fun detach(): OutputStream {
        val ready = Os.dup(FileDescriptor.out)
        try {
            Os.fcntlInt(ready, OsConstants.F_SETFD, OsConstants.FD_CLOEXEC)
            val sink = Os.open("/dev/null", OsConstants.O_RDWR or OsConstants.O_CLOEXEC, 0)
            try {
                Os.dup2(sink, 0); Os.dup2(sink, 1); Os.dup2(sink, 2)
            } finally { Os.close(sink) }
            return FileOutputStream(ready)
        } catch (error: Exception) { Os.close(ready); throw error }
    }
    fun acknowledge(ready: OutputStream) {
        ready.use { it.write("{\"shellBrokerReady\":true}".toByteArray(Charsets.US_ASCII)); it.flush() }
    }
}
