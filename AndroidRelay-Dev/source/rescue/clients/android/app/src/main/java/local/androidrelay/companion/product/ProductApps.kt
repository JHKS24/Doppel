package local.androidrelay.companion.product

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import org.json.JSONArray
import org.json.JSONObject

object ProductApps {
    private var processCacheReady = false
    @Synchronized fun invalidate(context: Context) {
        processCacheReady = false
        context.getSharedPreferences("launcher_cache", Context.MODE_PRIVATE).edit().clear().apply()
        ProductStorage.clearCache(context)
    }
    @Synchronized @Suppress("DEPRECATION") fun list(context: Context, force: Boolean = false): JSONObject {
        if (force) invalidate(context)
        val prefs = context.getSharedPreferences("launcher_cache", Context.MODE_PRIVATE)
        val locale = context.resources.configuration.locales.toLanguageTags()
        if (processCacheReady && prefs.getString("locale", null) == locale) {
            prefs.getString("list", null)?.let { runCatching { return JSONObject(it) } }
        }
        val manager = context.packageManager
        val items = manager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .filter { it.activityInfo?.enabled == true && it.activityInfo?.applicationInfo?.enabled == true }
            .mapNotNull { it.activityInfo?.applicationInfo }.distinctBy { it.packageName }
            .map { info -> Triple(info.packageName, manager.getApplicationLabel(info).toString().take(200),
                info.flags and ApplicationInfo.FLAG_SYSTEM != 0) }
            .sortedWith(compareBy<Triple<String, String, Boolean>> { it.third }.thenBy { it.second.lowercase() })
            .take(500)
        val result = JSONObject().put("applications", JSONArray(items.map { (pkg, name, system) ->
            JSONObject().put("packageName", pkg).put("name", name).put("isSystem", system)
                .put("iconRevision", runCatching { manager.getPackageInfo(pkg, 0).lastUpdateTime }.getOrDefault(0L).toString())
        }))
        processCacheReady = true
        prefs.edit().putString("locale", locale).putString("list", result.toString()).apply()
        return result
    }
}
