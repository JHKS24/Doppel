package local.androidrelay.companion.clipboard

import android.content.AttributionSource
import android.net.Uri
import android.os.Binder
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.Process
import java.io.File

object ShellClipboardImage {
    fun snapshot(uri: Uri): ParcelFileDescriptor {
        if (android.os.Build.VERSION.SDK_INT < 31) error("unsupported_shell")
        check(Process.myUid() == 2000) { "unsupported_shell" }
        require(uri.scheme == "content")
        val authority = requireNotNull(uri.authority)
        require('@' !in authority || authority.startsWith("0@")) { "different_user" }
        val cleanAuthority = authority.removePrefix("0@")
        val cleanURI = uri.buildUpon().encodedAuthority(cleanAuthority).build()
        val identity = Binder.clearCallingIdentity()
        val token = Binder()
        var acquired = false
        var manager: Any? = null
        try {
            manager = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null)
            val holder = manager.javaClass.getMethod("getContentProviderExternal", String::class.java,
                Int::class.javaPrimitiveType, IBinder::class.java, String::class.java)
                .invoke(manager, cleanAuthority, 0, token, "android-relay-clipboard") ?: error("provider_missing")
            acquired = true
            val provider = holder.javaClass.getField("provider").get(holder)
            val attribution = AttributionSource.Builder(Process.myUid()).setPackageName("com.android.shell").build()
            val open = provider.javaClass.methods.first {
                it.name == "openFile" && it.parameterTypes.size == 4
                    && it.parameterTypes.first().name == "android.content.AttributionSource"
            }.apply { isAccessible = true }
            val descriptor = open.invoke(provider, attribution, cleanURI, "r", null) as? ParcelFileDescriptor
                ?: error("image_unavailable")
            val bytes = ParcelFileDescriptor.AutoCloseInputStream(descriptor).use(BoundedImageBytes::read)
            val temporary = File.createTempFile("androidrelay-clipboard-", ".img", File("/data/local/tmp"))
            try {
                temporary.setReadable(false, false); temporary.setWritable(false, false)
                check(temporary.setReadable(true, true) && temporary.setWritable(true, true))
                temporary.outputStream().use { it.write(bytes); it.fd.sync() }
                return ParcelFileDescriptor.open(temporary, ParcelFileDescriptor.MODE_READ_ONLY)
            } finally { temporary.delete() }
        } finally {
            if (acquired && manager != null) runCatching {
                manager.javaClass.getMethod("removeContentProviderExternalAsUser", String::class.java,
                    IBinder::class.java, Int::class.javaPrimitiveType).invoke(manager, cleanAuthority, token, 0)
            }
            Binder.restoreCallingIdentity(identity)
        }
    }
}
