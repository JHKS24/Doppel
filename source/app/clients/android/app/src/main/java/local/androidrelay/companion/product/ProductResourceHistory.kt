package local.androidrelay.companion.product

import org.json.JSONObject
import org.json.JSONArray
import java.io.File
import java.io.ByteArrayOutputStream
import java.util.TreeMap
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import java.util.UUID
import kotlin.math.*

enum class ProductResourceMetric(val wire: String) {
    CPU("cpu"), MEMORY("memory"), GPU("gpu"), CPU_POWER("cpuPower"), DISK_READ("diskRead"), DISK_WRITE("diskWrite");
    val isDiskIO get() = this == DISK_READ || this == DISK_WRITE
}
enum class ProductResourcePeriod(val days: Int) { DAY(1), WEEK(7), MONTH(30) }
data class ProductResourceOptions(val enabled: Boolean = false,
    val visibleMetrics: Set<ProductResourceMetric> = ProductResourceMetric.entries.toSet(),
    val intervalSeconds: Int = 2, val recordEnabled: Boolean = false, val backgroundRecordEnabled: Boolean = false,
    val retentionDays: Int = 90, val maximumBytes: Long = 32L*1024*1024) {
    fun validated() = copy(intervalSeconds=intervalSeconds.takeIf { it in setOf(1,2,5,10,30) } ?: 2,
        retentionDays=retentionDays.takeIf { it in setOf(7,30,90) } ?: 90,
        maximumBytes=maximumBytes.takeIf { it in setOf(16L,32L,64L).map { n -> n*1024*1024 } } ?: 32L*1024*1024)
    fun json() = JSONObject().put("enabled",enabled).put("visibleMetrics",JSONArray(visibleMetrics.map { it.wire }))
        .put("intervalSeconds",intervalSeconds).put("recordEnabled",recordEnabled).put("backgroundRecordEnabled",backgroundRecordEnabled)
        .put("retentionDays",retentionDays).put("maximumBytes",maximumBytes)
    companion object {
        fun parse(raw: String): ProductResourceOptions { val j=JSONObject(raw); val m=j.optJSONArray("visibleMetrics")
            return ProductResourceOptions(j.optBoolean("enabled"),if(m==null) ProductResourceMetric.entries.toSet() else
                (0 until m.length()).mapNotNull { index -> ProductResourceMetric.entries.firstOrNull { it.wire==m.optString(index) } }.toSet(),
                j.optInt("intervalSeconds",2),j.optBoolean("recordEnabled"),j.optBoolean("backgroundRecordEnabled"),
                j.optInt("retentionDays",90),j.optLong("maximumBytes",32L*1024*1024)).validated() }
    }
}
data class ProductResourceMetricSummary(val weightedSum: Double=0.0,val weight: Double=0.0,val maximum: Double?=null,
    val sampleCount: Int=0,val coverageSeconds: Double=0.0) {
    val average: Double? get()=if(weight>0) weightedSum/weight else null
    fun add(v:Double,seconds:Double):ProductResourceMetricSummary { if(!v.isFinite()||v<0||v>1e30||!seconds.isFinite()||seconds<0)return this
        val w=seconds;return copy(weightedSum=weightedSum+v*w,weight=weight+w,maximum=max(maximum?:v,v),sampleCount=sampleCount+1,coverageSeconds=coverageSeconds+seconds) }
    fun merge(v:ProductResourceMetricSummary)=ProductResourceMetricSummary(weightedSum+v.weightedSum,weight+v.weight,
        v.maximum?.let { max(maximum?:it,it) } ?: maximum,sampleCount+v.sampleCount,coverageSeconds+v.coverageSeconds)
    fun json()=JSONObject().put("sum",weightedSum).put("weight",weight).put("max",maximum?:JSONObject.NULL).put("count",sampleCount).put("coverage",coverageSeconds)
    companion object { fun parse(j:JSONObject)=ProductResourceMetricSummary(j.getDouble("sum"),j.getDouble("weight"),if(j.isNull("max"))null else j.getDouble("max"),j.getInt("count"),j.getDouble("coverage")) }
}
data class ProductResourceHistoryPoint(val startMillis:Long,val endMillis:Long,val segment:String,val metrics:Map<ProductResourceMetric,ProductResourceMetricSummary>,val measurementIdentity:String?=null,
    val unsupportedReasons:Map<String,String> = emptyMap()) {
    fun json():JSONObject { val m=JSONObject();metrics.forEach { (k,v)->m.put(k.wire,v.json()) };return JSONObject().put("start",startMillis).put("end",endMillis).put("segment",segment).put("metrics",m).put("measurementIdentity",measurementIdentity?:JSONObject.NULL)
        .put("unsupportedReasons",JSONObject(unsupportedReasons)) }
    companion object { fun parse(j:JSONObject):ProductResourceHistoryPoint { val m=j.getJSONObject("metrics");val reasons=j.optJSONObject("unsupportedReasons");return ProductResourceHistoryPoint(j.getLong("start"),j.getLong("end"),j.getString("segment"),
        ProductResourceMetric.entries.mapNotNull { k->m.optJSONObject(k.wire)?.let { k to ProductResourceMetricSummary.parse(it) } }.toMap(),j.optString("measurementIdentity").takeIf { !j.isNull("measurementIdentity") && it.isNotEmpty() },
        ProductResourceMetric.entries.mapNotNull { k->reasons?.optString(k.wire)?.takeIf { it.isNotEmpty() }?.let { k.wire to it } }.toMap()) } }
}
data class ProductResourceHistoryWindow(val startMillis:Long,val endMillis:Long,val points:List<ProductResourceHistoryPoint>,val metrics:Map<ProductResourceMetric,ProductResourceMetricSummary>,val summaryUnavailableReason:String?=null,
    val unsupportedReasons:Map<String,String> = emptyMap())
data class ProductResourceHistoryComparison(val current:ProductResourceHistoryWindow,val previous:ProductResourceHistoryWindow,val unavailableReason:String?=null)
internal object ProductResourceRunPolicy {
    fun runs(o:ProductResourceOptions,visible:Boolean,appVisible:Boolean,off:Boolean=false)=!off&&((o.enabled&&visible)||(o.recordEnabled&&(appVisible||o.backgroundRecordEnabled)))
}
internal class ProductResourceHistoryStore(private val root:File,private val build:String="test") {
    private val dirty=linkedMapOf<Long,MutableList<ProductResourceHistoryPoint>>()
    private var last:Triple<Long,Long,String>?=null
    private var segment=UUID.randomUUID().toString()
    private var measurementIdentity=UUID.randomUUID().toString()
    private var measurementBasis:String?=null
    private var clockEpoch="initial"
    private var clockReference:Pair<Long,Long>?=null
    private var clockAnchorHour:Long?=null
    private var persistedClockEpoch="initial"
    private var runGeneration=0L
    private var finishedGeneration:Long?=null
    private var lastFlush:Long?=null
    private val rolled=mutableSetOf<Long>()
    private var initialized=false
    var unavailableReason:String?=null;private set
    var filesystemPasses=0;private set
    private fun verifyAncestors(){
        filesystemPasses++
        var path=root.toPath().toAbsolutePath().normalize()
        while(true){
            if(java.nio.file.Files.exists(path,java.nio.file.LinkOption.NOFOLLOW_LINKS)){
                check(!java.nio.file.Files.isSymbolicLink(path)&&java.nio.file.Files.isDirectory(path,java.nio.file.LinkOption.NOFOLLOW_LINKS)){"unsafe_history"}
            }
            path=path.parent?:break
        }
    }
    private fun prepare(){verifyAncestors();check(root.mkdirs()||root.isDirectory);verifyAncestors()
        if(!initialized){
            for(h in checkNotNull(root.listFiles()).mapNotNull(::hour).sortedDescending()){
                val clock=try{check(regularSize(file(h))<=1024*1024);decodeShard(file(h)).optJSONObject("clockState")?.let {
                    val epoch=it.getString("epoch");val wall=it.getLong("wall");val mono=it.getLong("monotonic")
                    check(epoch.length in 1..64&&wall in 0..32503680000000L&&mono>=0);epoch to (wall to mono)}}catch(_:Exception){continue}
                clockAnchorHour=h
                if(clock!=null){clockEpoch=clock.first;persistedClockEpoch=clock.first;clockReference=clock.second}
                break
            }
            initialized=true
        }
    }
    private fun file(hour:Long)=File(root,"$hour.relaymetric")
    private fun hour(f:File):Long?=f.nameWithoutExtension.toLongOrNull()?.takeIf {
        f.extension=="relaymetric"&&it in 0..(32503680000000L/3600000)&&it.toString()==f.nameWithoutExtension
    }
    private fun regularSize(f:File):Long {
        val attr=java.nio.file.Files.readAttributes(f.toPath(),java.nio.file.attribute.BasicFileAttributes::class.java,java.nio.file.LinkOption.NOFOLLOW_LINKS)
        check(attr.isRegularFile&&!attr.isSymbolicLink&&attr.size()>=0){"unsafe_history"};return attr.size()
    }
    private class Inventory {
        var bytes = 0L
        val hours = TreeMap<Long, Long>()
        fun record(hour: Long, size: Long?) {
            bytes = Math.addExact(bytes - (hours[hour] ?: 0), size ?: 0)
            if (size == null) hours.remove(hour) else hours[hour] = size
        }
    }
    private fun inventory(): Inventory {
        verifyAncestors()
        val result = Inventory()
        if (!root.exists()) return result
        for (entry in checkNotNull(root.listFiles())) {
            val size = regularSize(entry)
            result.bytes = Math.addExact(result.bytes, size)
            hour(entry)?.let { result.hours[it] = size }
        }
        return result
    }
    fun storageBytes():Long=try{inventory().bytes}catch(_:Exception){unavailableReason="history_unavailable";Long.MAX_VALUE}
    private fun decodeShard(file: File): JSONObject {
        val data = file.readBytes()
        if (data.size < 2 || data[0] != 0x1f.toByte() || data[1] != 0x8b.toByte()) return JSONObject(data.toString(Charsets.UTF_8))
        val output = ByteArrayOutputStream()
        GZIPInputStream(data.inputStream()).use { stream ->
            val buffer = ByteArray(8192)
            while (true) {
                val n = stream.read(buffer)
                if (n < 0) break
                check(output.size() + n <= 1024 * 1024)
                output.write(buffer, 0, n)
            }
        }
        return JSONObject(output.toString("UTF-8"))
    }
    private fun removeShard(f:File){verifyAncestors();check(hour(f)!=null);regularSize(f);check(f.delete())}
    private fun read(hour:Long):MutableList<ProductResourceHistoryPoint> { val f=file(hour);if(!f.exists())return mutableListOf();check(regularSize(f)<=1024*1024)
        val j=decodeShard(f);check(j.getInt("version")==1);val a=j.getJSONArray("points");return (0 until a.length()).map { ProductResourceHistoryPoint.parse(a.getJSONObject(it)) }.onEach { p ->
            check(p.segment.length<=256 && (p.measurementIdentity?.length?:0)<=256 && p.endMillis>p.startMillis && p.endMillis-p.startMillis<=3600000)
            p.metrics.values.forEach { v -> check(v.weightedSum.isFinite()&&v.weightedSum in 0.0..1e36&&v.weight.isFinite()&&v.weight>=0&&v.weight<=1e7&&v.sampleCount in 1..10000000&&v.coverageSeconds.isFinite()&&v.coverageSeconds in 0.0..1e7&&v.maximum?.let { it.isFinite()&&it in 0.0..1e30 }==true) }
        }.toMutableList() }
    private fun readable(hour:Long)=try{read(hour)}catch(_:Exception){null}
    fun append(s:ProductResourceSnapshot,monotonic:Long,o:ProductResourceOptions,incomingGeneration:Long=0){ if(!o.recordEnabled||monotonic<0||s.sampledAtMillis !in 0..32503680000000L)return
        try {
            if(incomingGeneration<runGeneration||finishedGeneration?.let { incomingGeneration<=it }==true)return
            if(incomingGeneration!=runGeneration){last=null;runGeneration=incomingGeneration}
            if (!initialized) prepare()
            val wall=s.sampledAtMillis
            val basis="android-app-metrics-v1:cpu-core100:memory-pss-bytes:gpu-percent:cpu-power-watts:process-probe-v1:"+s.scope
            val old=last
            val sameProcess=old?.third==s.scope+":"+s.seriesIdentity
            val clockChanged=old?.let {sameProcess&&monotonic>it.second&&(wall<it.first||(monotonic-it.second<=o.intervalSeconds*3000L&&abs((wall-it.first)-(monotonic-it.second))>5000))}?:false
            if(clockChanged)clockEpoch=UUID.randomUUID().toString()
            if(measurementBasis!=basis||clockChanged){measurementIdentity=java.security.MessageDigest.getInstance("SHA-256")
                .digest((basis+":"+clockEpoch).toByteArray(Charsets.UTF_8)).joinToString(""){"%02x".format(it)};measurementBasis=basis}
            clockReference=wall to monotonic
            val continuous=old!=null&&monotonic>old.second&&monotonic-old.second<=o.intervalSeconds*3000L&&abs((wall-old.first)-(monotonic-old.second))<=5000&&old.third==s.scope+":"+s.seriesIdentity
            if(!continuous)segment=s.scope+":"+build+":"+UUID.randomUUID()
            val seconds=if(continuous)(monotonic-old!!.second)/1000.0 else 0.0;last=Triple(wall,monotonic,s.scope+":"+s.seriesIdentity)
            val hour=wall/3600000;val minute=wall/60000*60000;val rows=dirty.getOrPut(hour){verifyAncestors();readable(hour)?:mutableListOf()}
            val index=if (rows.lastOrNull()?.let { it.startMillis==minute && it.segment==segment } == true) rows.lastIndex else -1;val oldPoint=rows.getOrNull(index)
            val metrics=oldPoint?.metrics?.toMutableMap()?:mutableMapOf()
            mapOf(ProductResourceMetric.CPU to if(continuous)s.cpuPercent else null,ProductResourceMetric.MEMORY to s.memoryBytes?.toDouble(),ProductResourceMetric.GPU to s.gpuPercent,ProductResourceMetric.CPU_POWER to if(continuous)s.cpuPowerWatts else null,
                ProductResourceMetric.DISK_READ to if(continuous)s.diskReadBytesPerSecond else null,
                ProductResourceMetric.DISK_WRITE to if(continuous)s.diskWriteBytesPerSecond else null).forEach { (k,v)->if(v!=null)metrics[k]=(metrics[k]?:ProductResourceMetricSummary()).add(v,seconds) }
            val point=ProductResourceHistoryPoint(minute,minute+60000,segment,metrics.toMap(),measurementIdentity,s.unsupportedReasons);if(index<0)rows.add(point)else rows[index]=point
            if(lastFlush==null||monotonic-lastFlush!!>=60000||dirty.values.sumOf { it.size }>=256){flush(wall,o);lastFlush=monotonic}
        }catch(_:Exception){unavailableReason="history_unavailable";dirty.clear();last=null} }
    fun breakSegment(){last=null}
    fun finishSegment(now:Long,o:ProductResourceOptions,incomingGeneration:Long){
        if(incomingGeneration<runGeneration)return
        runGeneration=incomingGeneration;finishedGeneration=incomingGeneration
        if(dirty.isNotEmpty())flush(now,o)
        last=null
    }
    private fun encode(rows: List<ProductResourceHistoryPoint>): ByteArray {
        val clock = clockReference?.let {
            JSONObject().put("epoch", clockEpoch).put("wall", it.first).put("monotonic", it.second)
        }
        val raw = JSONObject().put("version", 1).put("points", JSONArray(rows.map { it.json() }))
            .put("clockState", clock ?: JSONObject.NULL).toString().toByteArray(Charsets.UTF_8)
        check(raw.size <= 1024 * 1024)
        if (raw.size < 2048) return raw
        val packed = ByteArrayOutputStream()
        GZIPOutputStream(packed).use { it.write(raw) }
        return if (packed.size() < raw.size) packed.toByteArray() else raw
    }
    private fun write(target:File,bytes:ByteArray){
        check(bytes.size<=1024*1024);verifyAncestors()
        if(java.nio.file.Files.exists(target.toPath(),java.nio.file.LinkOption.NOFOLLOW_LINKS))regularSize(target)
        val tmp=java.nio.file.Files.createTempFile(root.toPath(),".relaymetric-",".pending").toFile()
        try {tmp.outputStream().use {it.write(bytes);it.flush()};verifyAncestors()
            if(java.nio.file.Files.exists(target.toPath(),java.nio.file.LinkOption.NOFOLLOW_LINKS))regularSize(target)
            java.nio.file.Files.move(tmp.toPath(),target.toPath(),java.nio.file.StandardCopyOption.REPLACE_EXISTING,java.nio.file.StandardCopyOption.ATOMIC_MOVE)
        }finally{if(java.nio.file.Files.exists(tmp.toPath(),java.nio.file.LinkOption.NOFOLLOW_LINKS)){regularSize(tmp);check(tmp.delete())}}
    }
    fun flush(now:Long,o:ProductResourceOptions){if(dirty.isEmpty()&&!initialized&&!root.exists())return
        try {prepare();val index = inventory()
            val anchor=clockAnchorHour;val newestDirty=dirty.keys.maxOrNull()
            if(clockEpoch!=persistedClockEpoch&&anchor!=null&&newestDirty!=null&&anchor>newestDirty&&file(anchor).exists())dirty[anchor]=read(anchor)
            val highestWritten=dirty.keys.maxOrNull()
            for (hour in dirty.keys.sortedDescending()) {
                val bytes = encode(dirty.getValue(hour))
                check(bytes.size.toLong() <= o.maximumBytes)
                prune(index, now, o, bytes.size.toLong(), hour)
                write(file(hour), bytes)
                index.record(hour, bytes.size.toLong())
            }
            if(highestWritten!=null){clockAnchorHour=maxOf(clockAnchorHour?.takeIf {file(it).exists()}?:highestWritten,highestWritten);persistedClockEpoch=clockEpoch}
            dirty.clear();prune(index,now,o);unavailableReason=null}
        catch(_:Exception){unavailableReason="history_unavailable";dirty.clear()} }
    private fun prune(index: Inventory, now: Long, o: ProductResourceOptions, reserve: Long = 0, excluding: Long? = null) {
        val cutoff = now - o.retentionDays * 86400000L
        for (hour in index.hours.keys.toList()) {
            val end = (hour + 1) * 3600000L
            if (end <= cutoff) {
                removeShard(file(hour)); index.record(hour, null); rolled.remove(hour)
                continue
            }
            if (end >= now - 2 * 86400000L || hour == excluding || hour in rolled) continue
            val rows = readable(hour) ?: continue
            val groups = rows.groupBy { it.segment }
            if (rows.size > groups.size) {
                val rollup = groups.map { (key, group) ->
                    val metrics = mutableMapOf<ProductResourceMetric, ProductResourceMetricSummary>()
                    val reasons = linkedMapOf<String, String>()
                    for (point in group) {
                        for ((k, v) in point.metrics) metrics[k] = (metrics[k] ?: ProductResourceMetricSummary()).merge(v)
                        reasons.putAll(point.unsupportedReasons)
                    }
                    ProductResourceHistoryPoint(hour * 3600000, end, key, metrics, group.first().measurementIdentity, reasons)
                }
                val data = encode(rollup)
                if (index.bytes > o.maximumBytes - data.size) continue
                write(file(hour), data)
                index.record(hour, data.size.toLong())
            }
            rolled.add(hour)
        }
        if (index.bytes <= o.maximumBytes - reserve) return
        for (hour in index.hours.keys.toList()) {
            if (hour == excluding) continue
            removeShard(file(hour)); index.record(hour, null); rolled.remove(hour)
            if (index.bytes <= o.maximumBytes - reserve) return
        }
        check(index.bytes <= o.maximumBytes - reserve)
    }
    fun comparison(period:ProductResourcePeriod,now:Long,o:ProductResourceOptions):ProductResourceHistoryComparison { val duration=period.days*86400000L;val all=mutableListOf<ProductResourceHistoryPoint>()
        try {
            prepare()
            val index = inventory()
            prune(index, now, o)
            unavailableReason = null
            for (hour in index.hours.keys) if ((hour + 1) * 3600000L > now - duration * 2) {
                val rows = dirty[hour] ?: readable(hour)
                if (rows == null) unavailableReason = "history_unavailable" else all.addAll(rows)
            }
            for ((hour, rows) in dirty) if (hour !in index.hours) all.addAll(rows)
        }catch(_:Exception){unavailableReason="history_unavailable"}
        val metricSegments=mutableMapOf<ProductResourceMetric,MutableSet<String>>()
        all.filter { it.startMillis>=now-duration*2&&it.startMillis>=now-o.retentionDays*86400000L&&it.startMillis<now }.forEach { row ->
            row.metrics.keys.forEach { metric -> metricSegments.getOrPut(metric){mutableSetOf()}.add(row.measurementIdentity?:"legacy:"+row.segment) } }
        val mixedMetrics=metricSegments.filterValues { it.size>1 }.keys
        fun window(start:Long,end:Long):ProductResourceHistoryWindow { val summaries=mutableMapOf<ProductResourceMetric,ProductResourceMetricSummary>();val reasons=linkedMapOf<String,String>();val bins=linkedMapOf<Pair<Long,String>,ProductResourceHistoryPoint>();val width=max(60000L,ceil((end-start)/720.0/60000).toLong()*60000)
            all.filter { it.startMillis>=start&&it.startMillis>=now-o.retentionDays*86400000L&&it.startMillis<end }.sortedBy { it.startMillis }.forEach { row->row.metrics.filterKeys { it !in mixedMetrics }.forEach { (k,v)->summaries[k]=(summaries[k]?:ProductResourceMetricSummary()).merge(v) };reasons.putAll(row.unsupportedReasons)
                val t=(row.startMillis-start)/width*width+start;val key=t to row.segment;val m=bins[key]?.metrics?.toMutableMap()?:mutableMapOf();row.metrics.forEach { (k,v)->m[k]=(m[k]?:ProductResourceMetricSummary()).merge(v) };bins[key]=ProductResourceHistoryPoint(t,min(t+width,end),row.segment,m.toMap(),row.measurementIdentity,row.unsupportedReasons) }
            return ProductResourceHistoryWindow(start,end,bins.values.sortedBy { it.startMillis }.takeLast(720),summaries.toMap(),if(mixedMetrics.isEmpty())null else "mixed_measurement_segments",
                reasons.filterKeys { key->summaries.keys.none { it.wire==key } }) }
        return ProductResourceHistoryComparison(window(now-duration,now),window(now-duration*2,now-duration),unavailableReason) }
    fun clear():Boolean=try{verifyAncestors();if(root.exists())checkNotNull(root.listFiles()).filter { hour(it)!=null }.forEach { removeShard(it) };dirty.clear();last=null;unavailableReason=null;true}catch(_:Exception){unavailableReason="history_unavailable";false}
}
