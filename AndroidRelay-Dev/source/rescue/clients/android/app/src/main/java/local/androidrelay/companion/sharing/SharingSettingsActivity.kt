package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductScreens
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.themeProductPage
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.relay.CompositedCaptureActivity
import local.androidrelay.companion.relay.CompositedCaptureProvider

import android.os.Bundle
import android.widget.LinearLayout
import android.widget.Switch
import android.widget.TextView

class SharingSettingsActivity : local.androidrelay.companion.LocalizedActivity() {
    private lateinit var settings: ProductSettings
    private lateinit var approval: android.widget.Button
    private lateinit var reconnect: android.widget.Button
    private lateinit var guidance: TextView
    private val switches = linkedMapOf<String, Switch>()
    private var syncing = false
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        title = UiText.text("설정")
        val productTheme = ProductTheme(this)
        val ui = ProductComponents(this, productTheme)
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(productTheme.dp(productTheme.gutter), productTheme.dp(4), productTheme.dp(productTheme.gutter), productTheme.dp(24))
        }
        addSwitch(content, UiText.text("클립보드"), UiText.text("선택한 텍스트를 Mac과 주고받아요."), SharingPreferences.CLIPBOARD)
        addSwitch(content, UiText.text("파일"), UiText.text("선택한 파일을 보내고 Mac에서 보낸 파일을 저장해요."), SharingPreferences.FILES)
        addSwitch(content, UiText.text("개발자 모드"), UiText.text("문제 해결에 필요한 상세 표시를 켜요."), SharingPreferences.DEVELOPER)
        settings = ProductSettings(this)
        content.addView(android.widget.Button(this).apply {
            text = UiText.text("화면 기능과 승인 설정 열기")
            setOnClickListener { ProductAccess.openScreenSettings(this@SharingSettingsActivity) }
        })
        reconnect = android.widget.Button(this).apply {
            text = UiText.text("다시 연결")
            setOnClickListener { settings.resume(); refreshAvailability() }
        }
        content.addView(reconnect)
        approval = android.widget.Button(this).apply {
            text = UiText.text("승인된 화면 공유 시작 (보기 전용)")
            setOnClickListener {
                refreshAvailability()
                if (approval.isEnabled) ProductAccess.startScreenConsent(this@SharingSettingsActivity)
            }
        }
        content.addView(approval)
        guidance = TextView(this)
        content.addView(guidance)
        refreshAvailability()
        themeProductPage(content, productTheme)
        setContentView(ProductScreens.frame(this, ui, UiText.text("공유"), content))
        findViewById<android.view.View>(android.R.id.content).requestApplyInsets()
    }

    override fun onResume() {
        super.onResume()
        syncing = true
        try { switches.forEach { (key, view) -> view.isChecked = SharingPreferences.enabled(this, key) } } finally { syncing = false }
        if (::settings.isInitialized) refreshAvailability()
    }

    private fun refreshAvailability() {
        val availability = CompositedCaptureActivity.availability(android.os.Build.VERSION.SDK_INT,
            settings.enabled("screen"), settings.connected, CompositedCaptureProvider.ready)
        approval.isEnabled = availability == CompositedCaptureActivity.Companion.Availability.ELIGIBLE
        reconnect.visibility = if (settings.connected) android.view.View.GONE else android.view.View.VISIBLE
        guidance.text = UiText.text(when (availability) {
            CompositedCaptureActivity.Companion.Availability.UNSUPPORTED ->
                "합성 화면 공유는 Android 12 이상에서 지원해요. 일반 앱 권한을 허용해도 이 제한은 바뀌지 않아요."
            CompositedCaptureActivity.Companion.Availability.DISABLED ->
                "설정 > 기능과 권한에서 화면 기능을 켠 뒤 화면 공유 승인 버튼을 눌러 주세요."
            CompositedCaptureActivity.Companion.Availability.PAUSED ->
                "연결이 일시 중지됐어요. 다시 연결한 뒤 화면 공유 승인을 눌러 주세요."
            CompositedCaptureActivity.Companion.Availability.READY ->
                "이미 화면 공유를 승인했어요. Mac에서 폰에서 승인한 합성 화면 보기를 선택해 주세요."
            CompositedCaptureActivity.Companion.Availability.ELIGIBLE ->
                "Android 12 이상에서 화면 기능을 켜고 연결을 재개한 뒤 공유 시작을 눌러 Android 화면 공유를 승인해 주세요. 일반 앱 권한과 ADB 설정은 별도이며 이 공유는 보기 전용이에요."
        })
    }

    private fun addSwitch(parent: LinearLayout, label: String, detail: String, key: String) {
        parent.addView(Switch(this).apply {
            text = label
            setPadding(0, 32, 0, 8)
            isSaveEnabled = false
            isChecked = SharingPreferences.enabled(this@SharingSettingsActivity, key)
            setOnCheckedChangeListener { _, enabled ->
                if (!syncing) SharingPreferences.set(this@SharingSettingsActivity, key, enabled)
            }
        }.also { switches[key] = it })
        parent.addView(TextView(this).apply { text = detail })
    }
}
