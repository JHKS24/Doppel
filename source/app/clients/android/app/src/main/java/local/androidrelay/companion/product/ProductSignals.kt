package local.androidrelay.companion.product

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import local.androidrelay.companion.protocolv2.V2Domain
import local.androidrelay.companion.relay.RelayPagedSources
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.CopyOnWriteArraySet

object ProductSignals {
    private val revision=AtomicLong(System.currentTimeMillis())
    private val messages=AtomicLong(0)
    private val calls=AtomicLong(0)
    private val contacts=AtomicLong(0)
    private val notifications=AtomicLong(0)
    private val presentation=AtomicLong(0)
    private val applications=AtomicLong(System.currentTimeMillis())
    private val media=AtomicLong(0)
    private val clipboardImages=AtomicLong(System.currentTimeMillis())
    private val outgoing=AtomicLong(System.currentTimeMillis())
    private val photoLibrary=AtomicLong(System.currentTimeMillis())
    @Volatile private var fileLibrary=photoLibrary.get()
    private const val OUTGOING_GAP_MILLIS=1_000L
    private val monitor=Object()
    private val listeners=CopyOnWriteArraySet<() -> Unit>()
    private val sharingStateListeners=CopyOnWriteArraySet<() -> Unit>()
    private val pairingListeners=CopyOnWriteArraySet<() -> Unit>()
    private val localListeners=CopyOnWriteArraySet<() -> Unit>()
    private val transferListeners=CopyOnWriteArraySet<() -> Unit>()
    private val volumeListeners=CopyOnWriteArraySet<() -> Unit>()
    private val callListeners=CopyOnWriteArraySet<(local.androidrelay.companion.protocolv2.V2Event) -> Unit>()
    fun addCallListener(listener:(local.androidrelay.companion.protocolv2.V2Event)->Unit){callListeners.add(listener)}
    fun removeCallListener(listener:(local.androidrelay.companion.protocolv2.V2Event)->Unit){callListeners.remove(listener)}
    fun callObserved(event:local.androidrelay.companion.protocolv2.V2Event){
        callListeners.forEach { it(event) }
        changed()
    }
    private var installed=false
    fun revision()=revision.get()
    fun messageRevision()=messages.get()
    fun callRevision()=calls.get()
    fun contactsRevision()=contacts.get()
    fun contactsChanged(){ contacts.incrementAndGet(); changed() }
    fun notificationRevision()=notifications.get()
    fun presentationRevision()=presentation.get()
    fun applicationRevision()=applications.get()
    fun mediaRevision()=media.get()
    fun mediaChanged(){ media.incrementAndGet(); changed() }
    fun clipboardImageRevision()=clipboardImages.get()
    fun clipboardImageChanged(){ clipboardImages.incrementAndGet(); changed() }
    private var capturedNotificationRevision = Long.MIN_VALUE
    @Synchronized fun captureNotifications():Boolean{
        val source = local.androidrelay.companion.EphemeralRelayState.notificationRevision()
        if (source == capturedNotificationRevision) return false
        capturedNotificationRevision = source; notificationListChanged()
        return true
    }
    @Volatile private var listSequence = -1L
    fun notificationListSequence() = listSequence
    @Synchronized private fun notificationListChanged(){
        listSequence = local.androidrelay.companion.relay.RelayObservations.publisher.latest(local.androidrelay.companion.protocolv2.V2Domain.NOTIFICATIONS)
        notifications.incrementAndGet()
    }
    fun announceWaitingNotifications(){ if (captureNotifications()) changed() }
    fun notificationProjectionChanged(){ captureNotifications(); notificationListChanged(); changed() }
    fun notificationsChanged(){ captureNotifications(); changed() }
    fun presentationOpened(){ presentation.incrementAndGet(); captureNotifications(); changed() }
    fun localChanged(){ localListeners.forEach { runCatching(it) } }
    fun addLocalListener(listener:()->Unit){localListeners.add(listener)}
    fun removeLocalListener(listener:()->Unit){localListeners.remove(listener)}
    fun messagesChanged(){ messages.incrementAndGet(); changed() }
    fun callsChanged(){ calls.incrementAndGet(); changed() }
    fun addTransferListener(listener:()->Unit){transferListeners.add(listener)}
    fun removeTransferListener(listener:()->Unit){transferListeners.remove(listener)}
    private val outgoingNews=SignalGroup(OUTGOING_GAP_MILLIS){ outgoing.incrementAndGet(); changed() }
    fun photoLibraryRevision()=photoLibrary.get()
    fun fileLibraryRevision()=fileLibrary
    fun addVolumeListener(listener:()->Unit){volumeListeners.add(listener)}
    fun removeVolumeListener(listener:()->Unit){volumeListeners.remove(listener)}
    fun volumesChanged(){
        RelayPagedSources.invalidate("recent")
        fileLibrary = photoLibrary.incrementAndGet()
        changed()
        volumeListeners.forEach { it() }
    }
    fun photoLibraryChanged(){
        RelayPagedSources.invalidate("recent", V2Domain.PHOTOS)
        photoLibrary.incrementAndGet()
        changed()
    }
    fun outgoingRevision()=outgoing.get()
    fun outgoingTransfersChanged(){ transferListeners.forEach { runCatching(it) }; outgoingNews.within(0) }
    fun outgoingTaken(){ transferListeners.forEach { runCatching(it) } }
    fun changed(){
        synchronized(monitor){revision.incrementAndGet();monitor.notifyAll()}
        listeners.forEach { runCatching(it) }
    }
    fun addListener(listener:()->Unit){listeners.add(listener)}
    fun removeListener(listener:()->Unit){listeners.remove(listener)}
    internal fun sharingStateChanged(){sharingStateListeners.forEach { runCatching(it) }}
    internal fun addSharingStateListener(listener:()->Unit){sharingStateListeners.add(listener)}
    internal fun removeSharingStateListener(listener:()->Unit){sharingStateListeners.remove(listener)}
    internal fun pairingsChanged(){pairingListeners.forEach { runCatching(it) }}
    internal fun addPairingListener(listener:()->Unit){pairingListeners.add(listener)}
    internal fun removePairingListener(listener:()->Unit){pairingListeners.remove(listener)}
    fun await(previous:Long){synchronized(monitor){if(previous==revision.get())monitor.wait(20_000)}}
    @Synchronized fun install(context:Context){
        if(installed)return;installed=true
        val app=context.applicationContext
        val receiver=object:BroadcastReceiver(){override fun onReceive(c:Context?,intent:Intent?){
            if(intent?.action==Intent.ACTION_USER_PRESENT)local.androidrelay.companion.adb.OnDeviceAdb.unlocked(app)
            changed()
        }}
        app.registerReceiver(receiver,IntentFilter().apply{
            addAction(Intent.ACTION_SCREEN_ON);addAction(Intent.ACTION_SCREEN_OFF);addAction(Intent.ACTION_USER_PRESENT)
            addAction(android.app.NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED)
        })
        val packages = object: BroadcastReceiver() {
            override fun onReceive(c: Context?, intent: Intent?) {
                ProductApps.invalidate()
                applications.incrementAndGet()
                val pkg = intent?.data?.schemeSpecificPart
                local.androidrelay.companion.notifications.NotificationPostingApp.invalidate(pkg)
                DoppReminders.appChanged(pkg)
                changed()
            }
        }
        app.registerReceiver(packages, IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED); addAction(Intent.ACTION_PACKAGE_REPLACED)
            addAction(Intent.ACTION_PACKAGE_REMOVED); addAction(Intent.ACTION_PACKAGE_CHANGED); addDataScheme("package")
        })
        app.registerReceiver(packages, IntentFilter().apply {
            addAction(Intent.ACTION_LOCALE_CHANGED)
            addAction(Intent.ACTION_MANAGED_PROFILE_ADDED); addAction(Intent.ACTION_MANAGED_PROFILE_REMOVED)
            addAction(Intent.ACTION_MANAGED_PROFILE_AVAILABLE); addAction(Intent.ACTION_MANAGED_PROFILE_UNAVAILABLE)
            addAction(Intent.ACTION_EXTERNAL_APPLICATIONS_AVAILABLE); addAction(Intent.ACTION_EXTERNAL_APPLICATIONS_UNAVAILABLE)
        })
    }
}
