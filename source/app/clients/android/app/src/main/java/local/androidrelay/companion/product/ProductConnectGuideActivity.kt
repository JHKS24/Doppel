package local.androidrelay.companion.product

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import android.provider.Settings
import android.view.View
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.RelayConfigurationStore

internal object ProductConnectSteps {
    class Step(val title: String, val detail: String, val done: String, val selectable: Boolean = false)

    const val LAST = 3

    fun of(another: Boolean): List<Step> = listOf(
        if (another) Step("새 Mac에서 {0} 열기", "연결할 Mac에 먼저 설치해 주세요.", "열었어요")
        else Step("Mac에 {0} 설치", "Mac에서 jhks24.github.io/doppel을 열어 받아 주세요.", "설치했어요", selectable = true),
        Step("USB 케이블로 연결", "처음 한 번만 필요해요. 폰의 USB 디버깅도 켜져 있어야 해요.", "연결했어요"),
        Step("폰에서 허용", "화면에 뜬 창에서 허용을 누르고, Mac에서 이 폰을 골라 주세요.", "허용을 눌렀어요"),
    )

    fun title(another: Boolean) = if (another) "다른 Mac 추가" else "폰과 Mac 연결"

    fun added(before: Set<String>?, now: Set<String>?) = before != null && now != null && (now - before).isNotEmpty()

    fun next(step: Int, added: Boolean) = when {
        added -> LAST + 1
        step < LAST -> step + 1
        else -> LAST
    }

    fun followsRequests(step: Int, checking: Boolean) = step > LAST && !checking
}

class ProductConnectGuideActivity : LocalizedActivity() {
    private lateinit var ui: ProductComponents
    private lateinit var flow: ProductFlow
    private lateinit var permissions: ProductPermissions
    private val permissionFront = PermissionRequestFront(this)
    private lateinit var debugging: View
    private lateinit var waiting: android.widget.TextView
    private val another get() = intent.getBooleanExtra(ANOTHER, false)
    private var step = 1
    private var before: Set<String>? = null
    private var cable = false
    private var inFront = false
    private var following = false
    private val usb = object : BroadcastReceiver() {
        override fun onReceive(context: Context, state: Intent) {
            cable = state.getBooleanExtra("connected", false)
            draw()
        }
    }
    private val changed: () -> Unit = { runOnUiThread { if (!isFinishing) draw() } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ui = ProductComponents(this, ProductTheme(this))
        permissions = ProductPermissions(this) { }.apply { restore(savedInstanceState) }
        permissions.askFiles = { setResult(RESULT_OK); true }
        permissions.flowEnded = { finish() }
        step = savedInstanceState?.getInt(STEP) ?: 1
        before = savedInstanceState?.getStringArray(BEFORE)?.toSet() ?: saved()
        flow = ProductFlow(this, ui, UiText.text(ProductConnectSteps.title(another))) { back() }
        debugging = ui.ghostButton(UiText.text("USB 디버깅 설정 열기"), action = ::openDebugging)
        waiting = ui.line("").apply {
            setTextColor(ui.theme.warning)
            visibility = View.GONE
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        val side = ui.theme.dp(8)
        flow.body.addView(waiting, android.widget.LinearLayout.LayoutParams(-1, -2).apply { setMargins(side, ui.theme.dp(16), side, 0) })
        flow.body.addView(debugging, android.widget.LinearLayout.LayoutParams(-1, -2).apply { setMargins(side, ui.theme.dp(24), side, 0) })
        setContentView(flow)
        ProductInsets.apply(this, flow)
        draw()
    }

    override fun onStart() {
        super.onStart()
        val filter = IntentFilter("android.hardware.usb.action.USB_STATE")
        if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(usb, filter, RECEIVER_NOT_EXPORTED) else registerReceiver(usb, filter)
        ProductSignals.addListener(changed)
        draw()
    }

    override fun onStop() {
        unregisterReceiver(usb)
        ProductSignals.removeListener(changed)
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        permissions.resume()
        inFront = true
        draw()
    }

    override fun onPause() {
        inFront = false
        followRequests()
        super.onPause()
    }

    override fun onSaveInstanceState(out: Bundle) {
        out.putInt(STEP, step)
        permissions.save(out)
        before?.let { out.putStringArray(BEFORE, it.toTypedArray()) }
        super.onSaveInstanceState(out)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        this.permissions.onRequestPermissionsResult(requestCode)
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() = back()

    private fun saved(): Set<String>? = runCatching { RelayConfigurationStore.loadProfiles(this).map { it.pairingID }.toSet() }.getOrNull()
        ?.takeIf { RelayConfigurationStore.readFailure == null }

    private fun added(): Boolean {
        val now = saved()
        if (before == null) before = now
        return ProductConnectSteps.added(before, now)
    }

    private fun back() {
        if (step in 2..ProductConnectSteps.LAST) { step--; waiting.visibility = View.GONE; draw() } else finish()
    }

    private fun forward() {
        val at = step
        step = ProductConnectSteps.next(step, added())
        waiting.text = UiText.text("아직 연결되지 않았어요. Mac 화면의 안내를 확인해 주세요.")
        waiting.visibility = if (step == at) View.VISIBLE else View.GONE
        draw()
    }

    private fun followRequests() {
        val follows = inFront && ProductConnectSteps.followsRequests(step, permissions.inProgress)
        if (follows == following) return
        following = follows
        if (follows) permissionFront.resume() else permissionFront.pause()
    }

    private fun draw() {
        if (step >= 2 && added()) step = ProductConnectSteps.LAST + 1
        followRequests()
        flow.picture.connected = step > 2 || step == 2 && cable
        val steps = ProductConnectSteps.of(another)
        val now = steps.getOrNull(step - 1)
        if (now == null) { finished(); return }
        flow.show(step, steps.size, UiText.format(now.title, ProductName.app), UiText.text(now.detail), selectable = now.selectable)
        debugging.visibility = if (step == 2 && Settings.Global.getInt(contentResolver, Settings.Global.ADB_ENABLED, 0) != 1) View.VISIBLE else View.GONE
        flow.buttons(ui.mainButton(UiText.text(now.done)) { forward() })
    }

    private fun finished() {
        waiting.visibility = View.GONE
        debugging.visibility = View.GONE
        val name = runCatching { RelayConfigurationStore.loadProfiles(this).firstOrNull { it.pairingID !in before.orEmpty() }?.displayName }.getOrNull() ?: "Mac"
        if (another) {
            flow.show(0, 0, UiText.format("{0}, 추가했어요", name),
                UiText.text("연결에서 이름을 바꾸거나 함께 쓸 수 있어요. 다른 네트워크에서도 연결하려면 그 Mac에서 인터넷 연결을 따로 켜 주세요."))
            flow.buttons(ui.mainButton(UiText.text("완료")) { finish() })
        } else {
            flow.show(0, 0, UiText.format("{0}, 연결했어요", name), UiText.text("이제 Mac에서 쓸 기능의 권한을 차례로 허용해 주세요."))
            flow.buttons(ui.mainButton(UiText.text("권한 확인")) { permissions.begin(); followRequests() }, ui.ghostButton(UiText.text("나중에")) { finish() })
        }
    }

    private fun openDebugging() {
        val developer = Settings.Global.getInt(contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1
        val target = if (developer) Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS).putExtra(":settings:fragment_args_key", "enable_adb")
            else Intent(Settings.ACTION_DEVICE_INFO_SETTINGS).putExtra(":settings:fragment_args_key", "software_info")
        runCatching { startActivity(ProductAccess.apart(target)) }.onFailure { ui.toast(UiText.text("설정 화면을 열지 못했어요. 폰 설정에서 직접 열어 주세요.")) }
        if (!developer) ui.toast(UiText.text("소프트웨어 정보에서 빌드번호를 7번 눌러 주세요"))
    }

    companion object {
        private const val ANOTHER = "another"
        private const val STEP = "step"
        private const val BEFORE = "before"

        const val CHECK_PERMISSIONS = 918
        fun start(activity: android.app.Activity, another: Boolean) =
            activity.startActivityForResult(Intent(activity, ProductConnectGuideActivity::class.java).putExtra(ANOTHER, another), CHECK_PERMISSIONS)
    }
}
