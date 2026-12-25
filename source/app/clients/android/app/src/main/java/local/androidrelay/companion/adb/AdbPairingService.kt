package local.androidrelay.companion.adb

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.app.Service
import android.content.Intent
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import local.androidrelay.companion.R
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductSignals

class AdbPairingService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var discovery: LocalAdbDiscovery? = null
    private var ownsOperation = false
    private var stopped = false
    private var hint: String? = null
    private var lastNotification = ""
    private var channel = AdbSetupNotificationChannel.ROUTINE
    private val changes: () -> Unit = { handler.post { if (!stopped) refresh() }; Unit }
    private val observer = object : ContentObserver(handler) {
        override fun onChange(selfChange: Boolean) { refresh(); ProductSignals.changed() }
    }
    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) { handler.post { refresh(); ProductSignals.changed() } }
        override fun onLost(network: Network) { handler.post { refresh(); ProductSignals.changed() } }
    }
    private val timeout = Runnable { finishSession(false, "설정 시간이 지났어요. ‘설정 이어하기’를 눌러 이어서 진행해 주세요.") }
    override fun onCreate() {
        super.onCreate()
        running = true; cancelled = false; stopped = false
        val manager = getSystemService(NotificationManager::class.java)
        channel = AdbSetupNotificationChannel.ensure(manager)
        manager.cancel(RESULT_ID)
        startForeground(ID, notification())
        for (key in listOf(Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, "adb_wifi_enabled")) {
            contentResolver.registerContentObserver(Settings.Global.getUriFor(key), false, observer)
        }
        runCatching { getSystemService(ConnectivityManager::class.java).registerNetworkCallback(
            NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), network) }
        ProductSignals.addListener(changes)
        renewDeadline()
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        renewDeadline()
        when (intent?.action) {
            CANCEL -> { cancelled = true; if (ownsOperation) OnDeviceAdb.cancel(); stopSelf() }
            PAIR -> submit((RemoteInput.getResultsFromIntent(intent)?.getCharSequence(CODE)
                ?: intent.getStringExtra(CODE))?.toString()?.trim().orEmpty())
            else -> { hint = null; refresh() }
        }
        return START_NOT_STICKY
    }
    internal fun renewDeadline() { handler.removeCallbacks(timeout); handler.postDelayed(timeout, 300_000) }
    internal fun submit(code: String) {
        if (stopped || ownsOperation || OnDeviceAdb.isBusy) return
        lastNotification = ""
        if (!code.matches(Regex("[0-9]{6}"))) { hint = "숫자 6자리를 입력해 주세요"; refresh(); return }
        val port = pairingPort
        if (port == 0) { hint = "‘페어링 코드로 기기 페어링’을 다시 눌러 주세요. 입력 창이 준비되면 코드를 입력해 주세요."; refresh(); return }
        stopDiscovery()
        hint = null; ownsOperation = true
        val started = OnDeviceAdb.pair(this, code, port) { success ->
            ownsOperation = false
            if (stopped) return@pair
            if (success) finishSession(true, "화면 제어와 자동 감지를 쓸 수 있어요.")
            else { hint = AdbSetupGuide.pairFailedHint(OnDeviceAdb.isPaired(this), OnDeviceAdb.failure); refresh() }
        }
        if (!started) ownsOperation = false
        renewDeadline(); refresh()
    }
    private fun stopDiscovery() { discovery?.close(); discovery = null; pairingPort = 0 }
    private fun refresh() {
        if (stopped) return
        val input = adbSetupState(this)
        if (AdbSetupGuide.completed(input, ownsOperation || OnDeviceAdb.isBusy)) {
            finishSession(true, "화면 제어와 자동 감지를 쓸 수 있어요.")
            return
        }
        val wantsCode = AdbSetupGuide.wantsPairingCode(input)
        if (!ownsOperation && wantsCode && discovery == null) {
            discovery = LocalAdbDiscovery(this, "_adb-tls-pairing._tcp.") { port ->
                if (!stopped && !ownsOperation) {
                    pairingPort = port
                    if (port > 0) hint = null
                    updateNotification()
                    ProductSignals.changed()
                }
            }.also { it.start() }
        } else if (ownsOperation || !wantsCode) stopDiscovery()
        updateNotification()
    }
    private fun updateNotification() {
        val view = AdbSetupGuide.view(adbSetupState(this))
        val fingerprint = "${view.title}|${hint ?: view.detail}|${pairingPort > 0}|${OnDeviceAdb.isBusy}"
        if (fingerprint == lastNotification) return
        lastNotification = fingerprint
        getSystemService(NotificationManager::class.java).notify(ID, notification())
    }
    private fun notification(): Notification {
        val view = AdbSetupGuide.view(adbSetupState(this))
        val builder = Notification.Builder(this, channel).setSmallIcon(R.drawable.product_notification)
            .setContentTitle("${AdbSetupGuide.stepLabel(view)}, ${UiText.text(view.title)}")
            .setContentText(UiText.text(hint ?: view.detail))
            .setStyle(Notification.BigTextStyle().bigText(UiText.text(hint ?: view.detail)))
            .setContentIntent(openIntent()).setGroup("relay.local-adb.setup")
            .setOngoing(true).setOnlyAlertOnce(true).setVisibility(Notification.VISIBILITY_PRIVATE)
        if (pairingPort > 0 && !OnDeviceAdb.isBusy) {
            val input = PendingIntent.getService(this, 1, Intent(this, AdbPairingService::class.java).setAction(PAIR),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
            builder.addAction(Notification.Action.Builder(null, UiText.text("코드 입력"), input)
                .addRemoteInput(RemoteInput.Builder(CODE).setLabel(UiText.text("6자리 코드")).build()).build())
        } else if (!OnDeviceAdb.isBusy) {
            builder.addAction(Notification.Action.Builder(null, UiText.text("다음 단계"), openIntent(true)).build())
        }
        val cancel = PendingIntent.getService(this, 2, Intent(this, AdbPairingService::class.java).setAction(CANCEL), PendingIntent.FLAG_IMMUTABLE)
        return builder.addAction(Notification.Action.Builder(null, UiText.text("취소"), cancel).build()).build()
    }
    private fun openIntent(next: Boolean = false) = PendingIntent.getActivity(this, if (next) 4 else 0,
        Intent(this, OnDeviceAdbActivity::class.java).putExtra("next", next)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    private fun finishSession(success: Boolean, message: String) {
        if (ownsOperation) OnDeviceAdb.cancel()
        ownsOperation = false
        getSystemService(NotificationManager::class.java).notify(RESULT_ID,
            Notification.Builder(this, channel).setSmallIcon(R.drawable.product_notification)
                .setContentTitle(UiText.text(if (success) "ADB 페어링 완료" else "설정이 일시 중지됐어요"))
                .setContentText(UiText.text(message)).setStyle(Notification.BigTextStyle().bigText(UiText.text(message)))
                .setContentIntent(openIntent()).setAutoCancel(true).setTimeoutAfter(300_000).setOnlyAlertOnce(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .addAction(Notification.Action.Builder(null, UiText.text(if (success) "확인" else "설정 이어하기"), openIntent()).build()).build())
        stopSelf()
    }
    override fun onDestroy() {
        stopped = true; running = false
        if (ownsOperation) OnDeviceAdb.cancel()
        ProductSignals.removeListener(changes)
        contentResolver.unregisterContentObserver(observer)
        runCatching { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(network) }
        stopDiscovery()
        handler.removeCallbacksAndMessages(null)
        stopForeground(STOP_FOREGROUND_REMOVE); ProductSignals.changed(); super.onDestroy()
    }
    override fun onBind(intent: Intent?): IBinder? = null
    companion object {
        @Volatile var running = false; private set
        @Volatile var cancelled = false; private set
        @Volatile var pairingPort = 0; private set
        private const val ID = 4218
        private const val RESULT_ID = 4219
        internal const val PAIR = "local-adb.pair"
        private const val CANCEL = "local-adb.cancel"
        internal const val CODE = "local-adb-code"
    }
}
