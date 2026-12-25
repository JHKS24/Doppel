package local.androidrelay.companion.helper

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.withContext
import local.androidrelay.companion.relay.PairingStorageEnvelope
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

internal class HelperSecureStore(private val files:HelperFileIO, private val name:String,
    alias:String, aad:String, key:(Boolean)->SecretKey = HelperKeystoreKey(alias)::get) {
    private val envelope=PairingStorageEnvelope(aad.toByteArray(Charsets.UTF_8),key)
    @Synchronized fun read():String? = files.read(name)?.let { envelope.open(String(it,Charsets.UTF_8)) }
    @Synchronized fun save(value:String) { files.replace(name,envelope.seal(value).toByteArray(Charsets.UTF_8)) }
    @Synchronized fun delete() { files.remove(name) }
    @Synchronized fun exists():Boolean = files.read(name)!=null
}

internal class HelperKeystoreKey(private val alias:String) {
    fun get(create:Boolean):SecretKey {
        val store=KeyStore.getInstance("AndroidKeyStore").apply {load(null)}
        if (store.containsAlias(alias)) {
            try { (store.getKey(alias,null) as? SecretKey)?.let { key->
                if (create) Cipher.getInstance("AES/GCM/NoPadding").init(Cipher.ENCRYPT_MODE,key)
                return key
            } }
            catch (_:Exception) { if (!create) throw IllegalStateException("helper_wrapping_key_unavailable") }
            check(create) {"helper_wrapping_key_unavailable"}
            store.deleteEntry(alias)
        }
        check(create) {"helper_wrapping_key_unavailable"}
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true).setUserAuthenticationRequired(false).build())
            generateKey()
        }
    }
}

internal class HelperAndroidKeyStore(private val files:HelperFileIO,
    private val secure:HelperSecureStore=HelperSecureStore(files,"openai-key.json","android-relay.helper-openai.v1",
        "local.androidrelay.companion/helper-openai/v2")) : HelperKeyDetailsProvider {
    private val metaName="openai-key-meta.json"
    private val mutationLock=Any()
    private fun meta():JSONObject = runCatching { files.read(metaName)?.let {JSONObject(String(it,Charsets.UTF_8))} ?: JSONObject() }.getOrDefault(JSONObject())
    override suspend fun status():HelperKeyState = details().state
    override suspend fun details():HelperKeyDetails = withContext(Dispatchers.IO) {
        try {
            val key=secure.read() ?: return@withContext HelperKeyDetails(HelperKeyState.MISSING,validationRejected=meta().optBoolean("validationRejected"))
            val value=meta()
            HelperKeyDetails(HelperKeyState.AVAILABLE,key.takeLast(4),value.stringOrNull("checkedAtUtcMs"),
                value.takeIf {it.has("modelCount") && !it.isNull("modelCount")}?.getInt("modelCount"),value.optBoolean("fromMac"),value.optBoolean("validationRejected"))
        } catch (_:Exception) { HelperKeyDetails(HelperKeyState.UNREADABLE) }
    }
    override suspend fun authorizationHeader():String = withContext(Dispatchers.IO) {
        try { "Bearer " + (secure.read() ?: throw HelperFailure(HelperError.NO_KEY)) }
        catch (e:Exception) { throw if (e is HelperFailure) e else HelperFailure(HelperError.KEY_UNAVAILABLE) }
    }
    suspend fun save(key:String,checkedAtUtcMs:String?,modelCount:Int?,fromMac:Boolean=false,work:HelperInferenceWorkers.Work?=null) = withContext(Dispatchers.IO) {
        synchronized(mutationLock) {
            if (work?.cancelled==true) throw CancellationException("helper_credentials_changed")
            require(key.isNotBlank())
            secure.save(key)
            files.replace(metaName,canonical(obj("checkedAtUtcMs" to checkedAtUtcMs,"modelCount" to modelCount,
                "fromMac" to fromMac,"validationRejected" to false)).toByteArray(Charsets.UTF_8))
        }
    }
    suspend fun rejected(work:HelperInferenceWorkers.Work?=null) = withContext(Dispatchers.IO) {
        synchronized(mutationLock) {
            if (work?.cancelled==true) throw CancellationException("helper_credentials_changed")
            val value=meta().put("validationRejected",true)
            files.replace(metaName,canonical(value).toByteArray(Charsets.UTF_8))
        }
    }
    suspend fun delete() = withContext(Dispatchers.IO) { synchronized(mutationLock) {secure.delete();files.remove(metaName)} }
    suspend fun offerValue():String = withContext(Dispatchers.IO) { secure.read() ?: throw HelperFailure(HelperError.NO_KEY) }
}
