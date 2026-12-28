package local.androidrelay.companion.messages

import android.app.AppOpsManager
import android.content.Context
import android.os.Build
import android.os.Process
import android.provider.Telephony

internal enum class ChatVisibility(val wire: String) {
    SHOWN("shown"), ALLOWED("allowed"), HIDDEN("hidden");

    companion object {
        const val GOOGLE = "com.google.android.apps.messaging"
        const val SAMSUNG = "com.samsung.android.messaging"
        const val RESTRICTED_SDK = 37
        private const val OP = "android:read_restricted_messages"

        fun of(app: String?, sdk: Int, store: Boolean, allowed: Boolean?): ChatVisibility? = when {
            app == SAMSUNG && store -> SHOWN
            app == GOOGLE && sdk >= RESTRICTED_SDK && allowed != null -> if (allowed) ALLOWED else HIDDEN
            else -> null
        }

        fun read(context: Context): ChatVisibility? = try {
            of(Telephony.Sms.getDefaultSmsPackage(context), Build.VERSION.SDK_INT, ChatStoreReader.installed(context), allowed(context))
        } catch (_: RuntimeException) { null }

        private fun allowed(context: Context): Boolean? = if (Build.VERSION.SDK_INT < RESTRICTED_SDK) null else try {
            context.getSystemService(AppOpsManager::class.java)
                .unsafeCheckOpNoThrow(OP, Process.myUid(), context.packageName) == AppOpsManager.MODE_ALLOWED
        } catch (_: IllegalArgumentException) { null }
    }
}
