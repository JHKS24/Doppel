package local.androidrelay.companion.relay

import local.androidrelay.companion.RelayIdentity

import android.content.Context
import local.androidrelay.companion.adb.OnDeviceAdb
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.SafeTransferStore
import local.androidrelay.companion.protocolv2.*
import java.io.File
import java.io.FileOutputStream

internal object GatewayUpdates {
    private val installing = mutableSetOf<String>()
    internal const val MAX_APK_BYTES = 256L * 1024 * 1024
    internal fun validateAPKSize(size: Long) { require(size in 1..MAX_APK_BYTES) { "size" } }
    internal fun transferID(resourceID: String): String {
        require(resourceID.matches(Regex("[0-9a-f]{32}"))) { "invalid" }
        return "${resourceID.substring(0, 8)}-${resourceID.substring(8, 12)}-${resourceID.substring(12, 16)}-${resourceID.substring(16, 20)}-${resourceID.substring(20)}"
    }
    fun cleanup(context: Context, pairing: String, command: V2GatewayOperation,
                cleanupBulk: (String, String) -> Unit = RelayBulkRouter::cleanupUpdate) {
        GatewayProtocol.validate(command)
        val id = checkNotNull(command.resourceID)
        val transfer = transferID(id)
        if (command.parameters["scope"] == "staged") {
            synchronized(installing) { check("$pairing/$id" !in installing) { "busy" } }
            cleanupBulk(pairing, transfer)
            removeStaged(context, pairing, id)
        } else {
            val owned = java.util.concurrent.CopyOnWriteArrayList<java.io.Closeable>()
            try {
                val shell = OnDeviceAdb.openGateway(context, 0x01000001, 1048576,
                    "host::features=shell_v2;\u0000".toByteArray(Charsets.UTF_8)) { owned.add(it) }
                val path = "/data/local/tmp/android-relay-companion-update-$transfer.apk"
                val response = StringBuilder()
                shell.readShell("rm -f '$path' && test ! -e '$path' && printf cleaned", 3000) {
                    check(response.length + it.size <= 128) { "size" }; response.append(String(it, Charsets.UTF_8)); false
                }
                check(response.toString() == "cleaned") { "unavailable" }
            } finally { owned.forEach { runCatching { it.close() } } }
        }
    }
    internal fun removeStaged(context: Context, pairing: String, id: String) = synchronized(installing) {
        transferID(id)
        check("$pairing/$id" !in installing) { "busy" }
        val root = directory(context, pairing)
        for (suffix in listOf(".apk", ".apk.part")) {
            val file = File(root, id + suffix)
            check(!file.exists() || file.delete()) { "space" }
            check(!file.exists()) { "space" }
        }
    }
    private fun directory(context: Context, pairing: String): File {
        require(pairing.matches(Regex("[0-9a-f-]{36}"))) { "invalid" }
        return File(context.filesDir, "gateway-updates/$pairing").apply { check(mkdirs() || isDirectory) }
    }
    fun stage(context: Context, pairing: String, offer: V2TransferOffer, body: File) {
        require(offer.purpose == V2TransferPurpose.COMPANIONUPDATE) { "permission" }
        validateAPKSize(offer.size)
        require(body.length() == offer.size.toLong()) { "size" }
        val root = directory(context, pairing)
        root.listFiles().orEmpty().filter { System.currentTimeMillis() - it.lastModified() > 86_400_000 }.forEach { it.delete() }
        val file = File(root, offer.transferID.replace("-", "") + ".apk")
        if (file.isFile) {
            require(SafeTransferStore.hash(body) == offer.sha256) { "corrupt" }
            require(SafeTransferStore.hash(file) == offer.sha256) { "source_changed" }
            return
        }
        val part = File(root, file.name + ".part")
        try {
            val digest = java.security.MessageDigest.getInstance("SHA-256")
            java.security.DigestInputStream(body.inputStream(), digest).use { input ->
                FileOutputStream(part).use { output -> input.copyTo(output); output.fd.sync() }
            }
            require(V2Bytes.hex(digest.digest()) == offer.sha256) { "corrupt" }
            check(part.setReadOnly() && part.renameTo(file)) { "space" }
        } finally { part.delete() }
    }
    fun reserveInstall(pairing: String, resource: String): java.io.Closeable {
        val key = "$pairing/$resource"
        synchronized(installing) {
            check(installing.isEmpty()) { "busy" }
            installing.add(key)
        }
        return java.io.Closeable { synchronized(installing) { installing.remove(key) } }
    }
    fun install(context: Context, pairing: String, command: V2GatewayOperation,
        admitted: () -> Boolean, reply: (V2GatewayResult) -> Boolean) {
        GatewayProtocol.validate(command)
        check(admitted() && ProductSettings(context).companionUpdateDeliveryAllowed) { "permission" }
        val file=File(directory(context,pairing),checkNotNull(command.resourceID)+".apk")
        check(file.isFile) { "not_found" }
        val reservation = reserveInstall(pairing, checkNotNull(command.resourceID))
        try {
            RelayExecution.updates.execute {
                try {
                    CompanionPackageInstaller.install(context, pairing, command, file, admitted)
                    if (admitted()) reply(V2GatewayResult(requestID=command.requestID,ok=true,resourceID=command.resourceID))
                } catch(error: Exception) {
                    RelayFailureDiagnostics.update(2)
                    if (admitted()) reply(V2GatewayResult(requestID=command.requestID,ok=false,resourceID=command.resourceID,
                        code=GatewayProtocol.errorCode(error)))
                } finally {
                    reservation.close()
                }
            }
        } catch(error:Exception) {
            reservation.close()
            throw error
        }
    }
    internal fun validateIdentity(expectedPackage: String, archivePackage: String, installedVersion: Long, archiveVersion: Long,
                                  requestedVersion: Long, installedSigners: Set<String>?, archiveSigners: Set<String>?) {
        require(expectedPackage == RelayIdentity.packageName && archivePackage == expectedPackage &&
            installedVersion > 0 && archiveVersion in 1..Int.MAX_VALUE.toLong() &&
            archiveVersion == requestedVersion && archiveVersion > installedVersion) { "permission" }
        require(!installedSigners.isNullOrEmpty() && installedSigners == archiveSigners) { "authentication" }
    }
}
