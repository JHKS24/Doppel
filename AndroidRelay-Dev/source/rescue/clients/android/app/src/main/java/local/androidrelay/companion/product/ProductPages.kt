package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.PowerManager
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.view.View
import android.widget.CompoundButton
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.guard.GuardSettingsActivity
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
    fun home(permissions: (String?) -> Unit) = ProductHomeAlerts(activity, ui) { homeAlerts(permissions) }

    val anchors = HashMap<String, View>()

    internal fun homeAlerts(permissions: (String?) -> Unit): List<HomeAlert> {
        val alerts = mutableListOf<HomeAlert>()
        val pairingID by lazy { RelayConfigurationStore.load(activity)?.pairingID }
        PermissionRequestPresentation.notice(incomingPermissionRequests()) { record ->
            PermissionRequestPresentation.peerName(record.owner, pairingID) ?: UiText.text("확인되지 않은 Mac")
        }?.let { (title, detail) ->
            alerts += HomeAlert("permissions", title, detail) {
                activity.startActivity(ProductPermissionRequestActivity.intent(activity))
            }
        }
        if (!settings.off && settings.enabled("notifications") && !RelayNotificationListenerService.isConnected()) {
            alerts += HomeAlert("notifications", UiText.text("알림 연결 확인"), UiText.text("새 알림 전달이 멈춰 있어요.")) {
                if (ProductPermissions.hasNotificationAccess(activity)) {
                    val requested = runCatching {
                        NotificationListenerService.requestRebind(
                            ComponentName(activity, RelayNotificationListenerService::class.java),
                        )
                    }.isSuccess
                    android.widget.Toast.makeText(activity, UiText.text(if (requested)
                        "알림 연결을 다시 요청했어요. 연결되면 이 안내가 사라져요."
                        else "알림 연결을 다시 요청하지 못했어요. 폰 설정에서 알림 접근을 껐다 켜 주세요."),
                        android.widget.Toast.LENGTH_LONG).show()
                } else permissions("notifications")
            }
        }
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
            alerts += HomeAlert(feature ?: "diagnostics", notice.title, notice.detail,
                if (notice.asksPermission) ({ permissions(feature) }) else ({
                    val accepted = local.androidrelay.companion.relay.RelayEventObserver.reconcileNow()
                    android.widget.Toast.makeText(activity, if (accepted) UiText.text("다시 확인을 요청했어요.")
                        else UiText.text("지금은 다시 확인할 수 없어요. 연결 상태를 확인해 주세요."), android.widget.Toast.LENGTH_SHORT).show()
                }))
        }
        if (activity.getSystemService(PowerManager::class.java).isPowerSaveMode) {
            alerts += HomeAlert("power", UiText.text("절전 모드 사용 중"), UiText.text("백그라운드 전달이 늦어질 수 있어요.")) {
                activity.startActivity(Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS))
            }
        }
        return alerts
    }

    private fun domainEnabled(domain: V2Domain): Boolean = when (domain) {
        V2Domain.DEVICE -> true
        V2Domain.CONTACTS -> settings.enabled("calls") || settings.enabled("messages")
        else -> RelayDomainHealthPresentation.feature(domain)?.let(settings::enabled) ?: false
    }

    fun permissionRows(permissions: (String?) -> Unit) = ui.settingsGroup().apply {
        addView(ui.settingsRow("permissions", UiText.text("앱 권한 확인"),
            UiText.text("화면 공유 승인과 ADB 설정은 별도예요."), action = { permissions(null) }))
        addView(ui.groupDivider())
        addView(ui.settingsRow("lock", UiText.text("앱 권한"), UiText.text("Android 설정에서 이 앱의 권한을 직접 바꿔요"), action = {
            activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}")))
        }))
        addView(ui.groupDivider())
        val waiting = PermissionRequestPresentation.waiting(incomingPermissionRequests()).size
        addView(ui.settingsRow("permissions", UiText.text("권한 요청"),
            if (waiting > 0) UiText.format("권한 요청 {0}개가 기다리고 있어요", waiting)
            else UiText.text("Mac과 서로 필요한 권한을 요청해요. 각 기기에서 직접 승인해요."),
            action = { activity.startActivity(ProductPermissionRequestActivity.intent(activity)) }))
    }

    private fun incomingPermissionRequests(): List<local.androidrelay.companion.permissions.PermissionRequestRecord> {
        var rows = emptyList<local.androidrelay.companion.permissions.PermissionRequestRecord>()
        val read: (List<local.androidrelay.companion.permissions.PermissionRequestRecord>) -> Unit = { rows = it }
        local.androidrelay.companion.permissions.PhonePermissionRequests.addListener(read)
        local.androidrelay.companion.permissions.PhonePermissionRequests.removeListener(read)
        return rows
    }

    fun mobileData() = ui.column().apply {
        val configuration = RelayConfigurationStore.load(activity)
        val localOnly = configuration?.localOnly == true
        val configured = configuration != null && !localOnly
        val storageFailure = RelayConfigurationStore.readFailure
        val localSetup = local.androidrelay.companion.adb.adbSetupState(activity)
        val localStatus = UiText.text(local.androidrelay.companion.adb.AdbSetupGuide.summary(localSetup))
        addView(ui.settingsGroup().apply {
            addView(ui.enabled(ui.settingsRow("permissions", UiText.text("ADB 페어링"), localStatus, action = {
                activity.startActivity(Intent(activity, local.androidrelay.companion.adb.OnDeviceAdbActivity::class.java))
            }), localSetup.supported))
            addView(ui.groupDivider())
            addView(ui.settingsRow("settings", UiText.text("백그라운드 실행"), UiText.text("배터리 제한 없이 연결을 유지해요"), action = {
                activity.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            }))
        })
        addView(ui.section().apply {
            addView(ui.statusPill().apply {
                text = if (localOnly) UiText.text("기본 Mac은 로컬 연결") else RelayConnectionPresentation.pill(RelayRuntimeState.connection)
                setTextColor(if (!localOnly && RelayRuntimeState.isConnected) ui.theme.success else ui.theme.secondary)
            }, LinearLayout.LayoutParams(-2, -2).apply { topMargin = ui.theme.dp(12) })
            addView(ui.heading(UiText.text("인터넷 연결")), LinearLayout.LayoutParams(-1, -2).apply { topMargin = ui.theme.dp(18) })
            addView(View(activity), LinearLayout.LayoutParams(-1, ui.theme.dp(12)))
            addView(ui.settingsGroup().apply {
                addView(ui.settingsRow("mobile", UiText.text("인터넷으로 연결"), UiText.text("같은 Wi-Fi가 아니어도 연결을 유지해요"),
                    ui.toggle(settings.mobileDataEnabled, UiText.text("인터넷으로 연결")) { settings.setMobileData(it) }))
                if (activity.packageManager.getLaunchIntentForPackage("com.tailscale.ipn") != null) {
                    val connectivity = activity.getSystemService(ConnectivityManager::class.java)
                    fun vpnOn() = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
                        ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
                    lateinit var vpnToggle: CompoundButton
                    vpnToggle = ui.toggle(vpnOn(), "Tailscale") { on ->
                        if (on != vpnOn()) {
                            activity.sendBroadcast(Intent(if (on) "com.tailscale.ipn.CONNECT_VPN" else "com.tailscale.ipn.DISCONNECT_VPN")
                                .setClassName("com.tailscale.ipn", "com.tailscale.ipn.IPNReceiver"))
                            vpnToggle.postDelayed({ vpnToggle.isChecked = vpnOn() }, 8_000)
                        }
                    }
                    addView(ui.groupDivider())
                    addView(ui.settingsRow("shield", "Tailscale", UiText.text("삼성 월렛처럼 VPN을 막는 앱을 쓸 땐 잠시 꺼 두세요"), vpnToggle))
                }
                addView(ui.groupDivider())
                val label = UiText.text("모바일 데이터에서는 알림 멈춤")
                addView(ui.settingsRow("notifications", label, UiText.text("Wi-Fi에서 자동 재개"),
                    ui.toggle(settings.pauseNotificationsOnCellular, label) { settings.setPauseNotificationsOnCellular(it) }))
            })
            addView(ui.sectionCaption(UiText.text("콘텐츠 내려받기")))
            addView(contentDownloadGroup())
            addView(ui.sectionCaption(UiText.text("현재 상태")))
            addView(ui.settingsGroup().apply {
                addView(ui.settingsRow("mobile", UiText.text("휴대폰 네트워크"), phoneNetworkLabel(activity) ?: UiText.text("인터넷 연결 없음")))
                addView(ui.groupDivider())
                addView(dataUsageRow())
                addView(ui.groupDivider())
                val relayState = RelayRuntimeState.connection
                addView(ui.settingsRow("server", UiText.text("연결 서버"), when {
                    storageFailure != null -> UiText.text("연결 정보를 읽지 못했어요")
                    localOnly -> UiText.text("기본 Mac은 USB나 같은 Wi-Fi로 연결해요. 인터넷 연결은 해당 Mac에서 따로 설정해 주세요.")
                    !settings.mobileDataEnabled -> UiText.text("인터넷 연결 기능이 꺼져 있어요")
                    !settings.connected -> ProductMacConnectionPresentation.phoneHold(activity, settings) ?: UiText.text("연결을 일시 중지했어요")
                    configured -> RelayConnectionPresentation.detail(relayState, System.currentTimeMillis(),
                        android.os.SystemClock.elapsedRealtime())
                    else -> UiText.text("Mac에서 먼저 페어링해 주세요")
                }))
                if (settings.connected && configuration != null) {
                    addView(ui.groupDivider())
                    addView(ui.settingsRow("mobile", UiText.text("지금 다시 연결"), UiText.text("기존 연결을 해제하고 새로 연결해요. 페어링과 권한은 유지돼요."), action = {
                        settings.retryRelayConnection()
                        android.widget.Toast.makeText(activity, UiText.text("다시 연결을 시도하는 중이에요"), android.widget.Toast.LENGTH_SHORT).show()
                    }))
                }

            })
            addView(ui.caption(DataUsagePresentation.note()).apply {
                setPadding(ui.theme.dp(8), ui.theme.dp(10), ui.theme.dp(8), 0)
            })
            addView(ui.caption(UiText.text("화면 화질과 데이터 사용량은 Mac에서 조절해요.")).apply {
                setPadding(ui.theme.dp(8), ui.theme.dp(10), ui.theme.dp(8), 0)
            })
        })
    }

    private fun dataUsageRow(): View {
        val reading = ProductDataUsage.today(activity)
        val row = ui.settingsRow("mobile", DataUsagePresentation.title(), DataUsagePresentation.detail(reading))
        if (reading == DataUsageReading.Checking) row.postDelayed(object : Runnable {
            var tries = 0
            override fun run() {
                val next = ProductDataUsage.today(activity)
                ui.rowSubtitle(row)?.text = DataUsagePresentation.detail(next)
                if (next == DataUsageReading.Checking && ++tries < 10) row.postDelayed(this, 1_000)
            }
        }, 1_000)
        return row
    }


    private fun rowsInto(group: android.view.ViewGroup, actions: List<Action>) {
        actions.forEachIndexed { index, value ->
            if (index > 0) group.addView(ui.groupDivider())
            group.addView(ui.settingsRow(value.kind, value.title, value.subtitle, action = value.action).apply {
                if (value.kind == "diagnostics") { isFocusable = true; anchors["diagnostics"] = this }
            })
        }
    }

    fun openScreenProtection() {
        activity.startActivity(Intent(activity, GuardSettingsActivity::class.java))
    }

    fun settingsSubTitle(id: String): String = UiText.text(when (id) {
        "download" -> "콘텐츠 내려받기"
        "storage" -> "저장 공간"
        "guard" -> "화면 보호와 백그라운드"
        "monitor" -> "앱 부하"
        "about" -> "업데이트"
        "diagnostics" -> "진단"
        "dev" -> "개발자"
        else -> "설정"
    })

    fun settingsSub(id: String, copy: () -> Unit) = ui.column().apply {
        when (id) {
            "download" -> addView(contentDownloadGroup())
            "storage" -> addView(ProductStorageSection(activity, ui))
            "guard" -> addView(ui.settingsGroup().apply {
                rowsInto(this, listOf(
                    Action("shield", UiText.text("화면 보호"), "") { activity.startActivity(Intent(activity, GuardSettingsActivity::class.java)) },
                    Action("settings", UiText.text("백그라운드 실행"), "") { activity.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) },
                    Action("lock", UiText.text("앱 권한"), "") {
                        activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}")))
                    },
                ))
            })
            "monitor" -> addView(ProductResourceSettingsSection(activity, ui))
            "about" -> addView(companionUpdatesGroup())
            "diagnostics" -> addView(ui.settingsGroup().apply {
                rowsInto(this, listOf(
                    Action("diagnostics", UiText.text("진단 정보 보기"), "") { ui.help(UiText.text("진단 정보"), diagnostic()) },
                    Action("copy", UiText.text("진단 정보 복사"), "") { copy(); android.widget.Toast.makeText(activity, UiText.text("진단 정보를 복사했어요."), android.widget.Toast.LENGTH_SHORT).show() },
                ))
            })
            "dev" -> addView(ui.settingsGroup().apply {
                addView(ui.settingsRow("settings", UiText.text("개발자 모드"), UiText.text("상세 진단 표시"),
                    ui.toggle(settings.prefs.getBoolean("developer", false), UiText.text("개발자 모드")) {
                        settings.prefs.edit().putBoolean("developer", it).apply()
                    }))
            })
            else -> Unit
        }
    }

    private fun companionUpdateCheck(status: (String) -> Unit, offer: (Boolean) -> Unit): View = ui.action(UiText.text("업데이트 확인")) {
        offer(false)
        askCompanionUpdate(quiet = false, status, offer)
    }
    private fun askCompanionUpdate(quiet: Boolean, status: (String) -> Unit, offer: (Boolean) -> Unit) {
        val installed = activity.packageManager.getPackageInfo(activity.packageName, 0).longVersionCode
        local.androidrelay.companion.maccontrol.MacControlClient.companionUpdate(false) { reply ->
            val version = reply?.state?.companionUpdateVersion?.value
            if (reply?.ok != true || version == null) { if (!quiet) status(UiText.text("Mac 연결과 업데이트 설정을 확인해 주세요.")) }
            else if (version <= installed) { status(UiText.text("최신 버전이에요.")); offer(false) }
            else { status(UiText.text("새 버전이 있어요.")); offer(true) }
        }
    }
    private fun companionUpdateDownload(status: (String) -> Unit): View {
        lateinit var button: View
        button = ui.action(UiText.text("업데이트 받기")) {
            button.isEnabled = false
            local.androidrelay.companion.maccontrol.MacControlClient.companionUpdate(true) { started ->
                button.isEnabled = true
                if (started?.ok == true) { button.visibility = View.GONE; status(UiText.text("Mac에 업데이트를 요청했어요.")) }
                else status(UiText.text("Mac 연결과 업데이트 설정을 확인해 주세요."))
            }
        }
        button.visibility = View.GONE
        return button
    }

    private val companionUpdateBusyStates = setOf("transferring", "paused_transfer", "verifying_transfer", "staged",
        "prepared", "blocked_permission", "pending_consent", "installing", "awaiting_reconnect")

    private fun companionUpdatesGroup() = ui.column().apply {
        val installed = activity.packageManager.getPackageInfo(activity.packageName, 0).longVersionCode
        fun statusText(): String? = when (settings.companionUpdateState(installed)) {
            "transferring" -> settings.companionUpdateTransferStatus()?.let {
                UiText.format("업데이트 파일 받는 중 ({0} / {1} 바이트)", it.durableOffset, it.size)
            } ?: UiText.text("업데이트 파일 받는 중")
            "paused_transfer" -> UiText.text("전송이 잠시 멈췄어요. 연결된 Mac에서 이어받아요.")
            "verifying_transfer" -> UiText.text("받은 업데이트 파일 확인 중")
            "staged" -> UiText.text("파일을 다 받았어요. 업데이트 파일을 확인하는 중이에요.")
            "prepared" -> UiText.text("설치 화면을 준비했어요. 화면이 뜨지 않으면 아래 버튼으로 이어서 진행해 주세요.")
            "blocked_permission" -> UiText.text("업데이트 파일을 받았어요. 폰 설정에서 앱 설치 권한을 켜 주세요.")
            "pending_consent" -> UiText.text("업데이트 파일을 받았어요. 폰에서 설치 확인을 기다리고 있어요.")
            "installing" -> UiText.text("안드로이드에서 업데이트를 설치하고 있어요.")
            "awaiting_reconnect" -> UiText.text("설치를 진행했어요. 버전을 확인하려면 Mac에 다시 연결해 주세요.")
            "unknown", "revoked" -> UiText.text("설치 결과를 확인할 수 없어요. Mac에 다시 연결해 확인하거나 직접 다시 시도해 주세요.")
            "rejected" -> UiText.text("안드로이드에서 업데이트를 취소했어요.")
            "revoked_before_install" -> UiText.text("업데이트가 중단됐어요. 설정을 켜고 다시 진행해 주세요.")
            else -> null
        }
        var restoring = false
        val controls = mutableListOf<Pair<CompoundButton, () -> Boolean>>()
        fun toggle(title: String, current: () -> Boolean, write: (Boolean) -> Unit): View {
            lateinit var control: CompoundButton
            control = ui.toggle(current(), title) { value ->
                if (!restoring) try { write(value) } catch (error: IllegalStateException) {
                    if (error.message != "unavailable") throw error
                    restoring = true; control.isChecked = current(); restoring = false
                    android.widget.Toast.makeText(activity, UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."),
                        android.widget.Toast.LENGTH_SHORT).show()
                }
            }
            controls += control to current
            return ui.settingsRow("refresh", title, "", control)
        }
        addView(ui.group(null, ui.valueRow(UiText.text("앱 버전"), ProductAppVersion.label(activity)).first.also {
            it.isFocusable = true; anchors["about"] = it
        }))
        val statusCaption = ui.caption(statusText() ?: "").apply { visibility = if (text.isEmpty()) View.GONE else View.VISIBLE }
        addView(statusCaption)
        val kept = CompanionUpdateCheckResult.takeIf { it.installed == installed }
        val checkCaption = ui.caption(kept?.text ?: "").apply { visibility = if (kept?.text.isNullOrEmpty()) View.GONE else View.VISIBLE }
        addView(checkCaption)
        val checkResult: (String) -> Unit = { text ->
            CompanionUpdateCheckResult.installed = installed; CompanionUpdateCheckResult.text = text
            checkCaption.text = text
            checkCaption.visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
        }
        lateinit var download: View
        download = companionUpdateDownload { text ->
            if (download.visibility == View.GONE) CompanionUpdateCheckResult.offered = false
            checkResult(text)
        }
        if (kept?.offered == true) download.visibility = View.VISIBLE
        val offer: (Boolean) -> Unit = { offered ->
            CompanionUpdateCheckResult.offered = offered
            download.visibility = if (offered) View.VISIBLE else View.GONE
        }
        addView(companionUpdateCheck(checkResult, offer))
        addView(download)
        addView(ui.settingsGroup().apply {
            addView(toggle(UiText.text("연결된 Mac에서 업데이트 받기"), { settings.companionUpdatesEnabled }, settings::setCompanionUpdatesEnabled))
            addView(ui.groupDivider())
            addView(toggle(UiText.text("업데이트 자동 받기"), { settings.automaticCompanionUpdates }, settings::setAutomaticCompanionUpdates))
            addView(ui.groupDivider())
            addView(toggle(UiText.text("모바일 데이터로 업데이트 허용"), { settings.allowMeteredCompanionUpdates }, settings::setAllowMeteredCompanionUpdates))
        })
        lateinit var continuation: View
        fun refresh() {
            val text = statusText() ?: ""
            if (statusCaption.text.toString() != text) statusCaption.text = text
            statusCaption.visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
            continuation.visibility = if (settings.companionUpdateState(installed) in
                setOf("prepared", "blocked_permission", "pending_consent", "revoked_before_install")) View.VISIBLE else View.GONE
            restoring = true
            try { controls.forEach { (control, read) -> control.isChecked = read() } }
            finally { restoring = false }
        }
        continuation = ui.action(UiText.text("안드로이드 설치 화면으로 이동")) {
            continuation.isEnabled = false
            local.androidrelay.companion.relay.CompanionPackageInstaller.continueOnPhoneAsync(activity) { result ->
                if (activity.isFinishing || activity.isDestroyed) return@continueOnPhoneAsync
                continuation.isEnabled = true
                if (result.isFailure) ui.help(UiText.text("업데이트 확인"),
                    UiText.text("폰의 설치 알림과 앱 설치 권한을 확인한 뒤 다시 연결해 주세요. 실패하면 직접 다시 시도할 수 있어요."))
                if (continuation.isAttachedToWindow) refresh()
            }
        }
        addView(continuation)
        refresh()
        val changed: () -> Unit = { post { if (isAttachedToWindow) refresh() } }
        var asked = false
        addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) {
                ProductSignals.addListener(changed); refresh()
                if (!asked && settings.companionUpdateState(installed) !in companionUpdateBusyStates) {
                    asked = true
                    askCompanionUpdate(quiet = true, checkResult, offer)
                }
            }
            override fun onViewDetachedFromWindow(view: View) { ProductSignals.removeListener(changed) }
        })
        addView(ui.caption(UiText.text("연결된 Mac 앱의 안전한 업데이트 파일만 받아요. 폰에서 권한과 설치 확인이 필요할 수 있고, 무선 디버깅은 필요 없어요.")))
    }

    private fun contentDownloadGroup() = ui.column().apply {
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
        cellularRow = ui.enabled(ui.settingsRow("mobile", UiText.text("모바일 데이터에서도 받기"), "", cellularToggle), master)
        meteredRow = ui.enabled(ui.settingsRow("mobile", UiText.text("핫스팟과 데이터 제한 Wi-Fi에서도 받기"), "", meteredToggle), master)
        addView(ui.settingsGroup().apply {
            addView(ui.settingsRow("mobile", UiText.text("자동으로 내려받기"),
                UiText.text("목록과 미리보기를 미리 받아요"), masterToggle))
            addView(ui.groupDivider())
            addView(cellularRow)
            addView(ui.groupDivider())
            addView(meteredRow)
        })
        addView(ui.caption(UiText.text("원본 사진과 파일은 직접 받을 때만 내려받아요.")).apply {
            setPadding(ui.theme.dp(8), ui.theme.dp(8), ui.theme.dp(8), 0)
        })
    }

    fun diagnostic() = buildString {
        appendLine("${ProductName.app} / product-v1")
        appendLine("App version: ${ProductAppVersion.diagnostic(activity)}")
        appendLine("Android ${android.os.Build.VERSION.RELEASE}")
        appendLine("ADB protected provider / ${if (settings.connected) "enabled" else "paused"}")
        appendLine("Notification listener: ${RelayNotificationListenerService.isConnected()}")
        appendLine("Features: ${ProductSettings.FEATURES.filter(settings::enabled).joinToString()}")
        appendLine("Mobile data: ${settings.mobileDataEnabled}; Direct=${RelayRuntimeState.isConnected}; configured=${RelayConfigurationStore.load(activity) != null}")
    }

    private data class Action(val kind: String, val title: String, val subtitle: String, val action: () -> Unit)
}

internal object CompanionUpdateCheckResult {
    var installed = -1L
    var text = ""
    var offered = false
}

internal class HomeAlert(val kind: String, val title: String, val detail: String, val action: (() -> Unit)?) {
    val key get() = Triple(kind, title, detail)
}

internal class ProductHomeAlerts(
    activity: Activity,
    private val ui: ProductComponents,
    private val alerts: () -> List<HomeAlert>,
) : LinearLayout(activity) {
    private val alertBox = ui.column()
    private var shownAlerts: List<Triple<String, String, String>>? = null
    private val oneTimeStatus = ui.caption("").apply { setPadding(ui.theme.dp(8), ui.theme.dp(2), 0, 0) }
    private val oneTimeCancel = ui.detailAction(UiText.text("보내기 취소")) {
        local.androidrelay.companion.clipboard.ClipboardOneTimeOffer.clear()
        ProductSignals.clipboardImageChanged()
        refresh()
    }.apply { setPadding(ui.theme.dp(8), ui.theme.dp(8), 0, ui.theme.dp(8)) }
    private val macStateListener: (local.androidrelay.companion.maccontrol.MacControlUiState) -> Unit = {}

    init {
        orientation = VERTICAL
        addView(oneTimeStatus)
        addView(oneTimeCancel)
        addView(alertBox, LayoutParams(-1, -2))
        refresh()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        local.androidrelay.companion.maccontrol.MacControlClient.addListener(macStateListener)
    }

    override fun onDetachedFromWindow() {
        local.androidrelay.companion.maccontrol.MacControlClient.removeListener(macStateListener)
        super.onDetachedFromWindow()
    }

    private fun refreshOneTime() {
        val state = local.androidrelay.companion.clipboard.ClipboardOneTimeOffer.state
        val pending = ClipboardOneTimePresentation.pending(state)
        oneTimeStatus.text = if (pending) ClipboardOneTimePresentation.state(state) else ""
        oneTimeStatus.visibility = if (pending) View.VISIBLE else View.GONE
        oneTimeCancel.visibility = if (pending) View.VISIBLE else View.GONE
    }

    private fun alertRow(alert: HomeAlert): View = LinearLayout(context).apply {
        orientation = HORIZONTAL
        gravity = android.view.Gravity.CENTER_VERTICAL
        minimumHeight = ui.theme.dp(56)
        setPadding(ui.theme.dp(16), ui.theme.dp(8), ui.theme.dp(16), ui.theme.dp(8))
        contentDescription = alert.title + ", " + alert.detail
        val action = alert.action
        if (action != null) {
            isClickable = true; isFocusable = true
            background = ui.theme.ripple(android.graphics.Color.TRANSPARENT, 12, stroke = null)
            setOnClickListener { action() }
        }
        addView(ProductGlyphView(context, "alert", ui.theme.accent), LayoutParams(ui.theme.dp(24), ui.theme.dp(24)))
        addView(ui.body(alert.title).apply { typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL) },
            LayoutParams(0, -2, 1f).apply { marginStart = ui.theme.dp(12) })
        addView(TextView(context).apply {
            text = UiText.text("확인")
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(if (ui.theme.dark) 0xFFE3B04B.toInt() else 0xFFB7791F.toInt())
            setPadding(ui.theme.dp(8), ui.theme.dp(2), ui.theme.dp(8), ui.theme.dp(2))
            background = ui.theme.rounded(ui.theme.accentSoft, 12)
        }, LayoutParams(-2, -2).apply { marginStart = ui.theme.dp(8) })
    }

    private fun refreshAlerts() {
        val current = alerts()
        val keys = current.map { it.key }
        if (keys == shownAlerts) return
        shownAlerts = keys
        alertBox.removeAllViews()
        if (current.isEmpty()) return
        alertBox.addView(ui.workspaceCaption(UiText.text("확인 필요")))
        alertBox.addView(ui.workspaceGroup().apply {
            current.forEachIndexed { index, alert ->
                if (index > 0) addView(ui.groupDivider())
                addView(alertRow(alert))
            }
        })
    }

    fun refresh() {
        refreshOneTime()
        refreshAlerts()
    }
}

internal object ProductHomeShortcutPresentation {
    fun blocked(connected: Boolean, enabled: Boolean): String? = when {
        !enabled -> UiText.text("꺼져 있어요")
        !connected -> UiText.text("일시 중지")
        else -> null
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

private fun phoneNetworkLabel(activity: Activity): String? {
        val connectivity = activity.getSystemService(ConnectivityManager::class.java)
        val capabilities = connectivity.getNetworkCapabilities(connectivity.activeNetwork)
        return when {
            capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true -> "Wi-Fi"
            capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true -> UiText.text("모바일 데이터")
            else -> null
        }
}
