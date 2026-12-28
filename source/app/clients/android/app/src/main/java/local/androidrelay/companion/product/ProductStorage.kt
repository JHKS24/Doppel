package local.androidrelay.companion.product

import android.content.Context
import java.io.File
import java.nio.file.Files

data class ProductStorageSnapshot(val applicationBytes: Long, val dataBytes: Long, val cacheBytes: Long, val totalBytes: Long, val receiveFolder: String)
internal data class ProductCachePolicy(val limitMiB: Int = 32, val automaticCleanup: Boolean = true, val retentionDays: Int = 7) {
    companion object {
        val limits = listOf(16, 32, 64, 128)
        val days = listOf(1, 7, 30, 90)
        val allowedLimits = 8..1024
    }
}
internal class ProductIconCache(private val cacheRoot: File, private val now: () -> Long = System::currentTimeMillis, private val measure: (File) -> Long = ProductStorageFiles::bytes) {
    private var accountedBytes: Long? = null
    private var reconciledPolicy: ProductCachePolicy? = null
    private val known = linkedMapOf<String, File>()
    private fun remove(file: File) {
        check(safe(file)) { "unavailable" }
        val size = file.length(); check(file.delete()) { "unavailable" }
        accountedBytes = accountedBytes?.minus(size)
        known.remove(file.path); touched.remove(file.path); lastUse.remove(file.path)
    }
    private val touched = HashMap<String, Long>()
    private val lastUse = HashMap<String, Long>()
    private val directory get() = File(cacheRoot, "launcher-icons")
    private fun safe(file: File): Boolean = !Files.isSymbolicLink(file.toPath()) && file.canonicalFile.parentFile == directory.canonicalFile && file.isFile
    private fun prepare() {
        check(!Files.isSymbolicLink(cacheRoot.toPath()) && !Files.isSymbolicLink(directory.toPath())) { "unavailable" }
        check(directory.isDirectory || directory.mkdirs()) { "unavailable" }
        check(directory.canonicalFile.parentFile == cacheRoot.canonicalFile) { "unavailable" }
    }
    fun bytes(): Long = ProductStorageFiles.bytes(directory)
    fun clear() { prepare(); checkNotNull(directory.listFiles()) { "unavailable" }.forEach { check(safe(it)) { "unavailable" }; check(it.delete()) { "unavailable" } }; touched.clear(); lastUse.clear(); known.clear(); accountedBytes = null; reconciledPolicy = null }
    fun trim(policy: ProductCachePolicy, reserving: Long = 0) {
        prepare()
        accountedBytes = measure(directory)
        reconciledPolicy = policy
        val current = now()
        val files = directory.listFiles()?.sortedBy { lastUse[it.path] ?: it.lastModified() } ?: throw IllegalStateException("unavailable")
        known.clear(); files.forEach { known[it.path] = it }
        for (file in files) {
            check(safe(file)) { "unavailable" }
            val used = lastUse[file.path] ?: file.lastModified()
            if (checkNotNull(accountedBytes) + reserving > policy.limitMiB * 1_048_576L || (policy.automaticCleanup && (used > current || current - used >= policy.retentionDays * 86_400_000L))) {
                remove(file)
            }
        }
    }
    private fun touch(file: File, current: Long) {
        runCatching { file.setLastModified(current) }
        touched[file.path] = current
    }
    fun icon(packageName: String, revision: Long, policy: ProductCachePolicy, render: () -> ByteArray): ByteArray {
        prepare()
        val file = File(directory, "$packageName-$revision.png")
        if (safe(file) && policy.automaticCleanup && now() - (lastUse[file.path] ?: file.lastModified()) >= policy.retentionDays * 86_400_000L) {
            remove(file)
        }
        if (safe(file) && file.length() in 1..65_536) {
            val bytes = file.readBytes(); val current = now(); lastUse[file.path] = current
            if (current - (touched[file.path] ?: file.lastModified()) >= 60_000) {
                touch(file, current)
            }
            return bytes
        }
        val data = render()
        if (data.isEmpty() || data.size > 65_536 || data.size > policy.limitMiB * 1_048_576L) return data
        if (accountedBytes == null || reconciledPolicy != policy || checkNotNull(accountedBytes) + data.size > policy.limitMiB * 1_048_576L)
            trim(policy, data.size.toLong())
        if (checkNotNull(accountedBytes) + data.size > policy.limitMiB * 1_048_576L) return data
        val temp = File.createTempFile("icon-", ".pending", directory)
        try {
            temp.outputStream().use { it.write(data); it.flush() }
            check(temp.length() == data.size.toLong() && temp.readBytes().contentEquals(data)) { "unavailable" }
            val previousSize = if (safe(file)) file.length() else 0L
            check(temp.renameTo(file)) { "unavailable" }
            accountedBytes = checkNotNull(accountedBytes) + data.size - previousSize
            known[file.path] = file
            val current = now()
            lastUse[file.path] = current
            touch(file, current)
            known.values.filter { it.name.startsWith("$packageName-") && it != file }.toList().forEach(::remove)
        } finally { if (temp.exists()) check(temp.delete()) { "unavailable" } }
        return data
    }
}
internal object ProductStorageFiles {
    fun bytes(root: File): Long {
        if (!root.exists()) return 0
        var total = 0L
        fun visit(file: File) {
            if (Files.isSymbolicLink(file.toPath())) return
            if (file.isDirectory) (file.listFiles() ?: throw IllegalStateException("unavailable")).forEach(::visit)
            else if (file.isFile) total = Math.addExact(total, file.length())
        }
        visit(root); return total
    }
    fun validFolder(name: String): Boolean = name.codePointCount(0, name.length) in 1..64 && name != "." && name != ".." &&
        name.none { it == '/' || it == '\\' || it.isISOControl() }
}
object ProductStorage {
    const val UNIT = 1_024
    private val lock = Any()
    private var owner: File? = null
    private var icons: ProductIconCache? = null
    private var startupAt = Long.MIN_VALUE
    fun startup(context: Context) = synchronized(lock) {
        val elapsed = android.os.SystemClock.elapsedRealtime()
        if (startupAt == Long.MAX_VALUE || (startupAt != Long.MIN_VALUE && elapsed - startupAt < 60_000)) return@synchronized
        startupAt = elapsed
        if (runCatching { cache(context).trim(policy(context)) }.isSuccess) startupAt = Long.MAX_VALUE
    }
    private fun cache(context: Context): ProductIconCache {
        val root = context.cacheDir.canonicalFile
        if (owner != root) { owner = root; icons = ProductIconCache(root) }
        return icons!!
    }
    private fun prefs(context: Context) = context.getSharedPreferences("product_storage", Context.MODE_PRIVATE)
    internal fun policy(context: Context): ProductCachePolicy {
        val stored = prefs(context)
        val start = ProductCachePolicy()
        fun number(key: String, default: Int) = runCatching { stored.getInt(key, default) }.getOrDefault(default)
        val limit = if (stored.contains(CACHE_LIMIT)) number(CACHE_LIMIT, start.limitMiB) else
            number("limitMiB", start.limitMiB).coerceIn(ProductCachePolicy.allowedLimits)
        val cleanup = if (stored.contains(CACHE_CLEANUP)) CACHE_CLEANUP else "automaticCleanup"
        val days = if (stored.contains(CACHE_DAYS)) CACHE_DAYS else "retentionDays"
        return ProductCachePolicy(limit.takeIf { it in ProductCachePolicy.allowedLimits } ?: start.limitMiB,
            runCatching { stored.getBoolean(cleanup, start.automaticCleanup) }.getOrDefault(start.automaticCleanup),
            number(days, start.retentionDays).takeIf { it in ProductCachePolicy.days } ?: start.retentionDays)
    }
    internal fun setPolicy(context: Context, edit: ProductCachePolicy.() -> ProductCachePolicy) = synchronized(lock) {
        val now = policy(context)
        val next = now.edit()
        require(next.limitMiB in ProductCachePolicy.allowedLimits && next.retentionDays in ProductCachePolicy.days)
        if (next.limitMiB != now.limitMiB) save(context, CACHE_LIMIT, next.limitMiB)
        if (next.automaticCleanup != now.automaticCleanup) save(context, CACHE_CLEANUP, next.automaticCleanup)
        if (next.retentionDays != now.retentionDays) save(context, CACHE_DAYS, next.retentionDays)
        cache(context).trim(next)
    }
    private const val CACHE_LIMIT = "cacheLimitMB"
    private const val CACHE_CLEANUP = "cacheCleanup"
    private const val CACHE_DAYS = "cacheDays"
    fun receiveFolder(context: Context): String = prefs(context).getString("receiveFolder", local.androidrelay.companion.RelayIdentity.displayName)?.takeIf(ProductStorageFiles::validFolder) ?: local.androidrelay.companion.RelayIdentity.displayName
    fun snapshot(context: Context): ProductStorageSnapshot = synchronized(lock) {
        val owned = cache(context)
        val application = ProductStorageFiles.bytes(File(context.applicationInfo.sourceDir)) + (context.applicationInfo.splitSourceDirs?.sumOf { ProductStorageFiles.bytes(File(it)) } ?: 0)
        val data = ProductStorageFiles.bytes(File(context.applicationInfo.dataDir))
        ProductStorageSnapshot(application, data, owned.bytes(), Math.addExact(application,data), receiveFolder(context))
    }
    private fun save(context: Context, key: String, value: Any) {
        val p = prefs(context); val before = p.all[key]
        fun edit(next: Any?) = p.edit().apply { when (next) { is Int -> putInt(key,next); is Boolean -> putBoolean(key,next); is String -> putString(key,next); null -> remove(key); else -> error("unavailable") } }
        if (!edit(value).commit()) { edit(before).commit(); throw IllegalStateException("unavailable") }
    }
    fun clearCache(context: Context) = synchronized(lock) { cache(context).clear() }
    fun setReceiveFolder(context: Context, value: String) {
        require(ProductStorageFiles.validFolder(value))
        save(context, "receiveFolder", value)
    }
    fun maintain(context: Context) = synchronized(lock) { cache(context).trim(policy(context)) }
    fun icon(context: Context, packageName: String, revision: Long, render: () -> ByteArray): ByteArray = synchronized(lock) { cache(context).icon(packageName, revision, policy(context), render) }
}
