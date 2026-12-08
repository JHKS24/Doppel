package local.androidrelay.companion.product

import local.androidrelay.companion.sharing.PhotosMimePolicy
import android.util.Base64
import local.androidrelay.companion.sharing.OutgoingFileStore
import org.json.JSONObject
import org.json.JSONArray

internal fun ProductAPI.dispatchFiles(action:String,p:JSONObject):JSONObject = when(action){
        "files"->outgoingFiles(false)
        "photos"->outgoingFiles(true)
        "offer"->ProductRuntime.json(store.offer(FileManifest(p.getString("id"),p.getString("name"),p.getString("size").toLong(),p.getString("sha256"),p.getString("mime"))))
        "put"->ProductRuntime.json(store.append(p.getString("id"),p.getString("offset").toLong(),Base64.decode(p.getString("data"),Base64.NO_WRAP),p.getString("sha256")))
        "finish"->ProductRuntime.json(store.finish(p.getString("id"),DownloadPublisher(context)::publish))
        "transferStatus"->ProductRuntime.json(store.status(p.getString("id")))
        "cancel"->ProductRuntime.json(store.cancel(p.getString("id")))
        "get"->{val offset=p.getString("offset").toLong();val data=OutgoingFileStore(context).read(p.getString("id"),offset,p.getString("length").toInt())
            JSONObject().put("offset",offset).put("data",Base64.encodeToString(data,Base64.NO_WRAP)).put("sha256",SafeTransferStore.hash(data))}
        "ackFile"->{OutgoingFileStore(context).acknowledge(p.getString("id"));ack(p.getString("id"),"complete")}
        else->error("unsupported")
    }
    private val ProductAPI.store get()=ProductRuntime.store(context)
    private fun ProductAPI.outgoingFiles(photos:Boolean):JSONObject {
        val source=OutgoingFileStore(context).list().getJSONArray("files")
        val files=JSONArray()
        for(index in 0 until source.length()){
            val value=source.getJSONObject(index)
            if(!photos || PhotosMimePolicy.supports(value.getString("mimeType"))){
                files.put(JSONObject().put("id",value.getString("transferID")).put("name",value.getString("name"))
                    .put("size",value.getLong("byteCount")).put("sha256",value.getString("sha256"))
                    .put("mime",value.getString("mimeType")))
            }
        }
        return JSONObject().put("files",files)
    }
