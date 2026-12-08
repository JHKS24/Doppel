package local.androidrelay.companion.adb

import android.content.Context
import android.content.pm.PackageManager
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

internal object RetainedSelfUpdateInstaller {
    private val shellContext: Context by lazy {
        val thread = Class.forName("android.app.ActivityThread").getMethod("systemMain").invoke(null)
        thread.javaClass.getMethod("getSystemContext").invoke(thread) as Context
    }
    fun initialize() { shellContext }
    fun context(): Context = shellContext
    fun identity(info: android.content.pm.PackageInfo): RetainedPackageIdentity {
        val application = checkNotNull(info.applicationInfo) { "corrupt" }
        val signers = info.signingInfo?.apkContentsSigners?.map {
            MessageDigest.getInstance("SHA-256").digest(it.toByteArray()).joinToString("") { b -> "%02x".format(b) }
        }?.toSet().orEmpty()
        return RetainedPackageIdentity(info.packageName, application.uid, info.longVersionCode, application.sourceDir ?: "", signers)
    }
    fun installed(manager: PackageManager) = identity(manager.getPackageInfo(RetainedSelfUpdateProfile.PACKAGE, PackageManager.GET_SIGNING_CERTIFICATES))
    fun hash(file: File): String = FileInputStream(file).use { input ->
        val digest = MessageDigest.getInstance("SHA-256");val buffer = ByteArray(32768)
        while(true) { val n=input.read(buffer);if(n<0) break;digest.update(buffer,0,n) }
        digest.digest().joinToString("") { "%02x".format(it) }
    }
    fun run(sourceAPK: String, ownerUID: Int, profile: RetainedSelfUpdateProfile, incoming: ParcelFileDescriptor,
        own: (java.io.Closeable) -> Unit, live: () -> Boolean,
        committing: (RetainedPackageIdentity) -> Unit,
        successor: (RetainedPackageIdentity) -> Unit): String {
        if(android.os.Build.VERSION.SDK_INT < 31) return "capability_required"
        val manager = context().packageManager
        val installed = installed(manager)
        val sourceStat = Os.fstat(incoming.fileDescriptor)
        require(OsConstants.S_ISREG(sourceStat.st_mode) && sourceStat.st_size == profile.bytes &&
            Os.fcntlInt(incoming.fileDescriptor, OsConstants.F_GETFL, 0) and OsConstants.O_ACCMODE == OsConstants.O_RDONLY) { "invalid" }
        val directory = File("/data/local/tmp", ".android-relay-update-" + java.util.UUID.randomUUID().toString())
        Os.mkdir(directory.path,448)
        val staged = File(directory,"verified.apk")
        var readOnly: ParcelFileDescriptor? = null
        try {
            val outputFD = Os.open(staged.path, OsConstants.O_CREAT or OsConstants.O_EXCL or OsConstants.O_NOFOLLOW or OsConstants.O_WRONLY, 384)
            FileOutputStream(outputFD).use { output ->
                ParcelFileDescriptor.AutoCloseInputStream(incoming).use { input -> RetainedSelfUpdateContract.copy(input,output,profile,live) }
                output.fd.sync()
            }
            Os.chmod(staged.path,256)
            val archive = manager.getPackageArchiveInfo(staged.path,PackageManager.GET_SIGNING_CERTIFICATES) ?: error("corrupt")
            RetainedSelfUpdateContract.verifyReplacement(installed,identity(archive),ownerUID,sourceAPK,profile)
            require(hash(staged)==profile.hash) { "corrupt" }
            readOnly=ParcelFileDescriptor.open(staged,ParcelFileDescriptor.MODE_READ_ONLY).also(own)
            check(staged.delete()) { "space" };check(directory.delete()) { "space" }
            check(live()) { "expired" };committing(installed)
            val process=ProcessBuilder("/system/bin/cmd","package","install","--user","0","-r","-S",profile.bytes.toString())
                .redirectErrorStream(true).start()
            own(java.io.Closeable { RetainedShellProcessCleanupExecutor.finish(process) {} })
            val output = java.util.concurrent.CompletableFuture<String>()
            Thread({
                try {
                    val result=StringBuilder();val buffer=ByteArray(1024)
                    process.inputStream.use { input -> while(true) {
                        val n=input.read(buffer);if(n<0) break;check(result.length+n<=8192) { "size" };result.append(String(buffer,0,n,Charsets.US_ASCII))
                    } };output.complete(result.toString())
                } catch(error:Exception) { output.completeExceptionally(error) }
            },"shell-self-update-receipt").apply { isDaemon=true;start() }
            ParcelFileDescriptor.AutoCloseInputStream(checkNotNull(readOnly)).use { input ->
                process.outputStream.use { stream -> RetainedSelfUpdateContract.copy(input,stream,profile,live) }
            };readOnly=null
            val remaining=retainedShellRemaining(profile.expires,SystemClock.elapsedRealtime())
            check(remaining>0 && process.waitFor(remaining,TimeUnit.MILLISECONDS)) { "timeout" }
            val receipt=output.get(retainedShellRemaining(profile.expires,SystemClock.elapsedRealtime()).coerceAtLeast(1),TimeUnit.MILLISECONDS)
            if(process.exitValue()!=0 || receipt.trim()!="Success") {
                return if(receipt.contains("INSTALL_FAILED_INSUFFICIENT_STORAGE")) "space" else "unavailable"
            }
            check(live()) { "expired" }
            val next=installed(manager)
            RetainedSelfUpdateContract.verifySuccessor(next,ownerUID,installed.signers,profile)
            require(hash(File(next.apk))==profile.hash) { "corrupt" }
            successor(next)
            return "success"
        } finally {
            runCatching { readOnly?.close() };staged.delete();directory.delete();runCatching { incoming.close() }
        }
    }
}
