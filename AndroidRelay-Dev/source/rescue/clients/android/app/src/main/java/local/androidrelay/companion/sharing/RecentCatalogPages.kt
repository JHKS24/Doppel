package local.androidrelay.companion.sharing

import android.content.Context
import android.content.ComponentCallbacks2
import android.content.res.Configuration
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.protocolv2.V2Domain
import local.androidrelay.companion.relay.RelayPagedSources
import local.androidrelay.companion.relay.RelayPageRead

object RecentCatalogPages {
    private var registered = false
    private val builders = java.util.concurrent.Semaphore(1)
    @Synchronized fun register(context: Context) {
        if (registered) return
        RelayPagedSources.register("recent", object : RelayPagedSources.Reader {
            override val domain = V2Domain.PHOTOS
            override fun domain(query: Map<String, Any?>): V2Domain = when (query["kind"]) {
                "photos" -> V2Domain.PHOTOS
                "files" -> V2Domain.FILES
                else -> error("invalid")
            }
            override fun authorize(context: Context, query: Map<String, Any?>) {
                if (domain(query) == V2Domain.PHOTOS) check(ProductPermissions.hasPhotoAccess(context)) { "permission" }
                else RecentShareCatalog.requireFileAccess(context)
            }
            override fun freeze(context: Context, query: Map<String, Any?>, read: RelayPageRead): List<Map<String, Any?>> {
                check(builders.tryAcquire()) { "busy" }
                try { return RecentShareCatalog.freeze(context, query, read) } finally { builders.release() }
            }
        })
        context.applicationContext.registerComponentCallbacks(object : ComponentCallbacks2 {
            override fun onConfigurationChanged(config: Configuration) {}
            override fun onLowMemory() { RelayPagedSources.trimMemory() }
            override fun onTrimMemory(level: Int) {
                if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW && level != ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN)
                    RelayPagedSources.trimMemory()
            }
        })
        registered = true
    }
}
