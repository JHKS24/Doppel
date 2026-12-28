package local.androidrelay.companion.sharing

import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import org.json.JSONObject

internal object RecentScopeToken {
    fun issue(uri: String, kind: String, epoch: String, key: ByteArray): String {
        val bytes = JSONObject().put("uri", uri).put("kind", kind).put("epoch", epoch).toString().toByteArray(Charsets.UTF_8)
        require(bytes.size in 1..4096) { "size" }
        return encode(bytes) + "." + encode(mac(key, bytes))
    }
    fun verify(value: String, kind: String, epoch: String, key: ByteArray): String {
        require(value.length <= 6000) { "size" }
        val parts = value.split('.', limit = 2)
        require(parts.size == 2) { "permission" }
        val bytes = Base64.getUrlDecoder().decode(parts[0])
        require(bytes.size in 1..4096 && MessageDigest.isEqual(mac(key, bytes), Base64.getUrlDecoder().decode(parts[1]))) { "permission" }
        val body = JSONObject(String(bytes, Charsets.UTF_8))
        require(body.getString("kind") == kind && body.getString("epoch") == epoch) { "permission" }
        return body.getString("uri")
    }
    private fun mac(key: ByteArray, bytes: ByteArray) = Mac.getInstance("HmacSHA256").run {
        init(SecretKeySpec(key, "HmacSHA256")); doFinal(bytes)
    }
    private fun encode(bytes: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
}

internal class RecentCatalogBudget(private val limit: Long = 32L * 1024 * 1024) {
    var bytes = 0L; private set
    fun claim(cost: Long) { require(cost >= 0 && cost <= limit - bytes) { "size" }; bytes += cost }
}
