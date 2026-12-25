package local.androidrelay.companion.product

import local.androidrelay.companion.sharing.RecentShareCatalog
import org.json.JSONObject

internal fun ProductAPI.dispatchCatalog(action:String,p:JSONObject):JSONObject = when(action){
        "icon"->ProductDevice.icon(context,p.getString("packageName"))
        "icons"->ProductPreviewBatch.read(context,p,false)
        "recentThumbnails"->ProductPreviewBatch.read(context,p,true)
        "recent"->RecentShareCatalog.list(context,p)
        "prepareRecent"->RecentShareCatalog.prepare(context,p)
        "recentThumbnail"->RecentShareCatalog.thumbnail(context,p)
        else->error("unsupported")
    }
