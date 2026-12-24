package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.PowerManager
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.view.View
import android.widget.CompoundButton
import android.widget.LinearLayout
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.protocolv2.V2Domain
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayObserverHealth
import local.androidrelay.companion.relay.RelayPublicationHealth
import local.androidrelay.companion.relay.RelayRuntimeState


internal class ProductPages(
    private val activity: Activity,
    private val settings: ProductSettings,
    private val ui: ProductComponents,
) {
    internal fun homeAlerts(permissions: (String?) -> Unit, updates: () -> Unit): List<HomeAlert> {
        val alerts = mutableListOf<HomeAlert>()
        val installed = activity.packageManager.getPackageInfo(activity.packageName, 0).longVersionCode
        val pairingID by lazy { RelayConfigurationStore.load(activity)?.pairingID }
        if (settings.companionUpdateState(installed) in setOf("prepared", "blocked_permission", "pending_consent"))
            alerts += HomeAlert("update", UiText.text("새 버전을 설치할 수 있어요"), "", action = updates)
        else if (CompanionUpdateCheckResult.hasOffer(pairingID, installed))
            alerts += HomeAlert("update", UiText.text("새 버전이 있어요"), "", action = updates)
        PermissionRequestPresentation.notice(incomingPermissionRequests()) { record ->
            PermissionRequestPresentation.peerName(record.owner, pairingID) ?: UiText.text("확인되지 않은 Mac")
        }?.let { (title, detail) ->
            alerts += HomeAlert("permissions", title, detail) {
                activity.startActivity(ProductPermissionRequestActivity.intent(activity))
            }
        }
        val repair = HomeAlertRepair.home
        val now = android.os.SystemClock.elapsedRealtime()
        if (!settings.off && settings.enabled("notifications") && !RelayNotificationListenerService.isConnected()) {
            val access = ProductPermissions.hasNotificationAccess(activity)
            val step = if (access) repair.step(HomeAlertRepair.LISTENER, now) else HomeAlertRepair.Step.ASK
            alerts += HomeAlert("notifications", UiText.text("알림 연결 확인"), UiText.text(step.listener),
                passing = ProductPermissions.hasNotificationAccess(activity), stays = access && step == HomeAlertRepair.Step.ASK,
                button = if (step == HomeAlertRepair.Step.STUCK) "설정 열기" else "다시 확인",
                action = when {
                    !access -> ({ permissions("notifications") })
                    step == HomeAlertRepair.Step.WORKING -> null
                    step == HomeAlertRepair.Step.STUCK -> ({ ProductAccess.openNotificationAccess(activity) })
                    else -> ({
                        val requested = runCatching {
                            NotificationListenerService.requestRebind(ComponentName(activity, RelayNotificationListenerService::class.java))
                        }.isSuccess
                        if (requested) repairing(HomeAlertRepair.LISTENER) else {
                            repair.fail(HomeAlertRepair.LISTENER, android.os.SystemClock.elapsedRealtime())
                            ProductSignals.localChanged()
                        }
                    })
                })
        } else repair.end(HomeAlertRepair.LISTENER)
        val messagesNeedPermission = settings.enabled("messages") && !ProductPermissions.hasMessagesAccess(activity)
        if (messagesNeedPermission) {
            alerts += HomeAlert("messages", UiText.text("문자 권한 확인"), UiText.text("Mac에서 문자를 읽고 보내려면 확인이 필요해요.")) {
                permissions("messages")
            }
        }
        val callsMissing = if (settings.enabled("calls")) {
            CallCapabilityPresentation.missing(CallCapabilityPresentation.ready(CallCapabilityReadiness.snapshot(activity)))
        } else emptyList()
        CallCapabilityPresentation.summary(callsMissing)?.let { summary ->
            alerts += HomeAlert("calls", UiText.text("전화 권한 확인"), summary) { permissions("calls") }
        }
        val covered = buildSet {
            if (messagesNeedPermission) add(V2Domain.MESSAGES)
            if (callsMissing.isNotEmpty()) add(V2Domain.CALLS)
        }
        val published = RelayPublicationHealth.json()
        val failures = published.keys().asSequence().mapNotNull { key ->
            runCatching { V2Domain.fromWire(key) to published.getString(key) }.getOrNull()
        }.toMap()
        RelayDomainHealthPresentation.notices(RelayObserverHealth.registrations.values, failures, ::domainEnabled, covered,
            android.os.SystemClock.elapsedRealtime()).forEach { notice ->
            val feature = RelayDomainHealthPresentation.feature(notice.domain)
            val working = !notice.asksPermission && repair.step(HomeAlertRepair.OBSERVERS, now) == HomeAlertRepair.Step.WORKING
            alerts += HomeAlert(feature ?: "diagnostics", notice.title, if (working) UiText.text("다시 확인하는 중이에요") else notice.detail,
                passing = !notice.asksPermission, stays = !notice.asksPermission,
                action = if (notice.asksPermission) ({ permissions(feature) }) else if (working) null else ({
                    if (local.androidrelay.companion.relay.RelayEventObserver.reconcileNow()) repairing(HomeAlertRepair.OBSERVERS)
                    else ui.toast(UiText.text("지금은 다시 확인할 수 없어요. 연결 상태를 확인해 주세요."))
                }))
        }
        val linked = ProductConnectionFreshness.isConnected(true, RelayRuntimeState.isConnected, ProductRuntime.lastMacSeen,
            System.currentTimeMillis())
        if (HomeAlert.powerSaveDelays(activity.getSystemService(PowerManager::class.java).isPowerSaveMode,
                expected = settings.connected && !settings.off && pairingID != null, linked = linked, failures = failures.values)) {
            alerts += HomeAlert("power", UiText.text("절전 모드 사용 중"), UiText.text("백그라운드 전달이 늦어질 수 있어요."),
                passing = true) {
                activity.startActivity(Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS))
            }
        }
        return alerts
    }

    private fun repairing(kind: String) {
        HomeAlertRepair.home.begin(kind, android.os.SystemClock.elapsedRealtime())
        ProductSignals.localChanged()
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ ProductSignals.localChanged() }, HomeAlertRepair.WAIT_MS)
    }

    internal fun featureAlerts(feature: String): List<HomeAlert> = HomeAlertWait.home
        .lasting(homeAlerts({}, {}), android.os.SystemClock.elapsedRealtime()).filter { it.kind == feature && it.passing }

    private fun domainEnabled(domain: V2Domain): Boolean = when (domain) {
        V2Domain.DEVICE -> true
        V2Domain.CONTACTS -> settings.enabled("calls") || settings.enabled("messages")
        else -> RelayDomainHealthPresentation.feature(domain)?.let(settings::enabled) ?: false
    }

    private fun incomingPermissionRequests(): List<local.androidrelay.companion.permissions.PermissionRequestRecord> {
        var rows = emptyList<local.androidrelay.companion.permissions.PermissionRequestRecord>()
        val read: (List<local.androidrelay.companion.permissions.PermissionRequestRecord>) -> Unit = { rows = it }
        local.androidrelay.companion.permissions.PhonePermissionRequests.addListener(read)
        local.androidrelay.companion.permissions.PhonePermissionRequests.removeListener(read)
        return rows
    }

    fun waitingPermissionRequests() = PermissionRequestPresentation.waiting(incomingPermissionRequests()).size

    private fun View.followSettings(refresh: () -> Unit) {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> post { if (isAttachedToWindow) refresh() } }
        addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) { settings.prefs.registerOnSharedPreferenceChangeListener(listener); refresh() }
            override fun onViewDetachedFromWindow(view: View) { settings.prefs.unregisterOnSharedPreferenceChangeListener(listener) }
        })
    }

    fun contentDownloadGroup() = ui.column().apply {
        lateinit var masterToggle: CompoundButton
        lateinit var cellularToggle: CompoundButton
        lateinit var meteredToggle: CompoundButton
        lateinit var cellularRow: View
        lateinit var meteredRow: View
        var restoring = false

        fun restore() {
            restoring = true
            try {
                val master = settings.automaticContentSync
                masterToggle.isChecked = master
                cellularToggle.isChecked = settings.allowCellularContentSync
                meteredToggle.isChecked = settings.allowMeteredContentSync
                cellularToggle.isEnabled = master
                meteredToggle.isEnabled = master
                ui.enabled(cellularRow, master)
                ui.enabled(meteredRow, master)
            } finally { restoring = false }
        }

        fun save(value: Boolean, write: (Boolean) -> Unit) {
            if (restoring) return
            try {
                write(value)
            } catch (error: IllegalStateException) {
                if (error.message != "unavailable") throw error
                restore()
                android.widget.Toast.makeText(activity, UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."),
                    android.widget.Toast.LENGTH_SHORT).show()
            }
        }

        val master = settings.automaticContentSync
        masterToggle = ui.toggle(master, UiText.text("자동으로 내려받기")) { save(it, settings::setAutomaticContentSync) }
        cellularToggle = ui.toggle(settings.allowCellularContentSync, UiText.text("모바일 데이터에서도 받기")) {
            save(it, settings::setAllowCellularContentSync)
        }.apply { isEnabled = master }
        meteredToggle = ui.toggle(settings.allowMeteredContentSync, UiText.text("핫스팟과 데이터 제한 Wi-Fi에서도 받기")) {
            save(it, settings::setAllowMeteredContentSync)
        }.apply { isEnabled = master }
        cellularRow = ui.enabled(ui.row(UiText.text("모바일 데이터에서도 받기"), "", cellularToggle), master)
        meteredRow = ui.enabled(ui.row(UiText.text("핫스팟과 데이터 제한 Wi-Fi에서도 받기"), "", meteredToggle), master)
        addView(ui.panel().apply {
            addView(ui.row(UiText.text("자동으로 내려받기"),
                UiText.text("목록과 미리보기를 미리 받아요"), masterToggle))
            addView(cellularRow)
            addView(meteredRow)
        })
        addView(ui.note(UiText.text("원본 사진과 파일은 직접 받을 때만 내려받아요.")))
        followSettings(::restore)
    }
}

internal class HomeAlertWait {
    private val since = HashMap<Pair<String, String>, Long>()

    fun lasting(alerts: List<HomeAlert>, now: Long): List<HomeAlert> {
        since.keys.retainAll(alerts.filter { it.passing }.map { it.kind to it.title }.toSet())
        return alerts.filter { !it.passing || now - since.getOrPut(it.kind to it.title) { now } >= WAIT_MS }
    }

    companion object {
        const val WAIT_MS = 4_000L
        val home = HomeAlertWait()
    }
}

internal class HomeAlertRepair {
    enum class Step(val listener: String) {
        ASK("새 알림 전달이 멈춰 있어요."), WORKING("다시 연결하는 중이에요"), STUCK("폰 설정에서 알림 접근을 껐다 켜 주세요.")
    }

    private val asked = HashMap<String, Long>()

    fun begin(kind: String, now: Long) { asked[kind] = now }
    fun fail(kind: String, now: Long) { asked[kind] = now - WAIT_MS }
    fun end(kind: String) { asked.remove(kind) }
    fun step(kind: String, now: Long): Step = asked[kind]?.let { if (now - it < WAIT_MS) Step.WORKING else Step.STUCK } ?: Step.ASK

    companion object {
        const val WAIT_MS = 8_000L
        const val LISTENER = "listener"
        const val OBSERVERS = "observers"
        val home = HomeAlertRepair()
    }
}

internal class HomeAlert(val kind: String, val title: String, val detail: String, val passing: Boolean = false, val stays: Boolean = false,
    val button: String = "다시 확인", val action: (() -> Unit)?) {
    val key get() = Triple(kind, title, detail)
    companion object {
        fun powerSaveDelays(powerSave: Boolean, expected: Boolean, linked: Boolean, failures: Collection<String>): Boolean =
            powerSave && expected && (!linked || failures.any { it != "size" })
    }
}

internal object ProductAppVersion {
    @Volatile private var cached: android.content.pm.PackageInfo? = null

    fun label(context: android.content.Context): String = shown(info(context)?.versionName)

    fun diagnostic(context: android.content.Context): String =
        info(context)?.let { "${shown(it.versionName)} (${it.longVersionCode})" } ?: "--"

    fun shown(versionName: String?): String = versionName?.trim()?.takeIf { it.isNotEmpty() } ?: "--"

    private fun info(context: android.content.Context): android.content.pm.PackageInfo? = cached ?: synchronized(this) {
        cached ?: try {
            context.packageManager.getPackageInfo(context.packageName, 0).also { cached = it }
        } catch (_: android.content.pm.PackageManager.NameNotFoundException) { null }
    }
}
