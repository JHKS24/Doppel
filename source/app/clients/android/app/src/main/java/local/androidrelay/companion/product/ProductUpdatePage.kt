package local.androidrelay.companion.product

import android.app.Activity
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.relay.CompanionPackageInstaller
import local.androidrelay.companion.relay.RelayConfigurationStore

internal class CompanionUpdateCheckResult private constructor(val installed: Long, val pairingID: String?) {
    private data class Answer(val text: String, val language: String, val state: String)
    private var answer: Answer? = null
    var offered = 0L

    fun beginRequest() { answer = null }

    fun remember(words: String, state: String, version: Long? = null, versionCheck: Boolean = false) {
        if (version != null) offered = version
        answer = if (version == null || versionCheck && state in ProductUpdateStates.stopped || ProductUpdateStates.words(state, null) == null)
            Answer(words, UiText.language, state) else null
    }

    fun visibleAnswer(state: String): String {
        if (answer?.state != state) answer = null
        return answer?.takeIf { it.language == UiText.language }?.text.orEmpty()
    }

    companion object {
        private var saved: CompanionUpdateCheckResult? = null
        fun current(version: Long, pairingID: String?) =
            saved?.takeIf { it.installed == version && it.pairingID == pairingID }
                ?: CompanionUpdateCheckResult(version, pairingID).also { saved = it }
        fun hasOffer(pairingID: String?, installed: Long? = null) = saved?.let {
            it.offered > 0 && it.pairingID == pairingID && (installed == null || installed == it.installed)
        } == true
        fun clear() { saved = null }
    }
}

internal object ProductUpdateStates {
    val busy = setOf("transferring", "paused_transfer", "verifying_transfer", "staged", "prepared", "blocked_permission",
        "pending_consent", "installing", "awaiting_reconnect")
    val moving = setOf("transferring", "verifying_transfer", "installing")
    val continues = setOf("prepared", "blocked_permission", "pending_consent", "revoked_before_install")
    val stopped = setOf("failed", "no_space", "rejected")

    fun displayed(state: String, attempted: Long, installed: Long) =
        if (state in stopped && installed >= attempted) "idle" else state

    fun fetchFailure(metered: Boolean, allowed: Boolean) = if (metered && !allowed)
        UiText.text("이 연결에서 업데이트하려면 ‘모바일 데이터로 업데이트 허용’을 켜거나 데이터 제한이 없는 네트워크에 연결해 주세요.")
    else UiText.text("Mac에 데이터 요금 확인 창이 떠 있는지, Mac 연결과 업데이트 설정이 맞는지 확인해 주세요.")

    fun words(state: String?, received: String?): String? = when (state) {
        "transferring" -> received ?: UiText.text("업데이트 파일 받는 중")
        "paused_transfer" -> UiText.text("전송이 잠시 멈췄어요. 연결된 Mac에서 이어받아요.")
        "verifying_transfer" -> UiText.text("받은 업데이트 파일 확인 중")
        "staged" -> UiText.text("파일을 다 받았어요. 업데이트 파일을 확인하는 중이에요.")
        "prepared" -> UiText.text("설치 화면을 준비했어요. 화면이 뜨지 않으면 아래 버튼으로 이어서 진행해 주세요.")
        "blocked_permission" -> UiText.text("폰 설정에서 앱 설치 권한을 켠 뒤 여기서 ‘Android 설치 화면으로 이동’을 눌러 주세요.")
        "pending_consent" -> UiText.text("업데이트 파일을 받았어요. 폰에서 설치 확인을 기다리고 있어요.")
        "installing" -> UiText.text("Android에서 업데이트를 설치하고 있어요.")
        "awaiting_reconnect" -> UiText.text("업데이트를 설치했어요. 버전을 확인하려면 Mac에 다시 연결해 주세요.")
        "unknown", "revoked" -> UiText.text("설치 결과를 확인할 수 없어요. Mac에 다시 연결해 확인하거나 직접 다시 시도해 주세요.")
        "rejected" -> UiText.text("Android에서 업데이트를 취소했어요.")
        "no_space" -> UiText.text("폰 저장 공간이 부족해 업데이트하지 못했어요.")
        "failed" -> UiText.text("업데이트를 중단했어요. 폰 앱은 바뀌지 않았어요.")
        "revoked_before_install" -> UiText.text("업데이트가 중단됐어요. 업데이트 설정을 켜고 다시 시도해 주세요.")
        else -> null
    }
}

internal class ProductUpdatePage(private val activity: Activity, private val settings: ProductSettings, private val ui: ProductComponents) :
    LinearLayout(activity) {
    private val installed = activity.packageManager.getPackageInfo(activity.packageName, 0).longVersionCode
    private val result get() = CompanionUpdateCheckResult.current(installed, RelayConfigurationStore.primaryPairingID(activity))
    private val status = words()
    private val answer = words()
    private val progress = ui.progress()
    private val check = ui.ghostButton(UiText.text("업데이트 확인")) { result.offered = 0; ask(quiet = false) }
    private val fetch: TextView = ui.mainButton(UiText.text("업데이트 받기"), ::fetch)
    private val onward: TextView = ui.mainButton(UiText.text("Android 설치 화면으로 이동"), ::continueOnPhone)
    private var restoring = false
    private val controls = listOf(
        control("연결된 Mac에서 업데이트 받기", { settings.companionUpdatesEnabled }, settings::setCompanionUpdatesEnabled),
        control("새 버전을 자동으로 받기", { settings.automaticCompanionUpdates }, settings::setAutomaticCompanionUpdates),
        control("모바일 데이터로 업데이트 허용", { settings.allowMeteredCompanionUpdates }, settings::setAllowMeteredCompanionUpdates),
    )
    private val changed: () -> Unit = { post { if (isAttachedToWindow) draw() } }
    private val stored = SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> changed() }
    private var asked = false

    init {
        orientation = VERTICAL
        addView(ui.panel(ui.valueRow(UiText.text("앱 버전"), ProductAppVersion.label(activity))))
        val side = ui.theme.dp(18)
        addView(answer)
        addView(status)
        addView(progress, LayoutParams(-1, ui.theme.dp(4)).apply { setMargins(side, ui.theme.dp(14), side, 0) })
        addView(ui.space(14))
        listOf(check, fetch, onward).forEach { addView(it, LayoutParams(-1, -2)) }
        addView(ui.space(30))
        addView(ui.panel(*controls.map { it.first }.toTypedArray()))
        addView(ui.note(UiText.text("‘연결된 Mac에서 업데이트 받기’만 켜 두어도 USB나 무선 디버깅으로 연결하면 저절로 설치돼요.")))
        draw()
    }

    private fun words() = ui.line("").apply {
        setPadding(ui.theme.dp(18), ui.theme.dp(12), ui.theme.dp(18), 0)
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }

    private fun TextView.say(next: String) {
        if (text.toString() != next) text = next
        visibility = if (next.isEmpty()) View.GONE else View.VISIBLE
    }

    private fun control(title: String, read: () -> Boolean, write: (Boolean) -> Unit): Pair<ProductRow, () -> Boolean> {
        lateinit var row: ProductRow
        row = ui.switchRow(UiText.text(title), read()) { value ->
            if (!restoring) try { write(value) } catch (error: IllegalStateException) {
                if (error.message != "unavailable") throw error
                restoring = true
                row.toggle?.isChecked = read()
                restoring = false
                ui.toast(UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."))
            }
        }
        return row to read
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        ProductSignals.addListener(changed)
        settings.prefs.registerOnSharedPreferenceChangeListener(stored)
        draw()
        if (!asked && settings.companionUpdateState(installed) !in ProductUpdateStates.busy) {
            asked = true
            ask(quiet = true)
        }
    }

    override fun onDetachedFromWindow() {
        ProductSignals.removeListener(changed)
        settings.prefs.unregisterOnSharedPreferenceChangeListener(stored)
        super.onDetachedFromWindow()
    }

    private fun draw(state: String = settings.companionUpdateState(installed)) {
        val part = settings.companionUpdateTransferStatus().takeIf { state == "transferring" }
        val update = ProductUpdateStates.words(state, part?.let {
            UiText.format("업데이트 파일 받는 중 ({0} / {1})", ProductSize.text(it.durableOffset),
                ProductSize.text(it.size))
        })
        status.say(update.orEmpty())
        progress.visibility = if (part != null && part.size > 0) View.VISIBLE else View.GONE
        if (part != null && part.size > 0) progress.share = part.durableOffset.toFloat() / part.size
        val moving = state in ProductUpdateStates.moving
        val shown = result
        answer.say(shown.visibleAnswer(state))
        val continues = state in ProductUpdateStates.continues
        val offered = shown.offered > 0
        onward.visibility = if (continues) View.VISIBLE else View.GONE
        fetch.visibility = if (offered && !continues && !moving) View.VISIBLE else View.GONE
        check.visibility = if (offered || continues || moving) View.GONE else View.VISIBLE
        restoring = true
        try { controls.forEach { (row, read) -> row.toggle?.isChecked = read() } } finally { restoring = false }
    }

    private fun CompanionUpdateCheckResult.answer(words: String, version: Long? = null, versionCheck: Boolean = false) {
        val state = settings.companionUpdateState(installed)
        remember(words, state, version, versionCheck)
        draw(state)
    }

    private fun startRequest(request: CompanionUpdateCheckResult) {
        request.beginRequest()
        answer.say("")
    }

    private fun ask(quiet: Boolean) {
        check.isEnabled = false
        check.text = UiText.text("확인하는 중")
        val request = result
        startRequest(request)
        MacControlClient.companionUpdate(false, request.pairingID) { reply ->
            check.isEnabled = true
            check.text = UiText.text("업데이트 확인")
            val version = reply?.state?.companionUpdateVersion?.value
            when {
                reply?.ok != true || version == null -> if (!quiet) request.answer(UiText.text("Mac 연결과 업데이트 설정을 확인해 주세요."))
                version <= installed -> request.answer(UiText.text("최신 버전이에요."), 0, versionCheck = true)
                else -> request.answer(UiText.text("새 버전이 있어요."), version, versionCheck = true)
            }
        }
    }

    private fun fetch() {
        val request = result
        if (request.offered <= installed || request.pairingID == null) { draw(); return }
        startRequest(request)
        val version = request.offered
        val grant = runCatching { settings.allowCompanionUpdateOnce(request.pairingID, version) }.getOrElse {
            request.answer(UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."))
            return
        }
        fetch.isEnabled = false
        MacControlClient.companionUpdate(true, request.pairingID) { started ->
            fetch.isEnabled = true
            val changedVersion = started?.state?.companionUpdateVersion?.value?.let { it != version } == true
            if (started?.ok == true && !changedVersion) {
                request.answer(UiText.text("Mac에 업데이트를 요청했어요."), 0)
            } else {
                runCatching { settings.endCompanionUpdateOnce(request.pairingID, version, grant) }
                if (changedVersion) request.offered = 0
                val network = activity.getSystemService(ConnectivityManager::class.java)
                request.answer(ProductUpdateStates.fetchFailure(network?.activeNetwork != null && network.isActiveNetworkMetered,
                    settings.allowMeteredCompanionUpdates))
            }
        }
    }

    private fun continueOnPhone() {
        onward.isEnabled = false
        CompanionPackageInstaller.continueOnPhoneAsync(activity) { result ->
            if (activity.isFinishing || activity.isDestroyed) return@continueOnPhoneAsync
            onward.isEnabled = true
            if (result.isFailure) ui.help(UiText.text("업데이트 확인"),
                UiText.text("폰의 설치 알림과 앱 설치 권한을 확인한 뒤 다시 연결해 주세요. 실패하면 직접 다시 시도할 수 있어요."))
            if (onward.isAttachedToWindow) draw()
        }
    }
}
