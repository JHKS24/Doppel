package local.androidrelay.companion.maccontrol

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.telecom.TelecomManager
import android.widget.Toast
import local.androidrelay.companion.MainActivity
import local.androidrelay.companion.R
import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.RelayConfigurationStore

internal fun MacFindNotice.text() = when (this) {
    MacFindNotice.STOPPED -> UiText.text("소리를 껐어요")
    MacFindNotice.CANCELLED -> UiText.text("Mac 찾기를 그만뒀어요")
    MacFindNotice.MISSED -> UiText.text("Mac을 찾지 못했어요")
    MacFindNotice.STOP_OFFLINE -> UiText.text("Mac에서 멈춰 주세요. 1분 안에 저절로 멈춰요.")
    MacFindNotice.DISABLED -> UiText.text("Mac에서 찾기 꺼짐")
    MacFindNotice.UNSUPPORTED -> UiText.text("이 Mac은 지원하지 않아요")
    MacFindNotice.SOUND_OFF -> UiText.text("Mac 화면에만 표시돼요")
    MacFindNotice.CALL -> UiText.text("통화 중이라 Mac 화면에만 표시돼요")
    MacFindNotice.OUTPUT -> UiText.text("소리를 내지 못해 Mac 화면에만 표시돼요")
    MacFindNotice.FAILED -> UiText.text("Mac 찾기는 잠시 후 다시 시도해 주세요")
}

internal interface MacFindScreen {
    fun ask(state: MacControlUiState)
    fun refresh(state: MacControlUiState)
    fun say(message: String)
}

internal object MacFindRuntime {
    private const val CHANNEL = "find-mac-status"
    private const val NOTIFICATION = 7216
    private const val STORE = "mac-find"
    private const val VALUE = "state"
    private var app: Application? = null
    private var screen: MacFindScreen? = null
    private var home = false
    private var state = MacControlUiState()
    private var displayed: Pair<String, String>? = null

    fun install(application: Application) {
        if (Application.getProcessName() != application.packageName) return
        app = application
        val pairing = RelayConfigurationStore.primaryPairingID(application)
        val stored = application.getSharedPreferences(STORE, Context.MODE_PRIVATE).getString(VALUE, null)
        val restored = if (pairing != null && stored != null) MacFindMemory.decode(stored, pairing) else null
        if (restored == null && stored != null) save(null)
        application.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION)
        MacControlClient.selectFindMac(pairing, restored)
    }

    fun inCall(): Boolean {
        val context = app ?: return false
        val mode = context.getSystemService(AudioManager::class.java)?.mode
        if (mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION) return true
        return context.checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED &&
            runCatching { context.getSystemService(TelecomManager::class.java)?.isInCall == true }.getOrDefault(false)
    }

    fun selectionChanged(pairing: String?) {
        if (app != null) MacControlClient.selectFindMac(pairing)
    }

    fun pendingStop(pairing: String): MacFindStop? {
        val saved = app?.getSharedPreferences(STORE, Context.MODE_PRIVATE)?.getString("stop.$pairing", null) ?: return null
        return MacFindMemory.decode(saved, pairing)?.stop
    }

    fun save(memory: MacFindMemory?) {
        val edit = app?.getSharedPreferences(STORE, Context.MODE_PRIVATE)?.edit() ?: return
        if (memory != null) {
            val stop = memory.stop?.let { MacFindMemory(memory.pairing, stop = it).encode() }
            edit.putString("stop.${memory.pairing}", stop)
        }
        edit.putString(VALUE, memory?.encode()).apply()
    }

    fun front(view: MacFindScreen, onHome: Boolean) {
        screen = view
        home = onHome
        state = MacControlClient.findScreenState()
        view.refresh(state)
        notifyRinging()
    }

    fun leave(view: MacFindScreen) {
        if (screen !== view) return
        screen = null
        home = false
        notifyRinging()
    }

    fun ask(current: MacControlUiState) {
        screen?.ask(current)
    }

    fun update(current: MacControlUiState, event: MacFindNotice?) {
        state = current
        screen?.refresh(current)
        if (event != null) {
            val target = screen
            if (target != null) target.say(event.text())
            else if (event == MacFindNotice.STOP_OFFLINE || event == MacFindNotice.MISSED) {
                app?.let { Toast.makeText(it, event.text(), Toast.LENGTH_LONG).show() }
            }
        }
        notifyRinging()
    }

    fun shouldNotify(value: MacControlUiState, homeVisible: Boolean) =
        !homeVisible && value.findScene == MacFindScene.RINGING && value.findMacActive &&
            value.findMacToken != null && value.findPairingID != null && value.findReport?.startedAtMs != null

    private fun notifyRinging() {
        val context = app ?: return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!shouldNotify(state, home)) {
            if (displayed != null) manager.cancel(NOTIFICATION)
            displayed = null
            return
        }
        val target = (state.findPairingID ?: return) to (state.findMacToken ?: return)
        if (target == displayed) return
        val job = MacControlClient.findJob() ?: return
        val remaining = job.deadline - System.currentTimeMillis()
        if (job.token != target.second || remaining <= 0) return
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, UiText.text("Mac 찾기"),
            NotificationManager.IMPORTANCE_LOW).apply { setSound(null, null); enableVibration(false) })
        val stop = PendingIntent.getBroadcast(context, NOTIFICATION, Intent(context, MacFindStopReceiver::class.java)
            .setIdentifier(target.second).putExtra("pairing", target.first),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val home = PendingIntent.getActivity(context, NOTIFICATION, Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notice = Notification.Builder(context, CHANNEL).setSmallIcon(R.drawable.product_notification)
            .setContentTitle(UiText.text("Mac에서 소리가 나고 있어요")).setContentIntent(home)
            .setOngoing(true).setOnlyAlertOnce(true).setTimeoutAfter(remaining)
            .addAction(Notification.Action.Builder(null, UiText.text("소리 끄기"), stop).build()).build()
        try {
            manager.notify(NOTIFICATION, notice)
            displayed = target
        } catch (_: SecurityException) { displayed = null }
    }
}

class MacFindStopReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pairing = intent.getStringExtra("pairing") ?: return
        MacControlClient.stopFindNotice(pairing, intent.identifier ?: return)
    }
}
