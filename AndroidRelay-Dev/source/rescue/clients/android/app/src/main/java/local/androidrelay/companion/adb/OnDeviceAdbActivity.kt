package local.androidrelay.companion.adb

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputFilter
import android.text.InputType
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductTheme

class OnDeviceAdbActivity : LocalizedActivity() {
    private lateinit var status: TextView
    private lateinit var detail: TextView
    private lateinit var ui: ProductComponents
    private lateinit var progress: LinearLayout
    private lateinit var stepRows: List<Pair<android.view.View, TextView>>
    private lateinit var actions: LinearLayout
    private lateinit var cancelRow: android.view.View
    private lateinit var cancelDivider: android.view.View
    private lateinit var primary: TextView
    private lateinit var notificationOnly: TextView
    private lateinit var pip: TextView
    private lateinit var restoreToggle: android.widget.CompoundButton
    private lateinit var restoreLine: TextView
    private var restoreUpdating = false
    private val restoreWorker = java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "adb-restore-consent").apply { isDaemon = true } }
    private var wantsFloating = true
    private var guideMode = AdbPairingGuideActivity.MODE_SPLIT
    private val changed: () -> Unit = { runOnUiThread { refresh() }; Unit }
    private fun text(value: String) = UiText.text(value)
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        title = text("ADB 페어링")
        OnDeviceAdb.initialize(this)
        val theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        val content = ui.column(screen = true).apply {
            setPadding(theme.dp(theme.gutter), theme.dp(24), theme.dp(theme.gutter), theme.dp(24))
        }
        content.addView(ui.action(text("이전 화면으로")) { finish() }.apply { gravity = android.view.Gravity.START or android.view.Gravity.CENTER_VERTICAL },
            LinearLayout.LayoutParams(-2, -2).apply { bottomMargin = theme.dp(8) })
        progress = ui.column()
        content.addView(progress)
        status = ui.heading("")
        content.addView(status)
        detail = ui.caption("").apply { setPadding(0, theme.dp(6), 0, theme.dp(4)) }
        content.addView(detail)
        stepRows = listOf("개발자 옵션 켜기", "무선 디버깅 켜기", "6자리 코드로 페어링", "공통 ADB 연결 확인")
            .map { ui.valueRow(text(it)) }
        content.addView(ui.group(text("진행 상황"), *stepRows.map { it.first }.toTypedArray()))
        primary = ui.action("") { guideMode = AdbPairingGuideActivity.MODE_SPLIT; nextStep(true) }
        pip = ui.action(text("PiP 안내창으로 열기")) { guideMode = AdbPairingGuideActivity.MODE_PIP; nextStep(true) }
        notificationOnly = ui.action(text("알림으로 설정하기")) { nextStep(false) }
        actions = ui.column().apply {
            addView(primary)
            addView(pip, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            addView(notificationOnly, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        }
        content.addView(actions, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(20) })
        cancelRow = ui.settingsRow("power", text("설정 취소"), text("진행 중인 페어링을 멈추고 나가요"), action = {
            OnDeviceAdb.cancel(); stopService(Intent(this, AdbPairingService::class.java)); finish()
        }, danger = true)
        cancelDivider = ui.groupDivider()
        restoreToggle = ui.toggle(false, text(WirelessAdbRestorePresentation.TITLE)) { value ->
            if (!restoreUpdating) setRestoreConsent(value)
        }
        restoreLine = ui.caption("").apply { setPadding(0, theme.dp(6), 0, 0) }
        content.addView(ui.settingsGroup().apply {
            addView(ui.settingsRow("refresh", text(WirelessAdbRestorePresentation.TITLE),
                text(WirelessAdbRestorePresentation.EXPLANATION), restoreToggle))
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(20) })
        content.addView(restoreLine)
        content.addView(ui.settingsGroup().apply {
            addView(ui.settingsRow("help", text("연결이 안 되나요?"), "", action = { troubleshooting() }))
            addView(cancelDivider)
            addView(cancelRow)
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        setContentView(ScrollView(this).apply {
            isFillViewport = true
            clipToPadding = false
            setBackgroundColor(theme.background)
            addView(content)
            ProductInsets.apply(this@OnDeviceAdbActivity, this)
        })
        refresh()
    }
    override fun onStart() { super.onStart(); ProductSignals.addListener(changed); refresh(); readRestoreConsent() }
    override fun onDestroy() { restoreWorker.shutdown(); super.onDestroy() }
    override fun onStop() { ProductSignals.removeListener(changed); super.onStop() }
    override fun onResume() {
        super.onResume(); refresh()
        if (intent.getBooleanExtra("next", false)) {
            intent.removeExtra("next"); nextStep(true)
        }
    }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent) }
    private fun refresh() {
        if (!::status.isInitialized) return
        val input = adbSetupState(this)
        val view = AdbSetupGuide.view(input)
        status.text = text(view.title); detail.text = text(view.detail)
        progress.removeAllViews()
        progress.addView(ui.stepProgress(view.number.coerceIn(1, 4), 4, UiText.format("{0}/4 단계", view.number.coerceIn(1, 4))))
        val done = listOf(input.developer, input.wireless, AdbSetupGuide.pairingHeld(input) && view.number != 3,
            input.configured && input.active)
        val finished = view.step == AdbSetupGuide.Step.DONE
        stepRows.forEachIndexed { index, row ->
            row.second.text = when {
                done[index] -> text("완료")
                finished -> text("꺼짐")
                view.number == index + 1 -> text("지금 할 일")
                else -> text("대기")
            }
            row.second.setTextColor(if (done[index]) ui.theme.success else if (view.number == index + 1) ui.theme.accent else ui.theme.secondary)
        }
        primary.isEnabled = view.step != AdbSetupGuide.Step.WORKING
        primary.alpha = if (primary.isEnabled) 1f else .42f
        primary.text = text(view.action)
        notificationOnly.visibility = if (view.step in listOf(AdbSetupGuide.Step.DONE, AdbSetupGuide.Step.RECOVER, AdbSetupGuide.Step.UNSUPPORTED, AdbSetupGuide.Step.WORKING)) android.view.View.GONE else android.view.View.VISIBLE
        pip.visibility = notificationOnly.visibility
        val cancellable = !finished && (view.step == AdbSetupGuide.Step.WORKING || AdbPairingService.running)
        cancelRow.visibility = if (cancellable) android.view.View.VISIBLE else android.view.View.GONE
        cancelDivider.visibility = cancelRow.visibility
    }
    private fun readRestoreConsent() {
        val pairing = local.androidrelay.companion.relay.RelayConfigurationStore.primaryPairingID(this)
            ?: return showRestore(null, null, enabled = false)
        restoreWorker.execute {
            val result = runCatching { WirelessAdbBootSettings.automaticRestoreConsent(applicationContext, pairing) }
            runOnUiThread { applyRestoreResult(pairing, result) }
        }
    }
    private fun setRestoreConsent(allowed: Boolean) {
        val pairing = local.androidrelay.companion.relay.RelayConfigurationStore.primaryPairingID(this)
            ?: return showRestore(null, null, enabled = false)
        restoreToggle.isEnabled = false
        restoreWorker.execute {
            val result = runCatching { WirelessAdbBootSettings.setAutomaticRestoreConsent(applicationContext, pairing, allowed) }
            runOnUiThread {
                applyRestoreResult(pairing, result)
                if (result.isFailure) readRestoreConsent()
            }
        }
    }
    private fun applyRestoreResult(pairing: String, result: Result<Map<String, Any?>>) {
        if (isFinishing || isDestroyed) return
        val primary = local.androidrelay.companion.relay.RelayConfigurationStore.primaryPairingID(this)
        if (!WirelessAdbRestorePresentation.current(pairing, primary)) { readRestoreConsent(); return }
        result.fold(
            onSuccess = { state -> showRestore(state, null, enabled = true) },
            onFailure = { error -> showRestore(null, WirelessAdbRestorePresentation.failure(error), enabled = true) },
        )
    }
    private fun showRestore(state: Map<String, Any?>?, failure: String?, enabled: Boolean) {
        if (!::restoreToggle.isInitialized) return
        WirelessAdbRestorePresentation.allowed(state)?.let { saved ->
            restoreUpdating = true; restoreToggle.isChecked = saved; restoreUpdating = false
        }
        restoreToggle.isEnabled = enabled && failure != "pairing_missing"
        restoreToggle.alpha = if (restoreToggle.isEnabled) 1f else .42f
        restoreLine.text = text(WirelessAdbRestorePresentation.line(state, failure))
    }
    private fun nextStep(floating: Boolean) {
        when (AdbSetupGuide.view(adbSetupState(this)).step) {
            AdbSetupGuide.Step.DONE, AdbSetupGuide.Step.UNSUPPORTED -> finish()
            AdbSetupGuide.Step.RECOVER -> OnDeviceAdb.recover(this, explicit = true)
            AdbSetupGuide.Step.WORKING -> Unit
            else -> prepareSettings(floating)
        }
    }
    private fun prepareSettings(floating: Boolean) {
        wantsFloating = floating
        if (Build.VERSION.SDK_INT < 31) { showMessage("휴대폰 자체 ADB는 Android 12 이상에서 지원해요"); return }
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7481); return
        }
        if (floating) {
            startActivity(Intent(this, AdbPairingGuideActivity::class.java).putExtra(AdbPairingGuideActivity.MODE, guideMode))
            return
        }
        val input = adbSetupState(this)
        startForegroundService(Intent(this, AdbPairingService::class.java))
        val settings = AdbSetupNavigation.intent(this, input).apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        try { startActivity(settings) }
        catch (_: Exception) { startActivity(settings.setPackage(null)) }
        showMessage(if (!input.developer) "소프트웨어 정보에서 빌드번호를 7번 눌러 주세요" else "무선 디버깅 → 페어링 코드로 기기 페어링")
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grants)
        if (requestCode == 7481 && grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) prepareSettings(wantsFloating)
    }
    private fun troubleshooting() {
        lateinit var dialog: android.app.Dialog
        val list = ui.column().apply {
            AdbManualEntry.Help.values().forEach { choice ->
                addView(ui.choiceRow(text(choice.label)) {
                    dialog.dismiss()
                    when (choice) {
                        AdbManualEntry.Help.MANUAL_PAIR -> manualPair()
                        AdbManualEntry.Help.CONNECTION_PORT -> manualConnection()
                        AdbManualEntry.Help.REOPEN_WIRELESS -> prepareSettings(true)
                        AdbManualEntry.Help.NOTIFICATION_SETTINGS -> startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
                    }
                })
            }
        }
        dialog = ui.dialog(text("연결 도움말"), list)
    }
    private fun field(hintText: String, digits: Int) = ui.field(text(hintText)).apply {
        inputType = InputType.TYPE_CLASS_NUMBER
        filters = arrayOf(InputFilter.LengthFilter(digits)); importantForAutofill = android.view.View.IMPORTANT_FOR_AUTOFILL_NO
    }
    private fun form(vararg fields: EditText, error: TextView) = ui.column().apply {
        fields.forEachIndexed { index, field ->
            addView(field, LinearLayout.LayoutParams(-1, -2).apply { if (index > 0) topMargin = ui.theme.dp(8) })
        }
        addView(error, LinearLayout.LayoutParams(-1, -2).apply { topMargin = ui.theme.dp(8) })
    }
    private fun showError(error: TextView, field: EditText, message: String) {
        error.text = text(message); error.visibility = android.view.View.VISIBLE
        field.requestFocus()
    }
    private fun manualPair() {
        val code = field("6자리 페어링 코드", 6)
        val pair = field("페어링 포트", 5)
        val connect = field("연결 포트, 자동이면 비움", 5)
        val error = ui.fieldError()
        val dialog = ui.dialog(text("페어링"), form(code, pair, connect, error = error), input = true, actions = listOf(
            ProductDialogAction(text("취소")),
            ProductDialogAction(text("연결"), ProductDialogAction.Role.PRIMARY, keepOpen = true) { shown ->
                val entry = AdbManualEntry.pairing(code.text.toString(), pair.text.toString(), connect.text.toString())
                    ?: return@ProductDialogAction showError(error, code, "코드와 포트를 확인해 주세요")
                if (OnDeviceAdb.pair(this, entry.code, entry.pairPort, entry.connectPort) { success ->
                        if (success) stopService(Intent(this, AdbPairingService::class.java))
                    }) {
                    code.text.clear(); shown.dismiss()
                } else {
                    showError(error, code, AdbManualEntry.BUSY)
                }
            },
        ))
        dialog.setOnDismissListener { code.text.clear() }
        code.requestFocus()
    }
    private fun manualConnection() {
        val port = field("무선 디버깅의 연결 포트", 5)
        val error = ui.fieldError()
        ui.dialog(text("연결 포트"), form(port, error = error), input = true, actions = listOf(
            ProductDialogAction(text("취소")),
            ProductDialogAction(text("연결"), ProductDialogAction.Role.PRIMARY, keepOpen = true) { shown ->
                val number = AdbManualEntry.port(port.text.toString())
                    ?: return@ProductDialogAction showError(error, port, "포트를 확인해 주세요")
                OnDeviceAdb.recover(this, explicit = true, port = number); shown.dismiss()
            },
        ))
        port.requestFocus()
    }
    private fun showMessage(value: String) { android.widget.Toast.makeText(this, text(value), android.widget.Toast.LENGTH_LONG).show() }
}

internal object AdbManualEntry {
    enum class Help(val label: String) {
        MANUAL_PAIR("코드, 페어링 포트 직접 입력"),
        CONNECTION_PORT("연결 포트 입력"),
        REOPEN_WIRELESS("무선 디버깅 다시 열기"),
        NOTIFICATION_SETTINGS("알림 설정 열기"),
    }

    data class Pairing(val code: String, val pairPort: Int, val connectPort: Int)

    const val BUSY = "이전 ADB 연결 작업이 아직 끝나지 않았어요. 끝난 뒤 다시 눌러 주세요."

    fun pairing(code: String, pairPort: String, connectPort: String): Pairing? {
        val value = code.trim()
        val pair = pairPort.toIntOrNull()
        val connect = connectPort.takeIf { it.isNotBlank() }?.toIntOrNull() ?: 0
        if (!value.matches(Regex("[0-9]{6}")) || pair == null || pair !in 1..65535 || connect !in 0..65535) return null
        return Pairing(value, pair, connect)
    }

    fun port(value: String): Int? = value.toIntOrNull()?.takeIf { it in 1..65535 }
}
