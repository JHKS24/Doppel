package local.androidrelay.companion.messages

import android.Manifest
import android.content.Context
import android.util.Base64
import local.androidrelay.companion.product.FileManifest
import local.androidrelay.companion.product.ProductDevice
import local.androidrelay.companion.product.ProductRuntime
import local.androidrelay.companion.product.SafeTransferStore
import org.json.JSONObject
import java.io.File

object MmsTransferStore {
    private var owner: SafeTransferStore? = null
    @Synchronized private fun store(context: Context): SafeTransferStore = owner
        ?: SafeTransferStore(File(context.filesDir, "mms-transfers.v1")).also {
            MmsStagingHygiene.reconcile(it.root, System.currentTimeMillis(), ProductMMS.activeAttachments(context))
            ProductMMS.reconcile(context)
            owner = it
        }
    private fun path(context: Context, id: String, suffix: String): File {
        SafeTransferStore.validID(id)
        return File(store(context).root, "$id.$suffix")
    }
    @Synchronized fun prepare(context: Context, source: String): JSONObject {
        check(ProductDevice.granted(context, Manifest.permission.READ_SMS)) { "permission" }
        val (uri, name, mime) = MmsStoreReader.attachment(context, source)
        val bytes = context.contentResolver.openInputStream(uri)?.use { MmsStoreReader.readBounded(it, MAX_BYTES) }
            ?: error("unavailable")
        return ProductRuntime.json(store(context).stage(name, mime, bytes.inputStream()))
    }
    fun read(context: Context, p: JSONObject): JSONObject {
        check(ProductDevice.granted(context, Manifest.permission.READ_SMS)) { "permission" }
        val offset = p.getString("offset").toLong()
        val bytes = store(context).read(p.getString("id"), offset, p.getString("length").toInt())
        return JSONObject().put("offset", offset).put("data", Base64.encodeToString(bytes, Base64.NO_WRAP))
            .put("sha256", SafeTransferStore.hash(bytes))
    }
    @Synchronized fun offer(context: Context, p: JSONObject): JSONObject {
        check(ProductDevice.granted(context, Manifest.permission.SEND_SMS)) { "permission" }
        val file = FileManifest(p.getString("id"), p.getString("name"), p.getString("size").toLong(), p.getString("sha256"), p.getString("mime"))
        check(file.size in 1..MAX_BYTES.toLong()) { "size" }
        check(file.mime.length in 1..128 && file.mime.all { it.code in 33..126 }) { "unsupported" }
        val root = store(context).root
        MmsStagingHygiene.reconcile(root, System.currentTimeMillis(), ProductMMS.activeAttachments(context))
        check(root.listFiles().orEmpty().count { it.extension == "in" } < 20 || path(context, file.id, "in").exists()) { "space" }
        return ProductRuntime.json(store(context).offer(file))
    }
    fun append(context: Context, p: JSONObject): JSONObject = ProductRuntime.json(store(context).append(
        p.getString("id"), p.getString("offset").toLong(), Base64.decode(p.getString("data"), Base64.NO_WRAP), p.getString("sha256")))
    @Synchronized fun finish(context: Context, id: String): JSONObject = ProductRuntime.json(store(context).finish(id) { manifest, part ->
        val file = path(context, id, "asset")
        part.inputStream().use { input -> java.io.FileOutputStream(file).use { output -> input.copyTo(output); output.fd.sync() } }
        path(context, id, "manifest").writeText(ProductRuntime.json(manifest).toString())
        file.path
    })
    fun prepared(context: Context, id: String): Pair<FileManifest, File> {
        check(store(context).status(id).state == "complete" && path(context, id, "manifest").isFile && path(context, id, "asset").isFile) { "expired" }
        val value = JSONObject(path(context, id, "manifest").readText())
        val manifest = FileManifest(id, value.getString("name"), value.getLong("size"), value.getString("sha256"), value.getString("mime"))
        val file = path(context, id, "asset")
        check(file.length() == manifest.size && SafeTransferStore.hash(file) == manifest.sha256) { "corrupt" }
        return manifest to file
    }
    @Synchronized fun discard(context: Context, id: String): JSONObject {
        SafeTransferStore.validID(id)
        check(id !in ProductMMS.activeAttachments(context)) { "busy" }
        for (suffix in listOf("in", "part", "done", "cancel", "out", "source", "asset", "manifest")) path(context, id, suffix).delete()
        return JSONObject().put("id", id).put("offset", 0).put("state", "cancelled")
    }
    const val MAX_BYTES = 5 * 1024 * 1024
}
