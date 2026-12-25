package local.androidrelay.companion.product

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import org.json.JSONArray
import org.json.JSONObject

object ProductApps {
    internal class Entry(val packageName: String, val revision: String, val system: Boolean, val label: () -> String)

    private var processCacheReady = false
    @Synchronized fun invalidate() { processCacheReady = false }
    @Synchronized @Suppress("DEPRECATION") fun list(context: Context, force: Boolean = false): JSONObject {
        if (force) invalidate()
        val locale = locale(context)
        val saved = saved(context, locale)
        if (processCacheReady && saved != null) runCatching { return JSONObject(saved) }
        val manager = context.packageManager
        val entries = launchers(manager).distinctBy { it.activityInfo.packageName }.map { launcher ->
            val info = launcher.activityInfo.applicationInfo
            val pkg = launcher.activityInfo.packageName
            val system = info.flags and ApplicationInfo.FLAG_SYSTEM != 0
            Entry(pkg, revision(manager, launcher), system) { AppFiles.read { manager.getApplicationLabel(info).toString() } }
        }
        val result = inventory(entries, saved)
        processCacheReady = true
        prefs(context).edit().putString("locale", locale).putString("list", result.toString()).apply()
        return result
    }

    fun name(context: Context, pkg: String, label: () -> String): String {
        val revision = runCatching { launchers(context.packageManager, pkg).firstOrNull()?.let { revision(context.packageManager, it) } }.getOrNull()
        return name(saved(context, locale(context)), pkg, revision, label)
    }

    internal fun name(saved: String?, pkg: String, revision: String?, label: () -> String): String =
        revision?.let { names(saved)[pkg to it] } ?: label()

    private fun prefs(context: Context) = context.getSharedPreferences("launcher_cache", Context.MODE_PRIVATE)

    private fun locale(context: Context) = context.resources.configuration.locales.toLanguageTags()

    private fun saved(context: Context, locale: String): String? =
        prefs(context).takeIf { it.getString("locale", null) == locale }?.getString("list", null)

    private fun revision(manager: PackageManager, launcher: ResolveInfo): String {
        val updated = try { manager.getPackageInfo(launcher.activityInfo.packageName, 0).lastUpdateTime }
            catch (_: PackageManager.NameNotFoundException) { 0L }
        return iconRevision(updated, launcher.activityInfo.name, launcher.iconResource).toString()
    }

    internal fun inventory(entries: List<Entry>, saved: String?): JSONObject {
        val names = names(saved)
        val items = entries.map { it to (names[it.packageName to it.revision] ?: it.label().take(200)) }
            .sortedWith(compareBy<Pair<Entry, String>> { it.first.system }.thenBy { it.second.lowercase() })
        return JSONObject().put("applications", JSONArray(items.map { (entry, name) ->
            JSONObject().put("packageName", entry.packageName).put("name", name).put("isSystem", entry.system)
                .put("iconRevision", entry.revision)
        }))
    }

    @Volatile private var savedNames: Pair<String, Map<Pair<String, String>, String>>? = null
    private fun names(saved: String?): Map<Pair<String, String>, String> = if (saved == null) emptyMap() else
        savedNames?.takeIf { it.first == saved }?.second ?: readNames(saved).also { savedNames = saved to it }

    private fun readNames(saved: String) = runCatching {
        val applications = JSONObject(saved).getJSONArray("applications")
        (0 until applications.length()).map(applications::getJSONObject)
            .filter { it.getString("name") != it.getString("packageName") }
            .associate { (it.getString("packageName") to it.getString("iconRevision")) to it.getString("name") }
    }.getOrDefault(emptyMap())

    @Suppress("DEPRECATION")
    internal fun launchers(manager: PackageManager, pkg: String? = null): List<ResolveInfo> =
        manager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setPackage(pkg), 0)

    internal fun iconRevision(updated: Long, component: String, resource: Int) =
        (updated * 31 + component.hashCode()) * 31 + resource
}
