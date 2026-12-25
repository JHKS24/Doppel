package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import android.app.*
import android.content.Intent
import android.os.*
import local.androidrelay.companion.MainActivity
import local.androidrelay.companion.QuickShareNotificationActions
import local.androidrelay.companion.R
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.relay.RelayRuntimeState

class ProductConnectionService:Service(){
    private val nativeOwner = "product/" + java.util.UUID.randomUUID()
    private var destroyed = false
    private var eventObserver: local.androidrelay.companion.relay.RelayEventObserver? = null
    private val handler=Handler(Looper.getMainLooper());private var lastTitle=""
    private val updateQueued = java.util.concurrent.atomic.AtomicBoolean()
    private val updateTask = Runnable { updateQueued.set(false); update() }
    private val expiryTask = Runnable { requestUpdate() }
    private val signal: () -> Unit = { requestUpdate() }
    private fun requestUpdate() { if (updateQueued.compareAndSet(false, true)) handler.post(updateTask) }
    override fun onCreate(){super.onCreate();getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel(CHANNEL,UiText.text("기기 연결"),NotificationManager.IMPORTANCE_LOW).apply{setShowBadge(false)})
        startForeground(ID,notification(QuickShareNotificationActions.Status(UiText.text("Mac을 찾는 중"))));isRunning=true;local.androidrelay.companion.clipboard.BackgroundClipboard.initialize(this)
        eventObserver = local.androidrelay.companion.relay.RelayEventObserver(this).also { it.start() }
        ProductSignals.addListener(signal); ProductSignals.addLocalListener(signal); requestUpdate()}
    override fun onStartCommand(intent:Intent?,flags:Int,id:Int):Int{
        val settings=ProductSettings(this)
        when(intent?.action){"pause"->settings.pause();"disconnect"->{settings.disconnect();if(!settings.allowMacResume){stopForeground(STOP_FOREGROUND_REMOVE);stopSelf();return START_NOT_STICKY}}}
        val transition = intent?.getStringExtra(ProductSettings.HELPER_TRANSITION)
        if (transition != null) helperTransitionID = null
        if (local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(this, settings.connected, settings.connectionEnabled, settings.mobileDataEnabled) !=
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.LOCAL) { stopSelf(); return START_NOT_STICKY }
        local.androidrelay.companion.bridge.NativeLANRuntime.acquire(this, nativeOwner) { if (!destroyed && transition != null) helperTransitionID = transition }
        update();return START_STICKY
    }
    private fun update(){
        val settings=ProductSettings(this);val now=System.currentTimeMillis()
        if (local.androidrelay.companion.relay.RelayStartupCoordinator.serviceMode(this, settings.connected, settings.connectionEnabled, settings.mobileDataEnabled) !=
            local.androidrelay.companion.relay.RelayStartupCoordinator.StartupMode.LOCAL) { stopSelf(); return }
        local.androidrelay.companion.relay.RelayLocalConnectionState.sync(this,
            local.androidrelay.companion.relay.RelayConfigurationStore.enabledConfigurations(this), settings.connected)
        val connected = ProductConnectionFreshness.isConnected(
            settings.connected, RelayRuntimeState.isConnected, ProductRuntime.lastMacSeen, now)
        val title=when{!settings.connectionEnabled->QuickShareNotificationActions.Status(UiText.text("연결 끊김"));!settings.connected->QuickShareNotificationActions.Status(UiText.text("연결을 잠시 멈췄어요"));connected->QuickShareNotificationActions.status(ProductRuntime.macName.ifBlank { "Mac" }, QuickShareNotificationActions.route());else->QuickShareNotificationActions.Status(UiText.text("Mac 연결 대기 중"))}
        val notificationKey=QuickShareNotificationActions.stateKey(this,title)
        if(notificationKey!=lastTitle){lastTitle=notificationKey;getSystemService(NotificationManager::class.java).notify(ID,notification(title))}
        handler.removeCallbacks(expiryTask)
        if (settings.connected && !RelayRuntimeState.isConnected) {
            ProductConnectionFreshness.localExpiryDelayMillis(ProductRuntime.lastMacSeen, now)?.let {
                handler.postDelayed(expiryTask, it)
            }
        }
        local.androidrelay.companion.notifications.NotificationListenerHealth.ensure(this)
    }
    private fun notification(title:QuickShareNotificationActions.Status):Notification{
        val content=PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this,CHANNEL).setSmallIcon(R.drawable.product_notification).setContentTitle(title.text).setContentIntent(content)
            .setStyle(Notification.DecoratedCustomViewStyle())
            .setCustomContentView(QuickShareNotificationActions.content(this,title,content))
            .setCustomBigContentView(QuickShareNotificationActions.content(this,title,content,big=true))
            .setShowWhen(false)
            .setOngoing(true).setOnlyAlertOnce(true).setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
    }
    override fun onBind(intent:Intent?):IBinder?=null
    override fun onDestroy(){destroyed=true;local.androidrelay.companion.bridge.NativeLANRuntime.release(nativeOwner);ProductSignals.removeListener(signal);ProductSignals.removeLocalListener(signal);eventObserver?.stop();eventObserver=null;handler.removeCallbacksAndMessages(null);helperTransitionID=null;isRunning=false;super.onDestroy()}
    companion object{@Volatile var isRunning = false; private set; @Volatile internal var helperTransitionID: String? = null; private set; private const val CHANNEL="product.connection";private const val ID=4210}
}
