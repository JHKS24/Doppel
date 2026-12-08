package local.androidrelay.companion.product

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.File

internal class ProductResourceEngine(private val app:Context) {
    private val main=Handler(Looper.getMainLooper())
    private val worker=ProductResourceWorkQueue()
    private var options=ProductResourceMonitor.options(app)
    private val store=ProductResourceHistoryStore(File(app.filesDir.canonicalFile,"resource-history"),runCatching { app.packageManager.getPackageInfo(app.packageName,0).versionName }.getOrNull()?:"unknown")
    private val visible=mutableSetOf<String>()
    private val listeners=linkedMapOf<String,(ProductResourceSnapshot?)->Unit>()
    private var appVisible=false
    @Volatile private var generation=0L
    @Volatile private var running=false
    @Volatile var latest:ProductResourceSnapshot?=null;private set
    private var inFlight=false
    private var first=true
    private var recordingRun:Pair<Long,ProductResourceOptions>?=null
    private val historyRequests=ProductResourceRequestGate()
    private var appSampler=ProductAppResourceSampler(options.intervalSeconds*3000L)
    private var readDelta=ProductResourceIoDelta(options.intervalSeconds*3000L)
    private var writeDelta=ProductResourceIoDelta(options.intervalSeconds*3000L)
    private val seriesIdentity=java.util.UUID.randomUUID().toString()
    private val tick=Runnable { collect() }
    private fun onMain(action:()->Unit){if(Looper.myLooper()==Looper.getMainLooper())action()else main.post(action)}
    init { ProductSignals.addSharingStateListener { reconcileOnMain() } }
    fun reconcileOnMain()=onMain { reconcile() }
    fun update(next:ProductResourceOptions)=onMain {
        if(options==next)return@onMain
        finishRecordedRun()
        options=next;generation++;historyRequests.next();worker.cancelHistory();first=true;main.removeCallbacks(tick);latest=null
        reconcile();publish()
    }
    fun setAppVisible(v:Boolean)=onMain {if(v!=appVisible){appVisible=v;reconcile()} }
    fun setVisible(v:Boolean,owner:String)=onMain {if(owner.isNotBlank()){val changed=if(v)visible.add(owner)else visible.remove(owner);if(changed)reconcile()} }
    fun addListener(owner:String,listener:(ProductResourceSnapshot?)->Unit)=onMain {if(owner.isNotBlank()){listeners[owner]=listener;listener(latest)} }
    fun removeListener(owner:String)=onMain {listeners.remove(owner);visible.remove(owner);reconcile()}
    private fun publish(){listeners.values.toList().forEach { runCatching { it(latest) } }}
    private fun finishRecordedRun(){
        val recorded=recordingRun?:return
        recordingRun=null
        worker.submit(ProductResourceWorkQueue.Kind.FINISH){store.finishSegment(System.currentTimeMillis(),recorded.second,recorded.first)}
    }
    private fun reconcile(){val run=ProductResourceRunPolicy.runs(options,visible.isNotEmpty(),appVisible,ProductSettings(app).off)
        if(!run){if(running){finishRecordedRun();running=false;generation++;first=true;main.removeCallbacks(tick);latest=null;publish()};return}
        if(!running){running=true;first=true};if(!inFlight){main.removeCallbacks(tick);main.post(tick)} }
    private fun collect(){if(ProductSettings(app).off){reconcile();return};if(!running||inFlight)return
        val token=generation;val saved=options;val discardDelta=first;inFlight=true
        if(saved.recordEnabled)recordingRun=token to saved
        worker.submit(ProductResourceWorkQueue.Kind.SAMPLE) {
            if(discardDelta){
                appSampler=ProductAppResourceSampler(saved.intervalSeconds*3000L)
                readDelta=ProductResourceIoDelta(saved.intervalSeconds*3000L)
                writeDelta=ProductResourceIoDelta(saved.intervalSeconds*3000L)
            }
            val wall=System.currentTimeMillis();val mono=SystemClock.elapsedRealtime()
            val appSample=appSampler.sample(wall,mono)
            val io=try { ProductResourceIoCounters.parse(File("/proc/self/io").readText()) }
                catch (_: java.io.IOException) { ProductResourceIoCounters(null,null) }
                catch (_: SecurityException) { ProductResourceIoCounters(null,null) }
            val readRate=readDelta.read(seriesIdentity,io.readBytes,mono)
            val writeRate=writeDelta.read(seriesIdentity,io.writeBytes,mono)
            val sample=ProductResourceSnapshot(if(discardDelta)null else appSample.cpuPercent,appSample.memoryBytes,null,null,false,null,
                sampledAtMillis=wall,seriesIdentity=seriesIdentity,
                unsupportedReasons=mapOf("gpu" to "app_gpu_unavailable","cpuPower" to "app_energy_unavailable")+io.unsupportedReasons,
                diskReadBytes=io.readBytes,diskWriteBytes=io.writeBytes,
                diskReadBytesPerSecond=if(discardDelta)null else readRate,diskWriteBytesPerSecond=if(discardDelta)null else writeRate)
            if(saved.recordEnabled&&token==generation&&running)store.append(sample,mono,saved,token)
            main.post {
                inFlight=false
                if(token!=generation||!running){if(running)reconcile();return@post}
                first=false;latest=if(options.enabled&&visible.isNotEmpty())sample else null;publish()
                main.postDelayed(tick,saved.intervalSeconds*1000L)
            }
        }
    }
    fun history(period:ProductResourcePeriod,now:Long,callback:(ProductResourceHistoryComparison)->Unit)=onMain {
        val saved=options;val token=historyRequests.next()
        worker.submit(ProductResourceWorkQueue.Kind.HISTORY){
            val result=store.comparison(period,now,saved)
            main.post {if(historyRequests.accepts(token))callback(result)}
        }
    }
    fun clear(callback:(Boolean)->Unit)=onMain {
        val token=historyRequests.next();worker.cancelHistory()
        worker.submit(ProductResourceWorkQueue.Kind.CLEAR){val cleared=store.clear();main.post {if(historyRequests.accepts(token))callback(cleared)} }
    }
}
