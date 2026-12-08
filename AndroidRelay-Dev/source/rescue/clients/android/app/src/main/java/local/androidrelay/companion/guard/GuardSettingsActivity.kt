package local.androidrelay.companion.guard

import local.androidrelay.companion.UiText

import android.Manifest
import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.widget.*
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductTheme
import org.json.JSONObject
import java.util.concurrent.Executors

class GuardSettingsActivity : local.androidrelay.companion.LocalizedActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var theme: ProductTheme
    private lateinit var ui: ProductComponents
    private lateinit var stateLabel: TextView
    private lateinit var stateDetail: TextView
    private lateinit var toggle: CompoundButton
    private lateinit var permissionRows: LinearLayout
    private lateinit var releaseButton: TextView
    private var phoneToggle: CompoundButton? = null
    private var permissionState: Triple<Boolean, Boolean, RestrictedSettingsState?>? = null
    private var rendering = false
    private var readPending = false
    private val refresh = object : Runnable {
        override fun run() { readState(); main.postDelayed(this, 1_000) }
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        val root = ui.column(screen = true)
        root.addView(header())
        val column = ui.column().apply {
            setPadding(dp(theme.gutter), dp(12), dp(theme.gutter), dp(24))
        }
        toggle = ui.toggle(false, UiText.text("미러링 중 화면 보호")) { on ->
            if (!rendering) command("allowed", on.toString())
        }.apply { isEnabled = false }
        val protectionGroup = settingsGroup()
        protectionGroup.addView(ui.settingsRow("screen", UiText.text("미러링 중 화면 보호"), UiText.text("폰 화면을 검게 가리고 터치를 막아요"), toggle))
        protectionGroup.addView(groupDivider())
        stateLabel = ui.body(UiText.text("상태 확인 중"), theme.secondary)
        stateDetail = ui.caption("").apply { visibility = View.GONE }
        releaseButton = ui.action(UiText.text("보호 해제")) { command("localRelease") }.apply {
            setTextColor(theme.label)
            textSize = 13f
            typeface = Typeface.create("sans-serif", Typeface.NORMAL)
            minimumHeight = dp(ProductTheme.MIN_TARGET_DP)
            setPadding(dp(12), dp(8), dp(12), dp(8))
            background = theme.ripple(theme.withAlpha(theme.label, if (theme.dark) 16 else 10), 8, stroke = null)
            contentDescription = UiText.text("화면 보호 해제")
            visibility = View.GONE
        }
        protectionGroup.addView(LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48)
            addView(stateLabel, LinearLayout.LayoutParams(0, -2, 1f))
            addView(releaseButton, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(12) })
        }, LinearLayout.LayoutParams(-1, -2))
        protectionGroup.addView(stateDetail, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(10) })
        column.addView(protectionGroup)
        column.addView(sectionTitle(UiText.text("권한")))
        permissionRows = settingsGroup()
        column.addView(permissionRows)
        column.addView(sectionTitle(UiText.text("사용 방법")))
        column.addView(settingsGroup().apply {
            addView(ui.settingsRow("swipeUp", UiText.text("보호 해제 연습"), UiText.text("원을 오른쪽 끝으로 옮겨 보세요"), action = ::practice))
            addView(groupDivider())
            addView(ui.settingsRow("help", UiText.text("화면 보호 안내"), UiText.text("언제 보호되고 해제되는지 알아보세요"), action = ::help))
            addView(groupDivider())
            addView(ui.settingsRow("copy", UiText.text("진단 정보 복사"), UiText.text("문제가 생겼을 때 상태를 확인할 수 있어요"), action = ::copyDiagnostics))
        })
        root.addView(ScrollView(this).apply {
            isFillViewport = true
            isVerticalScrollBarEnabled = false
            addView(column)
        }, LinearLayout.LayoutParams(-1, 0, 1f))
        setContentView(root)
        ProductInsets.apply(this, root)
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
        if (GuardAccessibilityRequest.opens(asked,
                Settings.Secure.getInt(contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, 0),
                Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES))) {
            accessibilitySettings()
        }
    }

    private fun header() = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(theme.gutter), 0, dp(theme.gutter), 0)
        addView(ui.chevron(back = true, color = theme.label).apply {
            contentDescription = UiText.text("뒤로")
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
            isClickable = true
            isFocusable = true
            background = theme.ripple(theme.glass, 24, stroke = null)
            setOnClickListener { finish() }
        }, LinearLayout.LayoutParams(dp(48), dp(48)))
        addView(ui.header(UiText.text("화면 보호")).apply { setPadding(dp(12), dp(16), 0, dp(12)) },
            LinearLayout.LayoutParams(0, -2, 1f))
    }

    private fun settingsGroup() = ui.column().apply {
        setPadding(dp(12), dp(2), dp(12), dp(2))
        background = GradientDrawable().apply {
            setColor(theme.glass)
            cornerRadius = dp(14).toFloat()
            setStroke(1, groupLineColor())
        }
        clipToOutline = true
    }

    private fun groupDivider() = View(this).apply {
        setBackgroundColor(groupLineColor())
        layoutParams = LinearLayout.LayoutParams(-1, 1)
    }

    private fun groupLineColor() = theme.withAlpha(if (theme.dark) Color.WHITE else Color.BLACK, 22)

    private fun sectionTitle(title: String) = ui.caption(title).apply {
        setPadding(dp(8), 0, 0, 0)
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply {
            topMargin = dp(20)
            bottomMargin = dp(8)
        }
    }

    private fun accessibilitySettings() {
        val intent = Intent("android.settings.ACCESSIBILITY_DETAILS_SETTINGS")
            .putExtra(Intent.EXTRA_COMPONENT_NAME, ComponentName(this, GuardAccessibilityService::class.java))
        val target = if (intent.resolveActivity(packageManager) != null) intent else Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
        try { startActivity(target) } catch (_: Exception) {
            try { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
            catch (_: Exception) { ui.help(UiText.text("접근성 설정"), UiText.format("휴대폰 설정의 접근성에서 {0} 화면 보호를 찾아 주세요.", local.androidrelay.companion.product.ProductName.app)) }
        }
    }

    private fun phonePermission() {
        val granted = checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED
        rendering = true
        phoneToggle?.isChecked = granted
        rendering = false
        if (granted) openAppPermissionSettings() else {
            runCatching { requestPermissions(arrayOf(Manifest.permission.READ_PHONE_STATE), PHONE_PERMISSION_REQUEST) }
                .onFailure { showPhonePermissionResult(false) }
        }
    }

    private fun openAppPermissionSettings() {
        runCatching {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
        }.onFailure { ui.help(UiText.text("전화 권한"), UiText.format("휴대폰 설정에서 {0}의 전화 권한을 변경할 수 있어요.", local.androidrelay.companion.product.ProductName.app)) }
    }

    private fun openAppInfo() {
        runCatching {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
        }.onFailure { ui.help(UiText.text("앱 정보"), UiText.format("휴대폰 설정 > 애플리케이션에서 {0} 앱을 찾아 주세요.", local.androidrelay.companion.product.ProductName.app)) }
    }

    private fun accessibilityGuide(state: RestrictedSettingsState) = ui.column().apply {
        setPadding(dp(4), 0, dp(4), dp(12))
        val service = getString(local.androidrelay.companion.R.string.guard_accessibility_label)
        val steps = if (state == RestrictedSettingsState.ALLOWED) {
            listOf(UiText.format("‘접근성 열기’를 눌러 ‘{0}’를 켜요.", service))
        } else listOf(
            UiText.format("1. ‘접근성 열기’를 눌러 ‘{0}’를 켜요.", service),
            UiText.text("2. ‘제한된 설정’ 창이 뜨면 닫고 ‘앱 정보 열기’를 눌러요. 오른쪽 위 ⋮ 메뉴에서 ‘제한된 설정 허용’을 누르고 본인 확인을 해요."),
            UiText.text("3. 다시 ‘접근성 열기’를 눌러 켜요."),
        )
        steps.forEach { addView(ui.caption(it), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) }) }
        val buttons = mutableListOf<View>(ui.action(UiText.text("접근성 열기")) { accessibilitySettings() })
        if (state != RestrictedSettingsState.ALLOWED) {
            buttons += ui.action(UiText.text("앱 정보 열기"), local.androidrelay.companion.product.ProductDialogAction.Role.SECONDARY) { openAppInfo() }
        }
        addView(ui.actionRow(*buttons.toTypedArray()), LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
    }

    private fun help() {
        ui.help(UiText.text("화면 보호 안내"), UiText.text("미러링 중 폰 화면을 검게 가리고 터치를 막아요. 폰 화면의 원을 밀거나 Mac에서 끄면 해제되고, 연결이 끊기거나 전화가 오거나 전원 버튼을 눌러도 풀려요."))
    }

    private fun copyDiagnostics() {
        worker.execute {
            val log = try { GuardClient.diagnostics(this) } catch (_: Exception) { UiText.text("화면 보호 정보를 읽지 못했어요.") }
            main.post {
                if (!isDestroyed) {
                    getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(UiText.text("화면 보호 진단"), log))
                    Toast.makeText(this, UiText.text("진단 정보를 복사했어요."), Toast.LENGTH_SHORT).show()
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
                Toast.makeText(this, UiText.text("Android가 더 묻지 않아요. 설정의 권한에서 전화를 허용해 주세요."), Toast.LENGTH_LONG).show()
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
        rendering = true
        phoneToggle?.isChecked = phonePermissionGranted
        rendering = false
        val ready = value?.optBoolean("sdkReady") == true &&
            value.optBoolean("accessibilityReady") && phonePermissionGranted && value.optBoolean("allowed")
        val active = value?.optString("phase") == "active"
        val preparing = value?.optString("phase") in setOf("preparing", "verifying")
        val needsAccessibility = value != null && value.optBoolean("sdkReady") && !value.optBoolean("accessibilityReady")
        val restriction = if (needsAccessibility) RestrictedSettingsState.read(this) else null
        stateLabel.text = when {
            active -> UiText.text("●  보호 중")
            preparing -> UiText.text("●  보호 준비 중")
            ready -> UiText.text("●  준비됨")
            value != null && !value.optBoolean("allowed") -> UiText.text("●  꺼짐")
            else -> UiText.text("●  설정 확인 필요")
        }
        stateLabel.setTextColor(if (ready || active) theme.success else theme.secondary)
        val detail = when {
            value == null -> UiText.text("상태를 확인하지 못했어요. 잠시 뒤 다시 확인해요.")
            !value.optBoolean("allowed") -> ""
            !value.optBoolean("sdkReady") -> UiText.text("이 Android 버전에서는 휴대폰 화면을 그대로 둬요.")
            !value.optBoolean("accessibilityReady") -> if (restriction == RestrictedSettingsState.RESTRICTED)
                UiText.text("Android가 이 앱의 접근성 설정을 막고 있어요. 아래 순서대로 풀어 주세요.")
            else UiText.text("아래 순서대로 접근성을 켜 주세요.")
            !phonePermissionGranted -> UiText.text("통화 시 보호를 해제하려면 전화 상태 권한을 허용해 주세요.")
            else -> ""
        }
        stateDetail.text = detail
        stateDetail.visibility = if (detail.isEmpty()) View.GONE else View.VISIBLE
        releaseButton.visibility = if (active || preparing) View.VISIBLE else View.GONE
        val nextPermissions = Triple(value?.optBoolean("accessibilityReady") == true, phonePermissionGranted, restriction)
        if (permissionState != nextPermissions) {
            permissionState = nextPermissions
            permissionRows.removeAllViews()
            phoneToggle = ui.toggle(phonePermissionGranted, UiText.text("통화 상태 확인 권한")) {
                if (!rendering) phonePermission()
            }
            permissionRows.addView(ui.settingsRow("calls", UiText.text("통화 상태"), UiText.text("전화가 오면 화면 보호를 해제해요"),
                trailing = phoneToggle,
                action = ::phonePermission,
            ))
            permissionRows.addView(groupDivider())
            permissionRows.addView(ui.settingsRow("accessibility", UiText.text("접근성"), if (nextPermissions.first) UiText.text("터치를 막고 해제 동작을 인식해요") else UiText.text("터치를 막으려면 권한이 필요해요"), action = ::accessibilitySettings))
            if (restriction != null) permissionRows.addView(accessibilityGuide(restriction))
        }
    }
    private fun showPhonePermissionResult(granted: Boolean) {
        Toast.makeText(
            this,
            if (granted) UiText.text("통화 상태를 확인할 수 있어요.") else UiText.text("권한을 허용하지 않아 화면 보호를 시작할 수 없어요."),
            Toast.LENGTH_SHORT,
        ).show()
    }
    private fun practice() {
        ui.dialog(UiText.text("보호 해제 연습"), GuardPracticeView(this))
    }
    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    companion object { private const val PHONE_PERMISSION_REQUEST = 628 }
}
