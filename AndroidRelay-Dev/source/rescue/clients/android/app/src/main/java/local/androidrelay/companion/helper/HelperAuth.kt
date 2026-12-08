package local.androidrelay.companion.helper

import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.FormBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.json.JSONObject
import java.io.IOException
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.net.URI
import java.security.KeyFactory
import java.security.Signature
import java.security.spec.RSAPublicKeySpec
import java.util.Base64
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal enum class HelperAuthPurpose { DISCOVERY, TOKEN, JWKS, REVOCATION }
internal data class HelperAuthRequest(val url:String,val method:String,val purpose:HelperAuthPurpose,
    val form:Map<String,String>?=null,val discovered:Set<String> = emptySet())
internal data class HelperAuthResponse(val status:Int,val body:ByteArray)
internal interface HelperAuthTransport { suspend fun request(value:HelperAuthRequest):HelperAuthResponse }

internal class HelperRestrictedAuthHTTP:HelperAuthTransport {
    internal val client=OkHttpClient.Builder().retryOnConnectionFailure(false).followRedirects(false).followSslRedirects(false)
        .cookieJar(okhttp3.CookieJar.NO_COOKIES).cache(null).callTimeout(20,TimeUnit.SECONDS).build()
    override suspend fun request(value:HelperAuthRequest):HelperAuthResponse {
        validate(value)
        val body=value.form?.let {fields->FormBody.Builder().apply { fields.forEach {(k,v)->add(k,v)} }.build()}
        val call=client.newCall(Request.Builder().url(value.url).method(value.method,body).build())
        val response=suspendCancellableCoroutine<Response> {continuation->
            continuation.invokeOnCancellation {call.cancel()}
            call.enqueue(object:Callback {
                override fun onFailure(call:Call,e:IOException) {if (continuation.isActive) continuation.resumeWithException(e)}
                override fun onResponse(call:Call,response:Response) {if (continuation.isActive) continuation.resume(response) else response.close()}
            })
        }
        return response.use {
            val result=ByteArrayOutputStream()
            it.body?.byteStream()?.use {input->
                val buffer=ByteArray(8192)
                while (true) {
                    val count=input.read(buffer)
                    if (count<0) break
                    require(result.size()+count<=1_048_576) {"auth_response_too_large"}
                    result.write(buffer,0,count)
                }
            }
            HelperAuthResponse(it.code,result.toByteArray())
        }
    }
    companion object {
        fun validate(value:HelperAuthRequest) {
            val u=URI(value.url)
            require(u.scheme=="https" && u.host=="auth.openai.com" && u.port in listOf(-1,443) && u.rawUserInfo==null && u.rawQuery==null && u.rawFragment==null)
            when(value.purpose) {
                HelperAuthPurpose.DISCOVERY->require(u.rawPath=="/.well-known/openid-configuration" && value.method=="GET" && value.form==null)
                HelperAuthPurpose.TOKEN->require(u.rawPath=="/api/accounts/oauth/token" && value.method=="POST" && value.form!=null)
                HelperAuthPurpose.JWKS->require(value.url in value.discovered && value.method=="GET" && value.form==null)
                HelperAuthPurpose.REVOCATION->require(value.url in value.discovered && value.method=="POST" && value.form!=null)
            }
        }
    }
}

internal object HelperOIDC {
    private val decoder=Base64.getUrlDecoder()
    private fun bytes(value:String):ByteArray=decoder.decode(value)
    fun verify(jwt:String,discovery:JSONObject,jwks:JSONObject,clientID:String,nonce:String,nowMs:Long):Pair<String,String?> {
        val pieces=jwt.split('.')
        require(pieces.size==3)
        val header=JSONObject(String(bytes(pieces[0]),Charsets.UTF_8))
        val claims=JSONObject(String(bytes(pieces[1]),Charsets.UTF_8))
        require(header.getString("alg")=="RS256" && discovery.getJSONArray("id_token_signing_alg_values_supported").values().any {it=="RS256"})
        val kid=header.getString("kid")
        val key=jwks.getJSONArray("keys").values().filterIsInstance<JSONObject>().firstOrNull {it.optString("kid")==kid && it.optString("kty")=="RSA"} ?: error("id_token_key")
        require(key.optString("alg","RS256")=="RS256")
        val publicKey=KeyFactory.getInstance("RSA").generatePublic(RSAPublicKeySpec(BigInteger(1,bytes(key.getString("n"))),BigInteger(1,bytes(key.getString("e")))))
        val verifier=Signature.getInstance("SHA256withRSA")
        verifier.initVerify(publicKey);verifier.update((pieces[0]+"."+pieces[1]).toByteArray(Charsets.US_ASCII))
        require(verifier.verify(bytes(pieces[2])))
        val audienceMatches=when(val audience=claims.opt("aud")) {
            is String->audience==clientID
            is org.json.JSONArray->audience.length()>0 && (0 until audience.length()).all {audience.opt(it) is String && audience.opt(it)==clientID}
            else->false
        }
        require(claims.getString("iss")=="https://auth.openai.com" && audienceMatches &&
            (!claims.has("azp") || (claims.opt("azp") is String && claims.opt("azp")==clientID)) && claims.getString("nonce")==nonce)
        require(claims.getLong("exp")+60>=nowMs/1000)
        return claims.getString("sub").takeIf {it.isNotBlank()}!!.let {it to claims.optString("email").takeIf(String::isNotBlank)}
    }
    fun endpoint(discovery:JSONObject,name:String):String {
        val value=discovery.getString(name)
        val u=URI(value)
        require(u.scheme=="https" && u.host=="auth.openai.com" && u.port in listOf(-1,443) && u.rawUserInfo==null && u.rawQuery==null && u.rawFragment==null && u.path.startsWith("/"))
        return value
    }
}
