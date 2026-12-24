package local.androidrelay.companion.product

import android.content.Context

data class ProductResourceSnapshot(val cpuPercent: Double?, val memoryBytes: Long?, val gpuPercent: Double?,
    val batteryDischargeWatts: Double?, val charging: Boolean, val temperatureCelsius: Double?,
    val cpuPowerWatts: Double? = null, val scope: String = "relay-main-process",
    val unsupportedReasons: Map<String,String> = mapOf("gpu" to "app_gpu_unavailable", "cpuPower" to "app_energy_unavailable"),
    val sampledAtMillis: Long = System.currentTimeMillis(), val seriesIdentity: String = "main-process",
    val diskReadBytes: Long? = null, val diskWriteBytes: Long? = null,
    val diskReadBytesPerSecond: Double? = null, val diskWriteBytesPerSecond: Double? = null)
internal class ProductResourceIoDelta(private val maximumGapMilliseconds: Long = 10_000) {
    private var previous: Triple<String,Long,Long>? = null
    fun read(identity: String, bytes: Long?, wall: Long): Double? {
        if (bytes == null || bytes < 0 || wall < 0) { previous = null; return null }
        val old = previous
        previous = Triple(identity,bytes,wall)
        return if (old != null && old.first == identity && bytes >= old.second &&
            wall > old.third && wall-old.third <= maximumGapMilliseconds)
            (bytes-old.second).toDouble()*1000/(wall-old.third) else null
    }
}
internal data class ProductResourceIoCounters(val readBytes: Long?, val writeBytes: Long?) {
    val unsupportedReasons: Map<String,String> get() = buildMap {
        if (readBytes == null) put("diskRead","app_disk_io_unavailable")
        if (writeBytes == null) put("diskWrite","app_disk_io_unavailable")
    }
    companion object {
        fun parse(raw: String): ProductResourceIoCounters {
            val fields = raw.lineSequence().mapNotNull { line ->
                val parts = line.split(':',limit=2)
                if(parts.size==2) parts[0].trim() to parts[1].trim() else null
            }.groupBy({ it.first },{ it.second })
            fun counter(key: String) = fields[key]?.singleOrNull()?.toLongOrNull()?.takeIf { it >= 0 }
            return ProductResourceIoCounters(counter("read_bytes"),counter("write_bytes"))
        }
    }
}
internal class ProductResourceCpuDelta(private val maximumGapMilliseconds: Long = 10_000) {
    private var oldPid: Int? = null
    private var oldCpu = 0L; private var oldWall = 0L
    fun read(pid: Int, cpu: Long, wall: Long): Double? {
        if (cpu < 0 || wall < 0) { oldPid = null; return null }
        val result = if (oldPid == pid && cpu >= oldCpu && wall > oldWall && wall-oldWall <= maximumGapMilliseconds) (cpu-oldCpu).toDouble()/(wall-oldWall)*100 else null
        oldPid = pid; oldCpu = cpu; oldWall = wall
        return result?.takeIf { it.isFinite() && it >= 0 }
    }
}
object ProductResourceMonitor {
    private var engine: ProductResourceEngine? = null
    @Synchronized internal fun engine(context: Context): ProductResourceEngine = engine ?: ProductResourceEngine(context.applicationContext).also { engine=it }
    fun initialize(context: Context) { engine(context).reconcileOnMain() }
    fun options(context: Context): ProductResourceOptions {
        val p=context.getSharedPreferences("product_resource_monitor",Context.MODE_PRIVATE)
        return p.getString("optionsV1",null)?.let { runCatching { ProductResourceOptions.parse(it) }.getOrNull() }
            ?: ProductResourceOptions(enabled=p.getBoolean("enabled",false))
    }
    fun updateOptions(context: Context, value: ProductResourceOptions) {
        val next=value.validated();val old=options(context);if(next==old)return
        val p=context.getSharedPreferences("product_resource_monitor",Context.MODE_PRIVATE)
        if(!p.edit().putString("optionsV1",next.json().toString()).putBoolean("enabled",next.enabled).commit()) {
            p.edit().putString("optionsV1",old.json().toString()).putBoolean("enabled",old.enabled).commit();error("unavailable")
        }
        engine(context).update(next)
    }
    fun enabled(context: Context)=options(context).enabled
    fun setEnabled(context: Context,value:Boolean)=updateOptions(context,options(context).copy(enabled=value))
    fun setAppVisible(context: Context,visible:Boolean)=engine(context).setAppVisible(visible)
    fun setVisible(context: Context,visible:Boolean,owner:String)=engine(context).setVisible(visible,owner)
    fun addListener(context:Context,owner:String,listener:(ProductResourceSnapshot?)->Unit)=engine(context).addListener(owner,listener)
    @Synchronized fun removeListener(owner:String){engine?.removeListener(owner)}
    fun sample(context:Context):ProductResourceSnapshot = engine(context).latest ?: ProductResourceSnapshot(null,null,null,null,false,null)
    fun history(context:Context,period:ProductResourcePeriod,nowMillis:Long=System.currentTimeMillis(),callback:(ProductResourceHistoryComparison)->Unit)=engine(context).history(period,nowMillis,callback)
    fun clearHistory(context:Context,callback:()->Unit={})=clearHistoryResult(context) { cleared -> if(cleared)callback() }
    fun clearHistoryResult(context:Context,callback:(Boolean)->Unit)=engine(context).clear(callback)
    internal fun discharge(currentMicroamps: Long?, voltageMillivolts: Int?, charging: Boolean, externalPower: Boolean = false): Double? {
        if (charging || externalPower || currentMicroamps == null || currentMicroamps == Long.MIN_VALUE || currentMicroamps > 0 ||
            currentMicroamps < -100_000_000 || voltageMillivolts == null || voltageMillivolts !in 1..100_000) return null
        return -currentMicroamps.toDouble()*voltageMillivolts/1_000_000_000
    }
}
