package local.androidrelay.companion.notifications

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class NotificationRetentionCipher(private val scope: String, private val key: (Boolean) -> SecretKey = ::storageKey) : NotificationRetentionStore.Cipher {
    private var cachedKey: SecretKey? = null
    @Synchronized private fun <T> usingKey(create: Boolean, use: (SecretKey) -> T): T {
        try { return use(cachedKey ?: key(create).also { cachedKey = it }) }
        catch (error: Exception) { cachedKey = null; throw error }
    }
    override fun seal(name: String, bytes: ByteArray): ByteArray = usingKey(true) { handle ->
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, handle); cipher.updateAAD(aad(name))
        check(cipher.iv.size == 12)
        byteArrayOf(1) + cipher.iv + cipher.doFinal(bytes)
    }
    override fun open(name: String, bytes: ByteArray): ByteArray = usingKey(false) { handle ->
        require(bytes.size >= 29 && bytes[0] == 1.toByte()) { "corrupt" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, handle, GCMParameterSpec(128, bytes.copyOfRange(1, 13)))
        cipher.updateAAD(aad(name))
        cipher.doFinal(bytes, 13, bytes.size - 13)
    }
    private fun aad(name: String) = "android-relay/notification-retention/v1/$scope/$name".toByteArray(Charsets.UTF_8)
    companion object {
        private const val ALIAS = "android-relay.notification-retention.v1"
        @Synchronized private fun storageKey(create: Boolean): SecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            if (store.containsAlias(ALIAS)) return checkNotNull(store.getKey(ALIAS, null) as? SecretKey)
            check(create) { "unavailable" }
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setRandomizedEncryptionRequired(true).setUserAuthenticationRequired(false).build())
                generateKey()
            }
        }
    }
}
