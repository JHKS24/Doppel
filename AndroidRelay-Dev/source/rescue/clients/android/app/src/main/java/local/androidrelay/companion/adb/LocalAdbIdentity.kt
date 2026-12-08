package local.androidrelay.companion.adb

import android.content.Context
import android.util.AtomicFile
import android.util.Base64
import local.androidrelay.companion.relay.PairingStorageCipher
import org.bouncycastle.asn1.x500.X500Name
import org.bouncycastle.cert.jcajce.JcaX509CertificateConverter
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder
import org.json.JSONObject
import java.io.File
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Date

internal object LocalAdbIdentity {
    private fun path(context: Context) = File(context.noBackupFilesDir, "local-adb-identity-v1")
    fun hasSavedRecord(context: Context): Boolean = path(context).let { it.exists() || File(it.path + ".bak").exists() }

    @Synchronized fun load(context: Context, createIfMissing: Boolean = false): Pair<PrivateKey, X509Certificate> {
        return access(context).load(createIfMissing)
    }
    @Synchronized fun forPairing(context: Context, beforeReplacement: () -> Unit): Pair<PrivateKey, X509Certificate> =
        access(context).forPairing(beforeReplacement)

    private fun access(context: Context): LocalAdbIdentityAccess<Pair<PrivateKey, X509Certificate>> {
        val file = AtomicFile(path(context))
        return LocalAdbIdentityAccess(read = {
            if (!hasSavedRecord(context)) null else read(file)
        }, create = { create(file) })
    }

    private fun read(file: AtomicFile): Pair<PrivateKey, X509Certificate> {
        val record = file.openRead().use { stream ->
            val bytes = stream.readBytes(); require(bytes.size <= 32_768)
            JSONObject(PairingStorageCipher.open(bytes.toString(Charsets.UTF_8)))
        }
        require(record.getInt("version") == 1)
        val privateBytes = Base64.decode(record.getString("private"), Base64.NO_WRAP)
        val key = try { KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(privateBytes)) }
            finally { privateBytes.fill(0) }
        val cert = CertificateFactory.getInstance("X.509").generateCertificate(
            Base64.decode(record.getString("certificate"), Base64.NO_WRAP).inputStream()) as X509Certificate
        cert.checkValidity(); cert.verify(cert.publicKey)
        val probe = "Android Relay local ADB identity".toByteArray()
        val signed = Signature.getInstance("SHA256withRSA").run { initSign(key); update(probe); sign() }
        check(Signature.getInstance("SHA256withRSA").run { initVerify(cert); update(probe); verify(signed) })
        return key to cert
    }

    private fun create(file: AtomicFile): Pair<PrivateKey, X509Certificate> {
        val pair = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
        val now = System.currentTimeMillis()
        val name = X500Name("CN=Android Relay")
        val cert = JcaX509CertificateConverter().getCertificate(JcaX509v3CertificateBuilder(
            name, BigInteger.valueOf(now), Date(now - 86_400_000),
            Date(now + 25L * 365 * 86_400_000), name, pair.public
        ).build(JcaContentSignerBuilder("SHA256withRSA").build(pair.private)))
        val record = JSONObject().put("version", 1)
            .put("private", Base64.encodeToString(pair.private.encoded, Base64.NO_WRAP))
            .put("certificate", Base64.encodeToString(cert.encoded, Base64.NO_WRAP)).toString()
        val encrypted = PairingStorageCipher.seal(record).toByteArray()
        val stream = file.startWrite()
        try { stream.write(encrypted); file.finishWrite(stream) }
        catch (error: Throwable) { file.failWrite(stream); throw error }
        return pair.private to cert
    }
}
