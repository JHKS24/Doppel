package local.androidrelay.companion.product
import android.content.ComponentName
import android.content.Context
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.SystemClock
import android.util.Base64
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
object ProductMedia {
    private fun sessions(c:Context)=c.getSystemService(MediaSessionManager::class.java).getActiveSessions(ComponentName(c,RelayNotificationListenerService::class.java))
    private fun id(c:MediaController)=c.packageName+":"+c.sessionToken.hashCode()
    private fun cover(metadata:MediaMetadata?)=metadata?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
        ?:metadata?.getBitmap(MediaMetadata.METADATA_KEY_ART)
        ?:metadata?.getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)
    internal fun artworkRevision(metadata:MediaMetadata?, notification:()->String?):String? {
        val source=cover(metadata)
        return if(source!=null)ProductMediaArtworkRevision.of(source) else notification()
    }
    internal fun notificationArtworkChanged(c: Context, packageName: String, mayShowCover: Boolean) {
        var changed = false
        for (session in ProductMediaObserver.snapshot()) {
            if (session.controller.packageName != packageName || cover(session.metadata) != null) continue
            if (session.notificationCover.changed(mayShowCover) { notificationRevision(c, session.controller) }) changed = true
        }
        if (changed) ProductSignals.mediaChanged()
    }
    private fun notificationRevision(c:Context,selected:MediaController) =
        notificationCover(c,selected)?.let { bitmap ->
            try { ProductMediaArtworkRevision.of(bitmap) } finally { bitmap.recycle() }
        }
    private fun notificationCover(c:Context,selected:MediaController):Bitmap?=runCatching{
        RelayNotificationListenerService.mediaArtwork(selected.packageName,selected.sessionToken)
            ?.loadDrawable(c)?.let{drawable->
                val width=drawable.intrinsicWidth.coerceAtLeast(1)
                val height=drawable.intrinsicHeight.coerceAtLeast(1)
                val scale=minOf(1f,192f/width,192f/height)
                Bitmap.createBitmap((width*scale).toInt().coerceAtLeast(1),(height*scale).toInt().coerceAtLeast(1),Bitmap.Config.ARGB_8888).also{bitmap->
                    drawable.setBounds(0,0,bitmap.width,bitmap.height)
                    drawable.draw(Canvas(bitmap))
                }
            }
    }.getOrNull()
    internal fun text(metadata:MediaMetadata?)=ProductMediaText.lines(
        metadata?.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE),
        metadata?.getString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE),
        metadata?.getString(MediaMetadata.METADATA_KEY_TITLE),
        metadata?.getString(MediaMetadata.METADATA_KEY_ARTIST),
        metadata?.getString(MediaMetadata.METADATA_KEY_ALBUM),
        metadata?.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST),
        metadata?.getString(MediaMetadata.METADATA_KEY_WRITER),
        metadata?.getString(MediaMetadata.METADATA_KEY_AUTHOR),
        metadata?.getString(MediaMetadata.METADATA_KEY_COMPOSER),
    )
    fun read(c:Context):JSONObject {
        val allowed=RelayNotificationListenerService.isConnected();val data=JSONArray()
        if(allowed)ProductMediaObserver.snapshot().forEach{observed->
            val v=observed.controller
            val sampledAt=SystemClock.elapsedRealtime()
            val state=observed.playback
            val playing=ProductMediaDispatch.isPlaying(state?.state)
            val metadata=observed.metadata
            val duration=(metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION)?:0).coerceAtLeast(0)
            val position=ProductMediaTimeline.position(
                state?.position?:0,
                state?.state?:PlaybackState.STATE_NONE,
                state?.lastPositionUpdateTime?:0,
                state?.playbackSpeed?:0f,
                sampledAt,
                duration,
            )
            val appName=runCatching{c.packageManager.getApplicationLabel(c.packageManager.getApplicationInfo(v.packageName,0)).toString()}.getOrDefault(v.packageName)
            val text=text(metadata)
            data.put(JSONObject().put("id",id(v)).put("packageName",v.packageName)
            .put("appName",appName)
            .put("title",text.title)
            .put("artist",text.subtitle)
            .put("playing",playing).put("actions",state?.actions?:0)
            .put("trackChangeCount",observed.trackChangeCount)
            .put("positionMilliseconds",position)
            .apply{if(playing)put("sampleElapsedMilliseconds",sampledAt)}
            .put("playbackSpeed",(state?.playbackSpeed?:0f).takeIf { it.isFinite() } ?: 0f)
            .put("durationMilliseconds",duration)
            .apply{artworkRevision(metadata){
                observed.notificationCover.read { notificationRevision(c,v) }
            }?.let{put("artworkRevision",it)}})}
        return JSONObject().put("granted",allowed).put("sessions",data)
    }
    fun artwork(c:Context,sessionID:String,title:String?=null,artist:String?=null,revision:String?=null):JSONObject {
        val observed=ProductMediaObserver.snapshot().firstOrNull{id(it.controller)==sessionID}?:error("expired")
        val selected=observed.controller
        val metadata=observed.metadata
        val text=text(metadata)
        check(title==null||text.title==title){"expired"}
        check(artist==null||text.subtitle==artist){"expired"}
        val source=cover(metadata)
        val notificationArt=if(source==null)notificationCover(c,selected) else null
        try{
            val image=source?:notificationArt
            check(revision==null||image?.let(ProductMediaArtworkRevision::of)==revision){"expired"}
            if(image==null)return JSONObject().put("id",sessionID).put("png","")
            val scaled=if(image.width>192||image.height>192){
                val scale=minOf(192f/image.width,192f/image.height)
                Bitmap.createScaledBitmap(image,(image.width*scale).toInt().coerceAtLeast(1),(image.height*scale).toInt().coerceAtLeast(1),true)
            }else image
            val bytes=try{
                ByteArrayOutputStream().use{stream->scaled.compress(Bitmap.CompressFormat.PNG,100,stream);stream.toByteArray()}
            }finally{if(scaled!==image)scaled.recycle()}
            require(bytes.size<=262_144)
            return JSONObject().put("id",sessionID).put("png",Base64.encodeToString(bytes,Base64.NO_WRAP))
        }finally{notificationArt?.recycle()}
    }
    fun command(c:Context,p:JSONObject):JSONObject{
        val started=SystemClock.elapsedRealtime()
        val selected=sessions(c).firstOrNull{id(it)==p.getString("id")}?:throw ProductActionNotExecuted("expired")
        val action=p.getString("action")
        val duration=(ProductMediaObserver.snapshot().firstOrNull { it.controller.sessionToken==selected.sessionToken }
            ?.metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION)?:0).coerceAtLeast(0)
        val offset=if(action=="seek")ProductMediaTimeline.seekTarget(
            p.getString("positionMilliseconds").toLong(),duration,
        )else 0
        ProductMediaConnection.withPlayer(c, selected.packageName) {
            check(RelayNotificationListenerService.isConnected()) { "permission" }
            if (!sessions(c).any { it.sessionToken == selected.sessionToken }) throw ProductActionNotExecuted("expired")
            val playback = selected.playbackState
            when (ProductMediaDispatch.plan(action, playback?.actions ?: 0L, playback?.state)) {
                ProductMediaDispatch.Plan.ALREADY -> Unit
                ProductMediaDispatch.Plan.TOGGLE -> {
                    val key = android.view.KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
                    check(selected.dispatchMediaButtonEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_DOWN, key))) { "unavailable" }
                    selected.dispatchMediaButtonEvent(android.view.KeyEvent(android.view.KeyEvent.ACTION_UP, key))
                }
                ProductMediaDispatch.Plan.DIRECT -> with(selected.transportControls) {
                    when(action) { "play" -> play(); "pause" -> pause(); "next" -> skipToNext();
                        "previous" -> skipToPrevious(); "seek" -> seekTo(offset) }
                }
            }
            ProductMediaObserver.commandDispatched(selected)
        }
        android.util.Log.i("RelayMedia", "action=$action result=dispatched dispatch_ms=${SystemClock.elapsedRealtime()-started}")
        return JSONObject().put("id",p.getString("id")).put("offset",offset).put("state","requested")
    }
}

object ProductMediaText {
    data class Lines(val title:String, val subtitle:String)

    fun lines(
        displayTitle:String?,
        displaySubtitle:String?,
        title:String?,
        artist:String?,
        vararg further:String?,
    ):Lines {
        if(!displayTitle.isNullOrBlank()) {
            return Lines(displayTitle, listOf(displaySubtitle, artist).firstOrNull { !it.isNullOrBlank() }.orEmpty())
        }
        val ordered=(listOf(title, artist)+further).filterNot { it.isNullOrBlank() }.map { it.orEmpty() }
        return Lines(ordered.getOrElse(0) { "" }, ordered.getOrElse(1) { "" })
    }
}

object ProductMediaArtworkRevision {
    private const val SAMPLED_ROWS=16

    fun of(width:Int, height:Int, readRow:(y:Int, row:IntArray)->Unit):String? {
        if(width<=0||height<=0)return null
        val row=IntArray(width)
        var hash=-0x340d631b7bdddcdbL
        fun mix(value:Int) {
            var remaining=value
            repeat(4) { hash=(hash xor (remaining and 0xff).toLong())*0x100000001b3L; remaining=remaining ushr 8 }
        }
        mix(width); mix(height)
        val rows=minOf(height, SAMPLED_ROWS)
        for(index in 0 until rows) {
            readRow(if(rows==1)0 else ((height-1).toLong()*index/(rows-1)).toInt(), row)
            row.forEach(::mix)
        }
        return "v1:%016x".format(hash)
    }

    fun of(bitmap:Bitmap):String? = runCatching { sampled(bitmap) }.recoverCatching {
        val copy=bitmap.copy(Bitmap.Config.ARGB_8888, false)
        try { sampled(copy) } finally { copy.recycle() }
    }.getOrNull()

    private fun sampled(bitmap:Bitmap)=of(bitmap.width, bitmap.height) { y, row ->
        bitmap.getPixels(row, 0, bitmap.width, 0, y, bitmap.width, 1)
    }
}

object ProductMediaTimeline {
    fun position(
        baseMilliseconds:Long,
        playbackState:Int,
        lastUpdateElapsedMilliseconds:Long,
        speed:Float,
        nowElapsedMilliseconds:Long,
        durationMilliseconds:Long,
    ):Long {
        val base=baseMilliseconds.coerceAtLeast(0)
        val projected=if(
            playbackState==PlaybackState.STATE_PLAYING &&
            lastUpdateElapsedMilliseconds>0 &&
            nowElapsedMilliseconds>lastUpdateElapsedMilliseconds
        ) base+((nowElapsedMilliseconds-lastUpdateElapsedMilliseconds)*speed).toLong() else base
        return if(durationMilliseconds>0)projected.coerceIn(0,durationMilliseconds) else projected.coerceAtLeast(0)
    }

    fun seekTarget(requestedMilliseconds:Long,durationMilliseconds:Long):Long =
        if(durationMilliseconds>0)requestedMilliseconds.coerceIn(0,durationMilliseconds)
        else requestedMilliseconds.coerceAtLeast(0)
}
