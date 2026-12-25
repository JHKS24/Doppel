package local.androidrelay.companion.adb

import local.androidrelay.companion.product.ProductRow
import local.androidrelay.companion.product.ProductMark
import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.widget.TextView
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductFlow
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductTheme

class OnDeviceAdbActivity : LocalizedActivity() {
    private lateinit var ui: ProductComponents
    private lateinit var flow: ProductFlow
    private lateinit var stepRows: List<ProductRow>
    private lateinit var ways: android.view.View
    private lateinit var cancelRow: android.view.View
    private lateinit var primary: TextView
    private lateinit var restoreToggle: android.widget.CompoundButton
    private lateinit var restoreLine: TextView
    private var restoreUpdating = false
    private val restoreWorker = java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "adb-restore-consent").apply { isDaemon = true } }
    private var guideMode = AdbPairingGuideActivity.MODE_SPLIT
    private val changed: () -> Unit = { runOnUiThread { refresh() }; Unit }
    private fun text(value: String) = UiText.text(value)
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        title = text("ADB 페어링")
        OnDeviceAdb.initialize(this)
        val theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        flow = ProductFlow(this, ui, text("ADB 페어링")) { finish() }
        flow.picture.wireless = true
        stepRows = listOf("개발자 옵션 켜기", "무선 디버깅 켜기", "6자리 코드로 페어링", "연결 확인")
            .map { ui.valueRow(text(it)) }
        primary = ui.mainButton("") { guideMode = AdbPairingGuideActivity.MODE_SPLIT; nextStep(true) }
        flow.buttons(primary)
        ways = ui.panel(
            ui.row(text("작은 창으로 안내 열기"), action = { guideMode = AdbPairingGuideActivity.MODE_PIP; nextStep(true) }),
            ui.row(text("알림에서 코드 입력하기"), action = { nextStep(false) }),
        )
        cancelRow = ui.row(text("설정 취소"), text("진행 중인 페어링을 멈추고 나가요"), mark = ProductMark.NONE, action = {
            OnDeviceAdb.cancel(); stopService(Intent(this, AdbPairingService::class.java)); finish()
        })
        restoreToggle = ui.toggle(false, text(WirelessAdbRestorePresentation.TITLE)) { value ->
            if (!restoreUpdating) updateRestoreConsent(value)
        }
        restoreLine = ui.note("")
        flow.body.apply {
            addView(ui.space(30))
            addView(ways)
            addView(ui.space(14))
            addView(ui.panel(ui.row(text("연결이 안 되나요?"), action = { AdbManualSheets(this@OnDeviceAdbActivity, ui).help { prepareSettings(true) } }), cancelRow))
            addView(ui.sectionCaption(text("진행 상황")))
            addView(ui.panel(*stepRows.toTypedArray()))
            addView(ui.space(14))
            addView(ui.panel(ui.row(text(WirelessAdbRestorePresentation.TITLE), text(WirelessAdbRestorePresentation.EXPLANATION), restoreToggle)))
            addView(restoreLine)
        }
        setContentView(flow)
        ProductInsets.apply(this, flow)
        refresh()
    }
    override fun onStart() { super.onStart(); ProductSignals.addListener(changed); refresh(); updateRestoreConsent() }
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
        if (!::cancelRow.isInitialized) return
        val input = adbSetupState(this)
        val view = AdbSetupGuide.view(input)
        flow.show(view.number.coerceIn(1, 4), AdbSetupGuide.STEP_COUNT, text(view.title), text(view.detail))
        flow.picture.connected = view.number > 2
        val done = listOf(input.developer, input.wireless, AdbSetupGuide.pairingHeld(input) && view.number != 3,
            input.configured && input.active)
        val finished = view.step == AdbSetupGuide.Step.DONE
        stepRows.forEachIndexed { index, row ->
            row.showValue(when {
                done[index] -> text("완료")
                finished -> text("꺼짐")
                view.number == index + 1 -> text("지금 할 일")
                else -> text("대기")
            }, if (view.number == index + 1 && !done[index]) ui.theme.link else ui.theme.secondary)
        }
        primary.isEnabled = view.step != AdbSetupGuide.Step.WORKING
        primary.text = text(view.action)
        ways.visibility = if (view.step in listOf(AdbSetupGuide.Step.DONE, AdbSetupGuide.Step.RECOVER, AdbSetupGuide.Step.UNSUPPORTED, AdbSetupGuide.Step.WORKING)) android.view.View.GONE else android.view.View.VISIBLE
        val cancellable = !finished && (view.step == AdbSetupGuide.Step.WORKING || AdbPairingService.running)
        cancelRow.visibility = if (cancellable) android.view.View.VISIBLE else android.view.View.GONE
    }
    private fun updateRestoreConsent(allowed: Boolean? = null) {
        val pairing = local.androidrelay.companion.relay.RelayConfigurationStore.primaryPairingID(this)
            ?: return showRestore(null, null, enabled = false)
        if (allowed != null) restoreToggle.isEnabled = false
        restoreWorker.execute {
            val saved = allowed?.let { runCatching { WirelessAdbBootSettings.setAutomaticRestoreConsent(applicationContext, pairing, it) } }
            val current = if (saved?.isSuccess == true) saved else runCatching {
                WirelessAdbBootSettings.automaticRestoreConsent(applicationContext, pairing)
            }
            val error = saved?.exceptionOrNull() ?: current.exceptionOrNull()
            runOnUiThread { applyRestoreResult(pairing, current.getOrNull() ?: allowed?.let { mapOf("allowed" to !it) }, error) }
        }
    }
    private fun applyRestoreResult(pairing: String, state: Map<String, Any?>?, error: Throwable?) {
        if (isFinishing || isDestroyed) return
        val primary = local.androidrelay.companion.relay.RelayConfigurationStore.primaryPairingID(this)
        if (!WirelessAdbRestorePresentation.current(pairing, primary)) { updateRestoreConsent(); return }
        showRestore(state, error?.let(WirelessAdbRestorePresentation::failure), enabled = true)
    }
    private fun showRestore(state: Map<String, Any?>?, failure: String?, enabled: Boolean) {
        if (!::restoreToggle.isInitialized) return
        WirelessAdbRestorePresentation.allowed(state)?.let { saved ->
            restoreUpdating = true; restoreToggle.isChecked = saved; restoreUpdating = false
        }
        restoreToggle.isEnabled = enabled && failure != "pairing_missing"
        val line = WirelessAdbRestorePresentation.line(state, failure)
        restoreLine.text = text(line)
        restoreLine.visibility = if (line.isEmpty()) android.view.View.GONE else android.view.View.VISIBLE
    }
    private fun nextStep(floating: Boolean) {
        when (AdbSetupGuide.view(adbSetupState(this)).step) {
            AdbSetupGuide.Step.DONE, AdbSetupGuide.Step.UNSUPPORTED -> finish()
            AdbSetupGuide.Step.RECOVER -> if (ProductSettings(this).connected) OnDeviceAdb.recover(this, explicit = true)
                else showMessage("Mac 연결을 켜 주세요")
            AdbSetupGuide.Step.WORKING -> Unit
            else -> prepareSettings(floating)
        }
    }
    private fun prepareSettings(floating: Boolean) {
        if (Build.VERSION.SDK_INT < 31) { showMessage("폰 자체 ADB는 Android 12 이상에서 지원해요"); return }
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), when {
                !floating -> ASK_NOTICE
                guideMode == AdbPairingGuideActivity.MODE_PIP -> ASK_PIP
                else -> ASK_SPLIT
            }); return
        }
        if (floating) {
            startActivity(Intent(this, AdbPairingGuideActivity::class.java).putExtra(AdbPairingGuideActivity.MODE, guideMode))
            return
        }
        val input = adbSetupState(this)
        startForegroundService(Intent(this, AdbPairingService::class.java))
        val settings = AdbSetupNavigation.intent(this, input).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        try { startActivity(settings) }
        catch (_: Exception) { startActivity(settings.setPackage(null)) }
        showMessage(if (!input.developer) "소프트웨어 정보에서 빌드번호를 7번 눌러 주세요" else "무선 디버깅 > 페어링 코드로 기기 페어링")
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grants)
        if (requestCode !in ASK_NOTICE..ASK_SPLIT) return
        if (requestCode != ASK_NOTICE) guideMode = if (requestCode == ASK_PIP) AdbPairingGuideActivity.MODE_PIP else AdbPairingGuideActivity.MODE_SPLIT
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) prepareSettings(requestCode != ASK_NOTICE)
        else {
            showMessage("알림을 표시하지 못했어요. 권한 설정에서 연결 알림을 허용해 주세요.")
            if (!shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS))
                startActivity(Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName))
        }
    }
    private fun showMessage(value: String) { android.widget.Toast.makeText(this, text(value), android.widget.Toast.LENGTH_LONG).show() }
    private companion object { const val ASK_NOTICE = 7481; const val ASK_PIP = 7482; const val ASK_SPLIT = 7483 }
}
