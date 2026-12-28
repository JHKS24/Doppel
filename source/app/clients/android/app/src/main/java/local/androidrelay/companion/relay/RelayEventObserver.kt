package local.androidrelay.companion.relay

import android.content.Context
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.content.pm.PackageManager
import android.telephony.PhoneStateListener
import android.telephony.TelephonyManager
import android.Manifest
import android.provider.CallLog
import android.provider.Telephony
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductSettings

class RelayEventObserver(context: Context) {
    private val context = context.applicationContext
    fun start() = synchronized(owners) {
        if (owners.acquire(this)) {
            cleanup.removeCallbacks(retire)
            shared = ProcessEventObserver(context, registrations).also { it.start() }
        }
    }
    fun stop() = synchronized(owners) {
        if (owners.release(this)) { shared?.stop(); shared = null; retire.run() }
    }
    companion object {
        private val owners = RelayObserverOwners()
        private val registrations = RelayObserverRegistrations(android.os.SystemClock::elapsedRealtime, RelayObserverHealth::update)
        private val cleanup by lazy { Handler(Looper.getMainLooper()) }
        private val retire = object : Runnable {
            override fun run() = synchronized(owners) {
                registrations.close()
                registrations.nextRetry()?.let {
                    cleanup.postDelayed(this, (it - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(1))
                }
                Unit
            }
        }
        private var shared: ProcessEventObserver? = null
        fun reconcileNow(): Boolean = synchronized(owners) {
            val observer = shared ?: return@synchronized false
            observer.requestReconcileNow()
            true
        }
        internal fun contactsChanged() {
            ProductSignals.messagesChanged()
            ProductSignals.contactsChanged()
            ProductSignals.callsChanged()
        }
    }
}

internal data class RelayObserverFeatures(val calls: Boolean, val messages: Boolean) {
    val contacts get() = calls || messages
    val subscriptions get() = calls || messages
    fun needs(source: String) = when (source) {
        "sms", "mms", "mms_sms", "chats", "subscription_config" -> messages
        "call_log", "call_state" -> calls
        "contacts" -> contacts
        "subscriptions", "subscription_roster" -> subscriptions
        else -> true
    }
}

private class ProcessEventObserver(private val context: Context, private val registrations: RelayObserverRegistrations) {
    private fun features() = ProductSettings(context).let { RelayObserverFeatures(it.allows("calls"), it.allows("messages")) }
    private val handler = Handler(Looper.getMainLooper())
    private val resolver = context.contentResolver
    private val chatStore by lazy { local.androidrelay.companion.messages.ChatStoreReader.installed(context) }
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val telephony = context.getSystemService(TelephonyManager::class.java)
    private val subscriptions = context.getSystemService(android.telephony.SubscriptionManager::class.java)
    private var started = false
    private var roster: Set<Int>? = null
    private val retry = Runnable { if (rosterFailure != null) requestSubscriptions() else reconcile() }
    private val retryNow = Runnable { reconcile(immediate = true) }
    fun requestReconcileNow() {
        handler.removeCallbacks(retryNow)
        handler.post(retryNow)
    }
    private val permissionChanges = EventValue<List<Boolean>>()
    private val permissionReconcile = Runnable {
        if (started && permissionChanges.observe(permissionState())) reconcile()
    }
    private fun permissionState() = listOf(Manifest.permission.READ_PHONE_STATE, Manifest.permission.READ_SMS,
        Manifest.permission.READ_CALL_LOG, Manifest.permission.READ_CONTACTS, Manifest.permission.ANSWER_PHONE_CALLS,
        Manifest.permission.CALL_PHONE).map(::allowed) + features().let { listOf(it.calls, it.messages) }
    private val permissionListener: () -> Unit = {
        handler.removeCallbacks(permissionReconcile); handler.post(permissionReconcile); Unit
    }
    private fun allowed(permission: String) = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    private fun controls() = allowed(Manifest.permission.ANSWER_PHONE_CALLS)
    private fun dial() = allowed(Manifest.permission.CALL_PHONE)
    private val networkChanges = EventValue<List<String>>()
    private val networkChanged = Runnable {
        val network = connectivity.activeNetwork
        val caps = connectivity.getNetworkCapabilities(network)
        val state = listOf(network?.toString().orEmpty(), connectivity.isActiveNetworkMetered.toString()) +
            listOf(NetworkCapabilities.TRANSPORT_WIFI, NetworkCapabilities.TRANSPORT_CELLULAR,
                NetworkCapabilities.TRANSPORT_ETHERNET, NetworkCapabilities.TRANSPORT_VPN).map {
                (caps?.hasTransport(it) == true).toString() }
        if (networkChanges.observe(state)) ProductSignals.notificationsChanged()
    }
    private fun scheduleNetworkChange() {
        if (!started) return
        handler.removeCallbacks(networkChanged); handler.postDelayed(networkChanged, 200)
    }
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = scheduleNetworkChange()
        override fun onLost(network: Network) = scheduleNetworkChange()
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = scheduleNetworkChange()
        override fun onLinkPropertiesChanged(network: Network, properties: android.net.LinkProperties) = scheduleNetworkChange()
    }
    private val subscriptionListener = object : android.telephony.SubscriptionManager.OnSubscriptionsChangedListener() {
        override fun onSubscriptionsChanged() { handler.post { if (started) requestSubscriptions() } }
    }
    private var rosterFailure: Exception? = null
    private val rosterWorker = java.util.concurrent.Executors.newSingleThreadExecutor { task ->
        Thread(task, "relay-subscription-observer").apply { isDaemon = true }
    }
    private var rosterReading = false
    private var rosterReadAgain = false
    private val contentWorker = RelayContentChanges.worker()
    private val content = RelayContentChanges(RelayPhoneSessions::anyConnected,
        RelayContentToken(local.androidrelay.companion.messages.MessageProviderQuery.from(context),
            { uri, projection, selection, args, sort, _ -> resolver.query(android.net.Uri.parse(uri), projection, selection, args, sort) })::read,
        { domain ->
            when (domain) {
                local.androidrelay.companion.protocolv2.V2Domain.MESSAGES -> ProductSignals.messagesChanged()
                local.androidrelay.companion.protocolv2.V2Domain.CALLS -> ProductSignals.callsChanged()
                else -> RelayEventObserver.contactsChanged()
            }
        }, RelayContentChanges.schedule(contentWorker))
    private var phonePermission: Boolean? = null
    private fun requestSubscriptions() {
        if (!started) return
        if (!features().subscriptions || !allowed(Manifest.permission.READ_PHONE_STATE)) {
            roster = emptySet(); rosterFailure = null; rosterReadAgain = false
            return
        }
        if (rosterReading) { rosterReadAgain = true; return }
        rosterReading = true
        val permission = allowed(Manifest.permission.READ_PHONE_STATE)
        rosterWorker.execute {
            val result = runCatching {
                val list = local.androidrelay.companion.product.ProductSubscriptions.list(context, includeRevision = true)
                    .getJSONArray("subscriptions")
                (0 until list.length()).map { list.getJSONObject(it).getInt("id") }.toSet()
            }
            handler.post {
                if (!started) return@post
                rosterReading = false
                if (!features().subscriptions || permission != allowed(Manifest.permission.READ_PHONE_STATE)) {
                    roster = if (features().subscriptions && allowed(Manifest.permission.READ_PHONE_STATE)) null else emptySet()
                    rosterFailure = null; rosterReadAgain = true
                } else result.onSuccess {
                    roster = it; rosterFailure = null
                    registrations.retryReady("subscription_roster")
                }
                    .onFailure { rosterFailure = it as? Exception ?: IllegalStateException("unavailable") }
                reconcile()
                if (rosterReadAgain) { rosterReadAgain = false; requestSubscriptions() }
            }
        }
    }
    private fun provider(uri: android.net.Uri, domain: local.androidrelay.companion.protocolv2.V2Domain,
        source: String, permission: String) = RelayObserverRegistrations.Source(domain, features().needs(source) && allowed(permission)) {
        val observer = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) = onChange(selfChange, null)
            override fun onChange(selfChange: Boolean, uri: android.net.Uri?) {
                if (!started || !features().needs(source) || !allowed(permission)) return
                val store = if (source == "chats") when (uri?.pathSegments?.firstOrNull()) {
                    "chat" -> "chat"
                    "ft" -> "ft"
                    else -> source
                } else source
                content.changed(domain, store)
            }
        }
        resolver.registerContentObserver(uri, true, observer)
        val unregister: () -> Unit = { resolver.unregisterContentObserver(observer) }
        unregister
    }
    fun start() {
        if (started) return
        started = true
        ProductSignals.addListener(permissionListener)
        permissionChanges.observe(permissionState()); reconcile()
    }
    @Suppress("DEPRECATION")
    private fun reconcile(immediate: Boolean = false) {
        if (!started) return
        val needed = features()
        val phoneAllowed = needed.subscriptions && allowed(Manifest.permission.READ_PHONE_STATE)
        if (phonePermission != phoneAllowed || immediate) {
            if (phoneAllowed && phonePermission == false) roster = null
            phonePermission = phoneAllowed
            if (!phoneAllowed) { roster = emptySet(); rosterFailure = null }
            requestSubscriptions()
        }
        val sources = linkedMapOf<String, RelayObserverRegistrations.Source>()
        sources["sms"] = provider(Telephony.Sms.CONTENT_URI, local.androidrelay.companion.protocolv2.V2Domain.MESSAGES, "sms", Manifest.permission.READ_SMS)
        sources["mms"] = provider(Telephony.Mms.CONTENT_URI, local.androidrelay.companion.protocolv2.V2Domain.MESSAGES, "mms", Manifest.permission.READ_SMS)
        sources["mms_sms"] = provider(Telephony.MmsSms.CONTENT_URI, local.androidrelay.companion.protocolv2.V2Domain.MESSAGES, "mms_sms", Manifest.permission.READ_SMS)
        if (chatStore) sources["chats"] = provider(android.net.Uri.parse("content://" + local.androidrelay.companion.messages.ChatStoreReader.AUTHORITY),
            local.androidrelay.companion.protocolv2.V2Domain.MESSAGES, "chats", Manifest.permission.READ_SMS)
        sources["call_log"] = provider(CallLog.Calls.CONTENT_URI, local.androidrelay.companion.protocolv2.V2Domain.CALLS, "call_log", Manifest.permission.READ_CALL_LOG)
        sources["contacts"] = provider(android.provider.ContactsContract.Contacts.CONTENT_URI, local.androidrelay.companion.protocolv2.V2Domain.CONTACTS, "contacts", Manifest.permission.READ_CONTACTS)
        sources["network"] = RelayObserverRegistrations.Source(local.androidrelay.companion.protocolv2.V2Domain.DEVICE, true) {
            connectivity.registerDefaultNetworkCallback(networkCallback)
            val unregister: () -> Unit = { connectivity.unregisterNetworkCallback(networkCallback) }; unregister
        }
        sources["subscriptions"] = RelayObserverRegistrations.Source(local.androidrelay.companion.protocolv2.V2Domain.CALLS, phoneAllowed) {
            if (android.os.Build.VERSION.SDK_INT >= 30) subscriptions.addOnSubscriptionsChangedListener(context.mainExecutor, subscriptionListener)
            else subscriptions.addOnSubscriptionsChangedListener(subscriptionListener)
            val unregister: () -> Unit = { subscriptions.removeOnSubscriptionsChangedListener(subscriptionListener) }; unregister
        }
        sources["subscription_config"] = RelayObserverRegistrations.Source(local.androidrelay.companion.protocolv2.V2Domain.MESSAGES, needed.messages) {
            val receiver = object : android.content.BroadcastReceiver() {
                override fun onReceive(c: Context?, intent: android.content.Intent?) {
                    if (!started) return
                    local.androidrelay.companion.product.ProductSubscriptions.linesChanged()
                    requestSubscriptions()
                }
            }
            val filter = android.content.IntentFilter().apply {
                addAction("android.telephony.action.DEFAULT_SMS_SUBSCRIPTION_CHANGED")
                addAction(android.telephony.CarrierConfigManager.ACTION_CARRIER_CONFIG_CHANGED)
            }
            if (android.os.Build.VERSION.SDK_INT >= 33) context.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
            else context.registerReceiver(receiver, filter)
            val unregister: () -> Unit = { context.unregisterReceiver(receiver) }; unregister
        }
        val rosterReady = if (phoneAllowed && roster == null && rosterFailure == null) null else phoneAllowed
        sources["subscription_roster"] = RelayObserverRegistrations.Source(local.androidrelay.companion.protocolv2.V2Domain.CALLS, rosterReady) {
            rosterFailure?.let { throw it }
            val unregister: () -> Unit = {}; unregister
        }
        if (rosterFailure != null) registrations.invalidate("subscription_roster")
        if (needed.calls && phoneAllowed && rosterFailure == null) for (id in roster.orEmpty()) {
            sources["sim.$id"] = RelayObserverRegistrations.Source(local.androidrelay.companion.protocolv2.V2Domain.CALLS, true) {
                val manager = telephony.createForSubscriptionId(id)
                val listener = object : PhoneStateListener() {
                    override fun onCallStateChanged(state: Int, phoneNumber: String?) {
                        if (!started || !features().calls || id !in roster.orEmpty() || !allowed(Manifest.permission.READ_PHONE_STATE)) return
                        val event = RelayObservations.calls.observe(id, state, phoneNumber, controls(), dial())
                        ProductSignals.callObserved(event)
                    }
                }
                manager.listen(listener, PhoneStateListener.LISTEN_CALL_STATE)
                val unregister: () -> Unit = { manager.listen(listener, PhoneStateListener.LISTEN_NONE) }; unregister
            }
        }
        val known = roster?.takeIf { needed.calls && phoneAllowed && rosterFailure == null }
        RelayObservations.calls.retain(known, controls(), dial())?.let(ProductSignals::callObserved)
        if (immediate) registrations.reconcileNow(sources) else registrations.reconcile(sources)
        handler.removeCallbacks(retry)
        registrations.nextRetry()?.let { handler.postDelayed(retry, (it - android.os.SystemClock.elapsedRealtime()).coerceAtLeast(1)) }
    }
    fun stop() {
        started = false
        handler.removeCallbacksAndMessages(null)
        ProductSignals.removeListener(permissionListener)
        rosterWorker.shutdownNow()
        content.close()
        contentWorker.shutdown()
    }
}
