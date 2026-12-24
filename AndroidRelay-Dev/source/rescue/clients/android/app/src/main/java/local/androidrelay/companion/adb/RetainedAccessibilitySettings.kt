package local.androidrelay.companion.adb

import android.Manifest
import android.content.pm.PackageManager
import local.androidrelay.companion.product.AccessibilityRebindPlan

internal object RetainedAccessibilitySettings {
    fun write(ownerUid: Int, before: String, after: String): Boolean {
        val allowed = RetainedSelfUpdateInstaller.context().checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) ==
            PackageManager.PERMISSION_GRANTED
        val user = (ownerUid / 100000).toString()
        fun command(operation: String, value: String? = null): String {
            val arguments = mutableListOf("/system/bin/settings", "--user", user, operation, "secure", "enabled_accessibility_services")
            if (value != null) arguments.add(value)
            val process = ProcessBuilder(arguments).redirectErrorStream(true).start()
            val output = process.inputStream.bufferedReader().use { it.readText() }
            check(process.waitFor() == 0) { "settings_write" }
            return output.trim()
        }
        fun read() = command("get").let { if (it == "null") "" else it }
        return AccessibilityRebindPlan.writeOwned(before, after, allowed, ::read) {
            check(command("put", it).isEmpty()) { "settings_write" }
            AccessibilityRebindPlan.equivalent(read(), it)
        }
    }
}
