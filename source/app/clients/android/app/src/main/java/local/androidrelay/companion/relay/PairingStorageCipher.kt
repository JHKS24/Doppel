package local.androidrelay.companion.relay

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

internal object PairingStorageCipher {
    private const val ALIAS = "android-relay.pairing-storage.v2"
    private var envelope = PairingStorageEnvelope(::key)

    fun seal(plaintext: String): String = envelope.seal(plaintext)
    private var opened: Pair<String, String>? = null
    @Synchronized fun open(record: String): String {
        opened?.takeIf { it.first == record }?.let { return it.second }
        return envelope.open(record).also { opened = record to it }
    }
    fun sealReceipt(plaintext: String): String = envelope.sealReceipt(plaintext)
    fun openReceipt(record: String): String = envelope.openReceipt(record)

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (store.containsAlias(ALIAS)) return requireNotNull(store.getKey(ALIAS, null) as? SecretKey)
        check(create) { "pairing_storage_key_unavailable" }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true).setUserAuthenticationRequired(false).build())
            generateKey()
        }
    }
}
