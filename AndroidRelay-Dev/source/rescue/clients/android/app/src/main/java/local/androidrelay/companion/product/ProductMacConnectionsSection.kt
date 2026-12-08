package local.androidrelay.companion.product

import android.app.Activity
import android.app.AlertDialog
import android.text.InputFilter
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayPairingProfile
import local.androidrelay.companion.relay.RelayRuntimeState
import local.androidrelay.companion.relay.RelayPhoneSessions
import local.androidrelay.companion.relay.PathManager

internal class ProductMacConnectionsSection(
    private val activity: Activity,
    private val settings: ProductSettings,
    private val ui: ProductComponents,
    private val renameSheet: ((RelayPairingProfile) -> Unit)? = null,
) : LinearLayout(activity) {
    private val removals = PairingReceiptRemoval(local.androidrelay.companion.relay.RelayExecution.inbound,
        java.util.concurrent.Executor { task -> android.os.Handler(android.os.Looper.getMainLooper()).post(task) }, settings::removeMac)
    private val refreshQueued = java.util.concurrent.atomic.AtomicBoolean()
    private val changed: () -> Unit = {
        if (refreshQueued.compareAndSet(false, true)) {
            post { refreshQueued.set(false); if (isAttachedToWindow) refresh() }
        }
    }

    init {
        orientation = VERTICAL
        refresh()
        addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) {
                ProductSignals.addListener(changed)
                ProductSignals.addLocalListener(changed)
                refresh()
            }
            override fun onViewDetachedFromWindow(view: View) {
                ProductSignals.removeListener(changed)
                ProductSignals.removeLocalListener(changed)
            }
        })
    }

    private fun note(text: String) = ui.caption(text).apply { setPadding(ui.theme.dp(4), 0, 0, 0) }

    private fun refresh() {
        removeAllViews()
        addView(ui.sectionCaption(UiText.text("저장된 Mac")))
        val profiles = runCatching { RelayConfigurationStore.loadProfiles(activity) }.getOrNull()
        if (profiles == null || RelayConfigurationStore.readFailure != null) {
            addView(note(UiText.text("저장된 Mac을 읽지 못했어요. 연결 정보를 변경하지 않았어요.")))
            addView(ui.action(UiText.text("다시 시도")) { refresh() })
            return
        }
        val primary = runCatching { RelayConfigurationStore.primaryPairingID(activity) }
        if (primary.isFailure || RelayConfigurationStore.readFailure != null) {
            addView(note(UiText.text("저장된 Mac을 읽지 못했어요. 연결 정보를 변경하지 않았어요.")))
            addView(ui.action(UiText.text("다시 시도")) { refresh() })
            return
        }
        if (profiles.isEmpty()) addView(note(UiText.text("아직 저장된 Mac이 없어요. 사용할 Mac에서 먼저 연결해 주세요.")))
        else {
            addView(note(UiText.text("전환하면 다른 Mac 연결은 꺼져요. 여러 Mac을 함께 쓰려면 각 Mac의 연결 사용을 켜 주세요.")))
            addView(note(UiText.text("양방향 클립보드, 폰에서 고른 파일 공유, Mac 제어는 기본 Mac에서 써요. 알림, 문자와 최근 사진, 파일 조회는 연결된 Mac에서 함께 쓸 수 있어요. 다른 Mac에서는 알림 내용이 숨겨져요.")))
            profiles.forEach { profile -> addView(profileCard(profile, profile.pairingID == primary.getOrNull())) }
        }
        addView(ui.settingsGroup().apply {
            addView(ui.settingsRow("computer", UiText.text("다른 Mac 추가"), UiText.text("새 Mac에서 USB로 연결하고 페어링해요"), action = {
                ui.help(UiText.text("다른 Mac 추가"), UiText.format(ADD_MAC_GUIDE, ProductName.app))
            }))
        })
    }

    private fun profileCard(profile: RelayPairingProfile, primary: Boolean) = ui.settingsGroup().apply {
        val id = profile.pairingID
        val paths = RelayPhoneSessions.current(id)?.paths
        val authenticatedPath = paths?.current != null && (!profile.configuration.localOnly ||
            paths.kind in setOf(PathManager.Kind.USB, PathManager.Kind.LAN, PathManager.Kind.WIRELESS_ADB))
        val status = ProductMacConnectionPresentation.status(profile.enabled, settings.connected,
            settings.mobileDataEnabled, RelayRuntimeState.connection(id), System.currentTimeMillis(),
            android.os.SystemClock.elapsedRealtime(), localOnly = profile.configuration.localOnly,
            authenticatedPath = authenticatedPath, phoneHold = ProductMacConnectionPresentation.phoneHold(activity, settings))
        val reachabilityDetail = if (profile.enabled && settings.connected && !authenticatedPath &&
            local.androidrelay.companion.bridge.NativeLANRuntime.hasLocalSignal)
            UiText.text("Wi-Fi 신호는 있지만 Mac에 닿지 않음") else null
        val connectionStatus = reachabilityDetail?.let { status + "\n" + it } ?: status
        val detail = if (profile.configuration.localOnly) UiText.text("USB, 같은 Wi-Fi 연결") + "\n" + connectionStatus else connectionStatus
        addView(ui.settingsRow("computer", profile.displayName, detail,
            value = if (primary) UiText.text("기본 Mac") else null))
        addView(ui.groupDivider())
        var restoring = false
        lateinit var toggle: android.widget.CompoundButton
        toggle = ui.toggle(profile.enabled, UiText.format("{0} 연결 사용", profile.displayName)) { enabled ->
            if (!restoring && !mutate { settings.setMacConnectionEnabled(id, enabled) }) {
                restoring = true
                toggle.isChecked = profile.enabled
                restoring = false
            }
        }
        addView(ui.settingsRow("mobile", UiText.text("이 Mac 연결 사용"),
            UiText.text("다른 Mac을 끄지 않고 함께 연결해요"), toggle))
        addView(ui.groupDivider())
        addView(ui.settingsRow("refresh", UiText.text("이 Mac으로 전환"),
            UiText.text("다른 Mac 연결을 끄고 기본 Mac으로 선택해요"), action = {
                mutate { settings.switchToMac(id) }
            }))
        if (profile.enabled && !primary) {
            addView(ui.groupDivider())
            addView(ui.settingsRow("computer", UiText.text("기본 Mac으로 선택"),
                UiText.text("다른 Mac 연결을 유지하고 공유와 제어 대상을 바꿔요"), action = {
                    mutate { settings.selectPrimaryMac(id) }
                }))
        }
        addView(ui.groupDivider())
        addView(ui.settingsRow("settings", UiText.text("이름 바꾸기"), "", action = { renameSheet?.invoke(profile) ?: rename(profile) }))
        addView(ui.groupDivider())
        addView(ui.settingsRow("settings", UiText.text("이 Mac 연결 정보 지우기"), "", danger = true, action = { remove(profile) }))
    }

    private fun mutate(action: () -> Unit): Boolean = try {
        action()
        refresh()
        true
    } catch (_: Exception) {
        ui.help(UiText.text("Mac 연결 변경 실패"),
            UiText.text("변경을 마치지 못했어요. 저장된 Mac과 현재 연결 상태를 확인한 뒤 다시 시도해 주세요."))
        changed()
        false
    }

    private fun rename(profile: RelayPairingProfile) {
        val input = EditText(activity).apply {
            setSingleLine(true)
            filters = arrayOf(InputFilter.LengthFilter(80))
            setText(profile.displayName)
            selectAll()
            contentDescription = UiText.text("Mac 이름")
        }
        val dialog = AlertDialog.Builder(activity).setTitle(UiText.text("Mac 이름 변경")).setView(input)
            .setNegativeButton(UiText.text("취소"), null).setPositiveButton(UiText.text("저장"), null).create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val name = input.text.toString().trim()
                if (!ProductMacConnectionPresentation.validName(name)) input.error = UiText.text("1~80자의 Mac 이름을 입력해 주세요.")
                else if (mutate { settings.renameMac(profile.pairingID, name) }) dialog.dismiss()
            }
        }
        dialog.show()
    }

    private fun remove(profile: RelayPairingProfile) {
        if (removals.contains(profile.pairingID)) return
        AlertDialog.Builder(activity).setTitle(UiText.format("{0} 연결 정보를 지울까요?", profile.displayName))
            .setMessage(UiText.text("선택한 Mac의 연결 정보만 지워요. 다른 Mac과 받은 파일은 그대로 남아요. 다시 쓰려면 해당 Mac에서 페어링해 주세요."))
            .setNegativeButton(UiText.text("취소"), null).setPositiveButton(UiText.text("지우기")) { _, _ ->
                removals.start(profile.pairingID) { result ->
                    if (isAttachedToWindow && !activity.isDestroyed) {
                        if (result.isFailure) ui.help(UiText.text("Mac 연결 변경 실패"),
                            UiText.text("연결 정보 정리를 완료하지 못했어요. 저장 상태를 확인한 뒤 다시 시도해 주세요."))
                        refresh()
                    }
                }
            }.show()
    }

    companion object {
        const val ADD_MAC_GUIDE = "새 Mac에서 {0}을 열고 이 휴대폰을 USB로 연결해 주세요. 휴대폰에서 USB 디버깅을 허용한 뒤 Mac 앱에서 휴대폰을 연결하면 이 목록에 새 Mac이 추가돼요. USB와 같은 Wi-Fi에서는 서버 설정 없이 쓸 수 있어요. 여기에서 이름을 바꾸거나 전환하고 함께 연결할 수 있어요. 다른 네트워크나 모바일 데이터로 연결하려면 해당 Mac에서 인터넷 연결을 따로 설정해 주세요."
    }
}
