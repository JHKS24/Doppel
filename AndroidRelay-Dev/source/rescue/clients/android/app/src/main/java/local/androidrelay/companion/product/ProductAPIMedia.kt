package local.androidrelay.companion.product

import org.json.JSONObject

internal fun ProductAPI.dispatchMedia(action:String,p:JSONObject):JSONObject = when(action){
        "apps"->ProductApps.list(context, p.optBoolean("force"))
        "media"->ProductMedia.read(context)
        "mediaArtwork"->ProductMedia.artwork(context,p.getString("id"),p.optString("title").takeIf{p.has("title")},p.optString("artist").takeIf{p.has("artist")},p.optString("revision").takeIf{p.has("revision")})
        "mediaCommand"->platform.mediaCommand(p)
        else->error("unsupported")
    }
