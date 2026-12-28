package local.androidrelay.companion.guard

import local.androidrelay.companion.product.ProductRow
import local.androidrelay.companion.UiText
import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.View
import android.widget.*
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductScreens
import local.androidrelay.companion.product.ProductState
import local.androidrelay.companion.product.ProductTheme
import org.json.JSONObject
import java.util.concurrent.Executors


class GuardSettingsActivity : local.androidrelay.companion.LocalizedActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var theme: ProductTheme
    private lateinit var ui: ProductComponents
    private lateinit var status: ProductRow
    private lateinit var toggle: CompoundButton
    private lateinit var permissionRows: LinearLayout
    private lateinit var releaseButton: TextView
    private var permissionState: Triple<Boolean?, Boolean?, RestrictedSettingsState?>? = null
    private var rendering = false
    private var readPending = false
    private val refresh = object : Runnable {
        override fun run() { readState(); main.postDelayed(this, 1_000) }
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        val column = ui.column()
        toggle = ui.toggle(false, UiText.text("미러링 중 화면 보호")) { on ->
            if (!rendering) command("allowed", on.toString())
        }.apply { isEnabled = false }
        val protectionGroup = ui.panel()
        protectionGroup.addView(ui.row(UiText.text("미러링 중 화면 보호"), UiText.text("폰 화면을 검게 가리고 터치를 막아요"), toggle))
        releaseButton = ui.smallButton(UiText.text("보호 해제")) { command("localRelease") }.apply {
            contentDescription = UiText.text("화면 보호 해제")
            visibility = View.GONE
        }
        status = ui.row(UiText.text("현재 상태"), trailing = releaseButton, value = ProductState.UNKNOWN.label)
        protectionGroup.addView(status)
        column.addView(protectionGroup)
        column.addView(ui.sectionCaption(UiText.text("권한")))
        permissionRows = ui.panel()
        column.addView(permissionRows)
        column.addView(ui.sectionCaption(UiText.text("사용 방법")))
        column.addView(ui.panel().apply {
            addView(ui.row(UiText.text("보호 해제 연습"), UiText.text("원을 오른쪽 끝까지 밀어 보세요"), action = ::practice))
            addView(ui.row(UiText.text("화면 보호 안내"), UiText.text("언제 보호되고 해제되는지 알아보세요"), action = ::help))
            addView(ui.row(UiText.text("진단 정보 복사"), UiText.text("문제가 생겼을 때 상태를 확인할 수 있어요"), mark = ProductMark.NONE, action = ::copyDiagnostics))
        })
        setContentView(ProductScreens.frame(this, ui, UiText.text("화면 보호"), column))
        if (savedInstanceState == null) openAccessibilityIfAsked(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        openAccessibilityIfAsked(intent)
    }

    private fun openAccessibilityIfAsked(intent: Intent?) {
        val asked = intent?.getBooleanExtra(GuardAccessibilityRequest.EXTRA, false) == true
        intent?.removeExtra(GuardAccessibilityRequest.EXTRA)
        if (asked && needsAccessibilitySwitch()) accessibilitySettings()
    }

    private fun needsAccessibilitySwitch() = GuardAccessibilityRequest.opens(true,
        Settings.Secure.getInt(contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0),
        Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES))

    private fun accessibilitySettings() {
        val intent = Intent("android.settings.ACCESSIBILITY_DETAILS_SETTINGS")
            .putExtra(Intent.EXTRA_COMPONENT_NAME, ComponentName(this, GuardAccessibilityService::class.java))
        val target = if (intent.resolveActivity(packageManager) != null) intent else Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
        try { startActivity(local.androidrelay.companion.product.ProductAccess.apart(target)) } catch (_: Exception) {
            try { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
            catch (_: Exception) { ui.help(UiText.text("접근성 설정"), UiText.format("폰 설정의 접근성에서 {0} 화면 보호를 찾아 주세요.", local.androidrelay.companion.product.ProductName.app)) }
        }
    }

    private fun phonePermission() {
        val granted = checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED
        if (granted) openAppPermissionSettings() else {
            runCatching { requestPermissions(arrayOf(Manifest.permission.READ_PHONE_STATE), PHONE_PERMISSION_REQUEST) }
                .onFailure { showPhonePermissionResult(false) }
        }
    }

    private fun openAppPermissionSettings() {
        runCatching {
            startActivity(RestrictedSettingsGuide.appInfo(this))
        }.onFailure { ui.help(UiText.text("전화 권한"), UiText.format("폰 설정에서 {0}의 전화 권한을 바꿀 수 있어요.", local.androidrelay.companion.product.ProductName.app)) }
    }

    private fun openAppInfo() {
        runCatching {
            startActivity(RestrictedSettingsGuide.appInfo(this))
        }.onFailure { ui.help(UiText.text("앱 정보"), UiText.format("폰 설정 > 애플리케이션에서 {0} 앱을 찾아 주세요.", local.androidrelay.companion.product.ProductName.app)) }
    }

    private fun accessibilityGuide(state: RestrictedSettingsState) = ui.column().apply {
        setPadding(dp(18), dp(12), dp(14), dp(14))
        val service = createConfigurationContext(android.content.res.Configuration(resources.configuration).apply {
            setLocales(android.content.res.Resources.getSystem().configuration.locales)
        }).getString(local.androidrelay.companion.R.string.guard_accessibility_label)
        val steps = if (state == RestrictedSettingsState.ALLOWED) {
            listOf(UiText.format("‘접근성 열기’를 눌러 ‘{0}’ 항목을 켜 주세요.", service))
        } else RestrictedSettingsGuide.lines(UiText.text("접근성 열기"), service)
        val place = UiText.format("갤럭시에서는 ‘{0}’ 항목이 ‘설치된 앱’ 안에 있어요.", service)
        (steps + place).forEach { addView(ui.line(it), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) }) }
        val buttons = mutableListOf<View>(ui.mainButton(UiText.text("접근성 열기")) { accessibilitySettings() })
        if (state != RestrictedSettingsState.ALLOWED) {
            buttons.add(0, ui.ghostButton(UiText.text(RestrictedSettingsGuide.APP_INFO)) { openAppInfo() })
        }
        addView(ui.actionRow(*buttons.toTypedArray()), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
    }

    private fun help() {
        ui.help(UiText.text("화면 보호 안내"), UiText.text("미러링 중 폰 화면을 검게 가리고 터치를 막아요. 폰 화면의 원을 밀거나 Mac에서 끄면 해제되고, 연결이 끊기거나 전화가 오거나 전원 버튼을 눌러도 풀려요."))
    }

    private fun copyDiagnostics() {
        worker.execute {
            val log = try { GuardClient.diagnostics(this) } catch (_: Exception) {
                main.post { if (!isDestroyed) ui.toast(UiText.text("화면 보호 정보를 읽지 못했어요.")) }
                return@execute
            }
            main.post {
                if (!isDestroyed) {
                    getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(UiText.text("화면 보호 진단"), log))
                    ui.toast(UiText.text("진단 정보를 복사했어요."))
                }
            }
        }
    }
    override fun onResume() { super.onResume(); main.removeCallbacks(refresh); main.post(refresh) }
    override fun onPause() { main.removeCallbacks(refresh); super.onPause() }
    override fun onDestroy() { main.removeCallbacksAndMessages(null); worker.shutdownNow(); super.onDestroy() }
    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == PHONE_PERMISSION_REQUEST) {
            val granted = results.firstOrNull() == PackageManager.PERMISSION_GRANTED
            val stopsAsking = !granted && results.isNotEmpty() && !shouldShowRequestPermissionRationale(Manifest.permission.READ_PHONE_STATE)
            if (stopsAsking) {
                Toast.makeText(this, UiText.text("권한 요청 창이 다시 뜨지 않아요. 설정의 권한에서 전화를 허용해 주세요."), Toast.LENGTH_LONG).show()
                openAppPermissionSettings()
            } else showPhonePermissionResult(granted)
            readState()
        }
    }
    private fun command(method: String, arg: String? = null) {
        worker.execute {
            val state = try { GuardClient.call(this, method, arg) } catch (_: Exception) { null }
            main.post { if (!isDestroyed) render(state) }
        }
    }
    private fun readState() {
        if (readPending || isDestroyed) return
        readPending = true
        worker.execute {
            val state = try { GuardClient.call(this, "status") } catch (_: Exception) { null }
            main.post { readPending = false; if (!isDestroyed) render(state) }
        }
    }
    private fun render(value: JSONObject?) {
        rendering = true; toggle.isChecked = value?.optBoolean("allowed") == true; rendering = false
        toggle.isEnabled = value != null
        val phonePermissionGranted = checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED
        val ready = value?.optBoolean("sdkReady") == true &&
            value.optBoolean("accessibilityReady") && phonePermissionGranted && value.optBoolean("allowed")
        val active = value?.optString("phase") == "active"
        val preparing = value?.optString("phase") in setOf("preparing", "verifying")
        val accessibility = when {
            value == null -> null
            value.optBoolean("accessibilityReady") -> true
            needsAccessibilitySwitch() -> false
            else -> null
        }
        val supported = value == null || value.optBoolean("sdkReady")
        val needsAccessibility = supported && accessibility == false
        val restriction = if (needsAccessibility) RestrictedSettingsState.read(this) else null
        val phase = when {
            active -> UiText.text("보호 중")
            preparing -> UiText.text("보호 준비 중")
            ready -> UiText.text("준비됨")
            else -> null
        }
        val word = when {
            value == null -> ProductState.UNKNOWN
            !value.optBoolean("allowed") -> ProductState.OFF
            !value.optBoolean("sdkReady") || accessibility == null && phonePermissionGranted -> ProductState.UNKNOWN
            else -> ProductState.REQUIRED
        }
        status.showValue(phase ?: word.label, if (phase != null) theme.link else if (word == ProductState.REQUIRED) theme.warning else theme.secondary)
        val detail = when {
            value == null -> UiText.text("상태를 확인하지 못했어요. 잠시 뒤 다시 확인해요.")
            !value.optBoolean("allowed") -> ""
            !value.optBoolean("sdkReady") -> UiText.text("이 Android 버전에서는 화면 보호를 지원하지 않아 폰 화면이 그대로 보여요.")
            needsAccessibility -> if (restriction == RestrictedSettingsState.RESTRICTED)
                UiText.text("Android가 이 앱의 접근성 설정을 막고 있어요. 아래 순서대로 풀어 주세요.")
            else UiText.text("아래 순서대로 접근성을 켜 주세요.")
            !phonePermissionGranted -> UiText.text("전화가 올 때 화면 보호를 해제하려면 통화 상태 권한을 허용해 주세요.")
            else -> ""
        }
        status.showDetail(detail, if (needsAccessibility || detail.isNotEmpty() && value != null) theme.warning else theme.secondary)
        releaseButton.visibility = if (active || preparing) View.VISIBLE else View.GONE
        val nextPermissions = Triple(accessibility, phonePermissionGranted.takeIf { supported }, restriction)
        if (permissionState != nextPermissions) {
            permissionState = nextPermissions
            permissionRows.removeAllViews()
            if (supported) permissionRows.addView(ui.stateRow(UiText.text("통화 상태"),
                ProductState.permission(phonePermissionGranted), if (phonePermissionGranted) null
                else ui.smallButton(UiText.text("허용"), ::phonePermission).apply { contentDescription = UiText.format("{0} 허용", UiText.text("통화 상태")) },
                UiText.text("전화가 오면 화면 보호를 해제해요"), if (phonePermissionGranted) ::phonePermission else null))
            permissionRows.addView(ui.stateRow(UiText.text("접근성"),
                ProductState.permission(nextPermissions.first), detail = UiText.text("터치를 막고 해제 동작을 인식해요"),
                action = if (restriction == null) ::accessibilitySettings else null))
            if (restriction != null) permissionRows.addView(accessibilityGuide(restriction))
        }
    }
    private fun showPhonePermissionResult(granted: Boolean) {
        ui.toast(if (granted) UiText.text("통화 상태를 확인할 수 있어요.") else UiText.text("권한을 허용하지 않아 화면 보호를 시작할 수 없어요."))
    }
    private fun practice() {
        ui.sheet(UiText.text("보호 해제 연습"), content = GuardPracticeView(this))
    }
    private fun dp(value: Int) = theme.dp(value)
    companion object { private const val PHONE_PERMISSION_REQUEST = 628 }
}
