package local.androidrelay.companion.helper

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import org.json.JSONObject
import java.net.UnknownHostException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID

internal sealed class HelperSignInPhase {
    data object Idle:HelperSignInPhase()
    data class Waiting(val expiresAt:Long):HelperSignInPhase()
    data object Finishing:HelperSignInPhase()
    data class Failed(val code:HelperSignInFailure):HelperSignInPhase()
}
internal enum class HelperSignOutResult { REVOKED, UNCONFIRMED }

internal class HelperChatGPTProvider(private val files:HelperFileIO,private val scope:CoroutineScope,
    private val auth:HelperAuthTransport=HelperRestrictedAuthHTTP(),
    private val secure:HelperSecureStore=HelperSecureStore(files,"chatgpt-tokens.json","android-relay.helper-chatgpt.v1",
        "local.androidrelay.companion/helper-chatgpt/v2"),
    private val now:()->Long=System::currentTimeMillis,
    private val random:SecureRandom=SecureRandom(),
    private val listener:()->HelperLoopback={HelperLoopback(now)},private val authorityStore:HelperStore?=null) : HelperPlanProvider {
    private val gate=Mutex()
    private var loopback:HelperLoopback?=null
    private var attempt:Job?=null
    private var failedUnreadable=false
    @Volatile private var signedOut=false
    @Volatile private var signInEpoch=0
    private val signInMutable=MutableStateFlow<HelperSignInPhase>(HelperSignInPhase.Idle)
    val signIn:StateFlow<HelperSignInPhase> = signInMutable.asStateFlow()
    private val urlMutable=MutableStateFlow<String?>(null)
    val authorizationURL:StateFlow<String?> = urlMutable.asStateFlow()
    private val noticeMutable=MutableStateFlow(false)
    val planNoticePending:StateFlow<Boolean> = noticeMutable.asStateFlow()
    var changed:(suspend ()->Unit)?=null
    private val metaName="chatgpt-meta.json"
    private val metadataLock=Any()
    private fun meta():JSONObject=files.read(metaName)?.let {JSONObject(String(it,Charsets.UTF_8))} ?: JSONObject()
    private fun write(value:JSONObject) {files.replace(metaName,canonical(value).toByteArray(Charsets.UTF_8))}
    private fun updateMeta(change:(JSONObject)->Unit):JSONObject = synchronized(metadataLock) {
        meta().also {change(it);write(it)}
    }
    private fun token():JSONObject?=secure.read()?.let(::JSONObject)
    private fun hostID():String {
        var id=""
        updateMeta {value->
            id=value.stringOrNull("hostID") ?: ("urn:uuid:"+UUID.randomUUID().toString()).also {value.put("hostID",it)}
        }
        return id
    }
    suspend fun registration():JSONObject? = withContext(Dispatchers.IO) {
        meta().takeIf {!signedOut && !it.optBoolean("signedOut") && it.has("clientID") && it.optString("email").isNotEmpty() && it.has("sub")}
            ?.let {obj("clientID" to it.getString("clientID"),"email" to it.getString("email"),"sub" to it.getString("sub"))}
    }
    suspend fun learnPeerRegistration(value:JSONObject?) = withContext(Dispatchers.IO) {
        val shared=value?.let {
            val id=it.getString("clientID");require(id.startsWith("oaiapp_") && id.length<=256)
            val email=it.getString("email");val sub=it.getString("sub")
            require(email.length in 1..320 && sub.length in 1..512)
            obj("sharedClientID" to id,"sharedEmail" to email,"sharedSub" to sub)
        } ?: JSONObject()
        synchronized(metadataLock) {
            val current=meta();val keys=listOf("sharedClientID","sharedEmail","sharedSub")
            if (keys.any {current.stringOrNull(it)!=shared.stringOrNull(it)}) {
                keys.forEach {current.put(it,shared.opt(it))}
                write(current)
            }
        }
    }
    override suspend fun status():HelperPlanStatus = withContext(Dispatchers.IO) {
        try {
            val value=meta();noticeMutable.value=value.optBoolean("everSignedIn") && !value.optBoolean("noticeAcknowledged")
            if (signedOut || value.optBoolean("signedOut"))
                HelperPlanStatus(if (failedUnreadable) HelperPlanState.SIGN_IN_REQUIRED else HelperPlanState.SIGNED_OUT)
            else if (token()==null) HelperPlanStatus(if (failedUnreadable || value.optBoolean("signInRequired")) HelperPlanState.SIGN_IN_REQUIRED else HelperPlanState.SIGNED_OUT)
            else {
                HelperPlanStatus(if (value.optBoolean("scopeMissing")) HelperPlanState.SCOPE_MISSING else HelperPlanState.SIGNED_IN,value.stringOrNull("email"))}
        } catch (_:Exception) {HelperPlanStatus(if (failedUnreadable || runCatching {meta().optBoolean("signInRequired")}.getOrDefault(false)) HelperPlanState.SIGN_IN_REQUIRED else HelperPlanState.SIGNED_OUT)}
    }
    override suspend fun authorizationHeader():String = gate.withLock {
        if (signedOut || meta().optBoolean("signedOut")) throw HelperFailure(HelperError.PLAN_SIGN_IN_REQUIRED)
        val first=try {token()} catch (_:Exception) {throw HelperFailure(HelperError.PLAN_SIGN_IN_REQUIRED)} ?: throw HelperFailure(HelperError.PLAN_SIGN_IN_REQUIRED)
        if (meta().optBoolean("scopeMissing")) throw HelperFailure(HelperError.PLAN_SCOPE_MISSING)
        val current=if (first.getLong("expiresAtUtcMs")<=now()+60_000) refreshLocked(first) else first
        if (signedOut) throw HelperFailure(HelperError.PLAN_SIGN_IN_REQUIRED)
        if (meta().optBoolean("scopeMissing")) throw HelperFailure(HelperError.PLAN_SCOPE_MISSING)
        "Bearer "+current.getString("accessToken")
    }
    override suspend fun unauthorized():Boolean = try {gate.withLock {
        if (signedOut || meta().optBoolean("signedOut")) return@withLock false
        refreshLocked(token() ?: return@withLock false);true
    }} catch (_:Exception) {false}
    private suspend fun request(value:HelperAuthRequest):HelperAuthResponse = try {auth.request(value)}
        catch (e:Exception) {throw HelperSignInException(if (e is UnknownHostException) HelperSignInFailure.OFFLINE else HelperSignInFailure.SERVER_UNAVAILABLE)}
    private fun error(response:HelperAuthResponse):HelperSignInFailure {
        val code=runCatching {JSONObject(String(response.body)).optString("error")}.getOrNull()
        return when {
            code=="invalid_grant"->HelperSignInFailure.INVALID_GRANT
            code=="invalid_client"->HelperSignInFailure.INVALID_CLIENT
            response.status in 500..599->HelperSignInFailure.SERVER_UNAVAILABLE
            else->HelperSignInFailure.SERVER_UNAVAILABLE
        }
    }
    private suspend fun discovery():JSONObject {
        val response=request(HelperAuthRequest("https://auth.openai.com/.well-known/openid-configuration","GET",HelperAuthPurpose.DISCOVERY))
        if (response.status!=200) throw HelperSignInException(error(response))
        return JSONObject(String(response.body,Charsets.UTF_8))
    }
    private suspend fun refreshLocked(old:JSONObject):JSONObject {
        val clientID=meta().getString("clientID")
        val response=try {request(HelperAuthRequest("https://auth.openai.com/api/accounts/oauth/token","POST",HelperAuthPurpose.TOKEN,
            mapOf("grant_type" to "refresh_token","client_id" to clientID,"refresh_token" to old.getString("refreshToken"),"resource" to "https://api.openai.com/v1")))}
        catch (e:HelperSignInException) {throw HelperFailure(if (e.code==HelperSignInFailure.OFFLINE) HelperError.OFFLINE else HelperError.SERVER_UNAVAILABLE)}
        if (response.status!=200) {
            val code=runCatching {JSONObject(String(response.body)).optString("error")}.getOrDefault("")
            if (code in setOf("invalid_grant","invalid_refresh_token","token_expired","refresh_token_expired","refresh_token_invalidated","refresh_token_reused")) {
                secure.delete();updateMeta {it.put("signInRequired",true)};failedUnreadable=true;changed?.invoke();throw HelperFailure(HelperError.PLAN_SIGN_IN_REQUIRED)
            }
            throw HelperFailure(if (code=="invalid_client") HelperError.PLAN_AUTHORIZATION_INVALID else HelperError.SERVER_UNAVAILABLE)
        }
        val value=JSONObject(String(response.body,Charsets.UTF_8))
        val fresh=obj("accessToken" to value.getString("access_token"),"refreshToken" to value.getString("refresh_token"),
            "expiresAtUtcMs" to (now()+value.getLong("expires_in")*1000))
        secure.save(canonical(fresh))
        updateMeta {it.put("scopeMissing",!value.optString("scope").split(' ').contains("chatgpt.tokens.use.direct"))}
        changed?.invoke();return fresh
    }
    private fun randomURL():String=ByteArray(32).also(random::nextBytes).let {Base64.getUrlEncoder().withoutPadding().encodeToString(it)}
    suspend fun signInWithChatGPT():String = begin(false,false)
    private suspend fun begin(forceDynamic:Boolean,skipCancel:Boolean):String {
        if (!skipCancel) {val previous=attempt;cancelSignIn();previous?.join()}
        val epoch=signInEpoch
        val host=withContext(Dispatchers.IO) {hostID()}
        val meta=withContext(Dispatchers.IO) {meta()}
        if(meta.optBoolean("signedOut")) listOf("clientID","sub","email").forEach(meta::remove)
        val saved=meta.stringOrNull("clientID") ?: meta.stringOrNull("pendingClientID")
        val shared=if (saved==null && !forceDynamic) meta.stringOrNull("sharedClientID") else null
        val clientID=if (forceDynamic) "dynamic_agent_client" else saved ?: shared ?: "dynamic_agent_client"
        val expectedSub=if (shared!=null) meta.stringOrNull("sharedSub") else if (saved!=null) meta.stringOrNull("sub") else null
        val loginHint=if (shared!=null) meta.stringOrNull("sharedEmail") else if (saved!=null) meta.stringOrNull("email") else null
        val callback=listener();loopback=callback
        val state=randomURL();val nonce=randomURL();val verifier=randomURL()
        val challenge=Base64.getUrlEncoder().withoutPadding().encodeToString(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray(Charsets.US_ASCII)))
        val builder=HttpUrl.Builder().scheme("https").host("auth.openai.com").addPathSegments("api/accounts/authorize")
            .addQueryParameter("client_id",clientID).addQueryParameter("ext_agent_host_id",host)
            .addQueryParameter("response_type","code").addQueryParameter("redirect_uri",callback.redirectURI)
            .addQueryParameter("scope","openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
            .addQueryParameter("resource","https://api.openai.com/v1").addQueryParameter("state",state)
            .addQueryParameter("nonce",nonce).addQueryParameter("code_challenge_method","S256").addQueryParameter("code_challenge",challenge)
        if (clientID=="dynamic_agent_client") builder.addQueryParameter("agent_name_hint","Doppel")
        if (loginHint!=null) builder.addQueryParameter("login_hint",loginHint)
        val url=builder.build().toString();urlMutable.value=url;signInMutable.value=HelperSignInPhase.Waiting(callback.expiresAt)
        attempt=scope.launch {
            try {
                val result=callback.await(state)
                if (epoch!=signInEpoch) return@launch
                signInMutable.value=HelperSignInPhase.Finishing
                if (result["error"]=="access_denied") throw HelperSignInException(HelperSignInFailure.DENIED)
                val issued=if (clientID=="dynamic_agent_client") result["client_id"]?.takeIf {it!="dynamic_agent_client" && it.isNotBlank()}
                    ?: throw HelperSignInException(HelperSignInFailure.INVALID_CLIENT) else clientID.also {if (result["client_id"]!=null && result["client_id"]!=it) throw HelperSignInException(HelperSignInFailure.INVALID_CLIENT)}
                val code=result["code"] ?: throw HelperSignInException(HelperSignInFailure.SERVER_UNAVAILABLE)
                updateMeta {it.put("pendingClientID",issued)}
                val exchanged=request(HelperAuthRequest("https://auth.openai.com/api/accounts/oauth/token","POST",HelperAuthPurpose.TOKEN,
                    mapOf("grant_type" to "authorization_code","client_id" to issued,"code" to code,"code_verifier" to verifier,
                        "redirect_uri" to callback.redirectURI,"resource" to "https://api.openai.com/v1")))
                if (exchanged.status!=200) throw HelperSignInException(error(exchanged))
                val value=JSONObject(String(exchanged.body,Charsets.UTF_8))
                val discovery=discovery();val jwksURL=HelperOIDC.endpoint(discovery,"jwks_uri")
                val jwksResponse=request(HelperAuthRequest(jwksURL,"GET",HelperAuthPurpose.JWKS,discovered=setOf(jwksURL)))
                if (jwksResponse.status!=200) throw HelperSignInException(error(jwksResponse))
                if (epoch!=signInEpoch) return@launch
                val identity=try {HelperOIDC.verify(value.getString("id_token"),discovery,JSONObject(String(jwksResponse.body)),issued,nonce,now())}
                    catch (_:Exception) {throw HelperSignInException(HelperSignInFailure.ID_TOKEN_INVALID)}
                if (expectedSub!=null && identity.first!=expectedSub) throw HelperSignInException(if (shared!=null) HelperSignInFailure.INVALID_CLIENT else HelperSignInFailure.ID_TOKEN_INVALID)
                val token=obj("accessToken" to value.getString("access_token"),"refreshToken" to value.getString("refresh_token"),
                    "expiresAtUtcMs" to (now()+value.getLong("expires_in")*1000))
                withContext(Dispatchers.IO) {gate.withLock {
                    if (epoch!=signInEpoch) throw HelperSignInException(HelperSignInFailure.CANCELLED)
                    val oldSubject=meta().stringOrNull("sub")
                    authorityStore?.authorityEvent(if(oldSubject!=null && oldSubject!=identity.first) HelperAuthorityEvent.ACCOUNT_CHANGE else HelperAuthorityEvent.SIGN_IN)
                    if (epoch!=signInEpoch) throw HelperSignInException(HelperSignInFailure.CANCELLED)
                    secure.save(canonical(token))
                    val savedMeta=updateMeta {old->
                        old.put("clientID",issued).put("sub",identity.first).put("email",identity.second ?: "")
                            .put("scopeMissing",!value.optString("scope").split(' ').contains("chatgpt.tokens.use.direct"))
                            .put("everSignedIn",true).put("signInRequired",false).put("signedOut",false).remove("pendingClientID")
                    }
                    noticeMutable.value=savedMeta.optBoolean("everSignedIn") && !savedMeta.optBoolean("noticeAcknowledged")
                    signedOut=false
                }}
                if (epoch!=signInEpoch) return@launch
                failedUnreadable=false;signInMutable.value=HelperSignInPhase.Idle;changed?.invoke()
            } catch (_:CancellationException) {
            } catch (e:HelperSignInException) {
                if (epoch!=signInEpoch) return@launch
                if (e.code==HelperSignInFailure.INVALID_CLIENT && clientID!="dynamic_agent_client") {
                    updateMeta {it.remove("pendingClientID")}
                    runCatching {begin(true,true)}.onFailure {signInMutable.value=HelperSignInPhase.Failed(HelperSignInFailure.STORE_ERROR)}
                } else if (e.code==HelperSignInFailure.INVALID_GRANT && !skipCancel) {
                    runCatching {begin(false,true)}.onFailure {signInMutable.value=HelperSignInPhase.Failed(HelperSignInFailure.STORE_ERROR)}
                } else {signInMutable.value=HelperSignInPhase.Failed(e.code);changed?.invoke()}
            } catch (_:Exception) {
                if (epoch==signInEpoch) {signInMutable.value=HelperSignInPhase.Failed(HelperSignInFailure.STORE_ERROR);changed?.invoke()}
            }
        }
        return url
    }
    fun cancelSignIn() {
        signInEpoch++;loopback?.cancel();attempt?.cancel();loopback=null;attempt=null;urlMutable.value=null
        if (signInMutable.value is HelperSignInPhase.Waiting || signInMutable.value==HelperSignInPhase.Finishing)
            signInMutable.value=HelperSignInPhase.Failed(HelperSignInFailure.CANCELLED)
    }
    suspend fun signOutChatGPT():HelperSignOutResult {
        cancelSignIn();signedOut=true
        return gate.withLock {
            val value=runCatching {
                val current=token() ?: return@runCatching true
                val discovery=discovery();val endpoint=HelperOIDC.endpoint(discovery,"revocation_endpoint")
                val response=request(HelperAuthRequest(endpoint,"POST",HelperAuthPurpose.REVOCATION,
                    mapOf("token" to current.getString("refreshToken"),"token_type_hint" to "refresh_token","client_id" to meta().getString("clientID")),setOf(endpoint)))
                response.status==200
            }.getOrDefault(false)
            val deleted=runCatching {secure.delete()}.isSuccess
            val remembered=runCatching {updateMeta {it.put("signInRequired",false).put("signedOut",true).remove("pendingClientID")}}.isSuccess
            failedUnreadable=false
            signInMutable.value=HelperSignInPhase.Idle;changed?.invoke()
            if (value && deleted && remembered) HelperSignOutResult.REVOKED else HelperSignOutResult.UNCONFIRMED
        }
    }
    suspend fun acknowledgePlanNotice() = withContext(Dispatchers.IO) {updateMeta {it.put("noticeAcknowledged",true)};noticeMutable.value=false}
}
