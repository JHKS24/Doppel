package local.androidrelay.companion.product

import android.content.Context
import android.content.Intent
import android.content.IntentSender
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.CompoundButton
import android.widget.TextView
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import local.androidrelay.companion.UiText
import local.androidrelay.companion.notifications.NotificationPrivacySettings
import local.androidrelay.companion.notifications.NotificationSensitiveAccess

internal class NotificationAccessCoordinator(context: Context) {
    interface Observer {
        fun state(state: NotificationSensitiveAccess.State)
        fun launch(sender: IntentSender)
        fun failed()
        fun privacy(value: Boolean?, busy: Boolean, saveFailed: Boolean)
    }

    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private var observer: Observer? = null

    private var hidden: Boolean? = null
    private var privacyBusy = false
    private var privacyLoaded = false
    private var saveFailed = false
    private var epoch = 0
    private var cancel: (() -> Unit)? = null
    private var pendingSender: IntentSender? = null
    var active = false
        private set

    fun attach(next: Observer) {
        observer = next
        next.privacy(hidden, privacyBusy || !privacyLoaded, saveFailed)
        deliverPending()
    }

    fun refreshPrivacy() = runPrivacy(null)

    fun setHidden(value: Boolean) = runPrivacy(value)

    private fun runPrivacy(write: Boolean?) {
        if (privacyBusy) return
        privacyBusy = true
        saveFailed = false
        val before = hidden
        if (write != null) hidden = write
        observer?.privacy(hidden, true, false)
        try {
            privacyExecutor.execute {
                var failed = false
                val actual: Boolean? = try {
                    val store = NotificationPrivacySettings(app)
                    if (write != null) { try { store.setHideSensitiveContent(write) } catch (_: Exception) { failed = true } }
                    if (NotificationPrivacySettings.readFailure) { failed = true; null } else store.hideSensitiveContent
                } catch (_: Exception) { failed = true; null }
                main.post {
                    privacyBusy = false
                    privacyLoaded = true
                    hidden = actual
                    saveFailed = failed && write != null
                    observer?.privacy(hidden, false, saveFailed)
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            privacyBusy = false
            privacyLoaded = true
            hidden = if (write != null) before else null
            saveFailed = write != null
            observer?.privacy(hidden, false, saveFailed)
        }
    }

    fun detach(from: Observer) { if (observer === from) observer = null }

    fun start(target: NotificationSensitiveAccess.Computer) {
        if (active) return
        val mine = ++epoch
        active = true
        pendingSender = null
        try {
            val stop = NotificationSensitiveAccess.request(
                app,
                target,
                launch = { sender -> main.post { onLaunch(mine, sender) } },
                changed = { next -> main.post { onChanged(mine, next) } },
            )
            if (epoch == mine && active) cancel = stop else runCatching { stop() }
        } catch (_: Exception) {
            if (epoch == mine) { endRequest(); observer?.failed() }
        }
    }

    fun cancelRequest() {
        if (!active) return
        val stop = cancel
        endRequest()
        runCatching { stop?.invoke() }
    }

    fun launchFailed() {
        cancelRequest()
        observer?.failed()
    }

    fun reconcile(state: NotificationSensitiveAccess.State?) {
        if (!active) return
        when (state) {
            NotificationSensitiveAccess.State.GRANTED -> endRequest()
            NotificationSensitiveAccess.State.UNSUPPORTED, NotificationSensitiveAccess.State.UNPAIRED,
            NotificationSensitiveAccess.State.FAILED -> cancelRequest()
            else -> Unit
        }
    }

    private fun endRequest() {
        epoch++
        active = false
        cancel = null
        pendingSender = null
    }

    private fun onLaunch(forEpoch: Int, sender: IntentSender) {
        if (forEpoch != epoch || !active) return
        pendingSender = sender
        deliverPending()
    }

    private fun onChanged(forEpoch: Int, next: NotificationSensitiveAccess.State) {
        if (forEpoch != epoch || !active) return
        if (next != NotificationSensitiveAccess.State.REQUESTING) endRequest()
        observer?.state(next)
    }

    private fun deliverPending() {
        val sender = pendingSender ?: return
        val target = observer ?: return
        pendingSender = null
        target.launch(sender)
    }
}

internal object NotificationAccessPresentation {
    fun settled(state: NotificationSensitiveAccess.State?) = state == NotificationSensitiveAccess.State.GRANTED
}

private val privacyExecutor = ThreadPoolExecutor(1, 1, 5, TimeUnit.SECONDS, LinkedBlockingQueue<Runnable>(1),
    java.util.concurrent.ThreadFactory { runnable -> Thread(runnable, "product-notification-privacy").apply { isDaemon = true } },
).apply { allowCoreThreadTimeOut(true) }

class ProductNotificationPrivacyActivity : local.androidrelay.companion.LocalizedActivity() {
    private lateinit var ui: ProductComponents
    private lateinit var hideToggle: CompoundButton
    private lateinit var hideRow: View
    private lateinit var errorLine: TextView
    private lateinit var accessRow: View
    private lateinit var coordinator: NotificationAccessCoordinator
    private var applying = false
    private var accessNote: String? = null

    private val observer = object : NotificationAccessCoordinator.Observer {
        override fun state(state: NotificationSensitiveAccess.State) = bindAccess(state)

        override fun launch(sender: IntentSender) {
            try {
                startIntentSenderForResult(sender, REQUEST_CODE, null, 0, 0, 0)
            } catch (_: Exception) {
                coordinator.launchFailed()
            }
        }

        override fun failed() {
            showError(UiText.text("승인 화면을 열지 못했어요"), false)
            bindAccess(readState())
        }

        override fun privacy(value: Boolean?, busy: Boolean, saveFailed: Boolean) = bindHidden(value, busy, saveFailed)
    }

    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        coordinator = lastNonConfigurationInstance as? NotificationAccessCoordinator ?: NotificationAccessCoordinator(this)
        val theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        hideToggle = ui.toggle(true, UiText.text("민감한 알림 내용 숨기기")) { value -> if (!applying) coordinator.setHidden(value) }
        hideRow = ui.settingsRow("notifications", UiText.text("민감한 알림 내용 숨기기"),
            UiText.text("이 폰이 보내는 범위만 바뀌어요"), hideToggle)
        errorLine = ui.caption("").apply {
            setPadding(theme.dp(8), theme.dp(8), theme.dp(8), 0)
            visibility = View.GONE
        }
        accessRow = ui.settingsRow("permissions", UiText.text("Android에서 민감한 알림 허용"), UiText.text("확인 중"),
            action = { requestAccess() })
        val body = ui.column().apply {
            setPadding(theme.dp(theme.gutter), theme.dp(4), theme.dp(theme.gutter), theme.dp(24))
            addView(ui.group(null, hideRow))
            addView(errorLine)
            addView(ui.sectionCaption(UiText.text("기기 승인")))
            addView(ui.group(null, accessRow))
            addView(ui.caption(UiText.text("Android가 숨긴 내용은 원문을 받지 못해요. Mac 미리보기 설정은 따로 적용돼요.")).apply {
                setPadding(theme.dp(8), theme.dp(10), theme.dp(8), 0)
            })
        }
        setContentView(ProductScreens.frame(this, ui, UiText.text("알림 내용"), body))
        findViewById<View>(android.R.id.content).requestApplyInsets()
        bindHidden(null, true, false)
        bindAll()
    }

    override fun onResume() {
        super.onResume()
        coordinator.attach(observer)
        coordinator.refreshPrivacy()
        bindAll()
    }

    override fun onPause() {
        coordinator.detach(observer)
        super.onPause()
    }

    private fun bindAll() {
        val real = readState()
        coordinator.reconcile(real)
        bindAccess(real)
    }

    private fun bindHidden(value: Boolean?, busy: Boolean, saveFailed: Boolean) {
        val usable = value != null && !busy
        applying = true
        try {
            hideToggle.isChecked = value ?: true
            hideToggle.isEnabled = usable
            ui.enabled(hideRow, usable)
        } finally { applying = false }
        when {
            busy -> clearError()
            value == null -> showError(UiText.text("설정을 읽지 못했어요. 숨김으로 표시해요"), true)
            saveFailed -> showError(UiText.text("저장하지 못했어요. 다시 시도해 주세요."), false)
            else -> clearError()
        }
    }

    private fun showError(text: String, readError: Boolean) {
        errorLine.text = text
        errorLine.tag = if (readError) READ_ERROR else null
        errorLine.visibility = View.VISIBLE
    }

    private fun clearError() { errorLine.visibility = View.GONE; errorLine.tag = null }

    private fun readState(): NotificationSensitiveAccess.State? =
        if (Build.VERSION.SDK_INT < 33) NotificationSensitiveAccess.State.UNSUPPORTED
        else runCatching { NotificationSensitiveAccess.state(this) }.getOrNull()

    private fun bindAccess(next: NotificationSensitiveAccess.State?) {
        val text = when (next) {
            NotificationSensitiveAccess.State.UNSUPPORTED -> UiText.text("이 휴대폰에서 지원하지 않음")
            NotificationSensitiveAccess.State.UNPAIRED -> UiText.text("Mac 연결 필요")
            NotificationSensitiveAccess.State.NOT_GRANTED -> UiText.text("허용되지 않음")
            NotificationSensitiveAccess.State.REQUESTING -> UiText.text("요청 중")
            NotificationSensitiveAccess.State.GRANTED -> UiText.text("기기 승인 완료")
            NotificationSensitiveAccess.State.FAILED -> UiText.text("승인하지 못했어요. 다시 시도해 보세요")
            null -> UiText.text("상태를 확인하지 못했어요")
        }.let { if (canRequest(next)) accessNote ?: it else it }
        ui.rowSubtitle(accessRow)?.let { if (it.text.toString() != text) it.text = text }
        val requestable = canRequest(next) && !coordinator.active
        ui.enabled(accessRow, requestable)
        if (NotificationAccessPresentation.settled(next)) accessRow.alpha = 1f
        (accessRow as? android.widget.LinearLayout)?.getChildAt(2)?.visibility = if (requestable) View.VISIBLE else View.INVISIBLE
    }

    private fun canRequest(s: NotificationSensitiveAccess.State?) =
        s == NotificationSensitiveAccess.State.NOT_GRANTED || s == NotificationSensitiveAccess.State.FAILED

    private fun requestAccess() {
        if (Build.VERSION.SDK_INT < 33 || coordinator.active || !canRequest(readState())) return
        val computers = NotificationSensitiveAccess.computers(this)
        if (computers == null) {
            requestPermissions(arrayOf(android.Manifest.permission.BLUETOOTH_CONNECT), PERMISSION_CODE)
            return
        }
        accessNote = if (computers.isEmpty())
            UiText.text("Mac과 블루투스로 연결돼 있어야 해요. 아니면 Mac 설정 > 알림에서 USB로 허용할 수 있어요.") else null
        when (computers.size) {
            0 -> bindAccess(readState())
            1 -> startAccess(computers.first())
            else -> android.app.AlertDialog.Builder(this).setTitle(UiText.text("허용할 Mac 고르기"))
                .setItems(computers.map { it.name }.toTypedArray()) { _, index -> startAccess(computers[index]) }
                .setNegativeButton(UiText.text("취소"), null).show()
        }
    }

    private fun startAccess(target: NotificationSensitiveAccess.Computer) {
        if (coordinator.active || !canRequest(readState())) return
        coordinator.start(target)
        bindAccess(readState())
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION_CODE) return
        if (grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED) requestAccess()
        else {
            accessNote = UiText.text("주변 기기 권한이 있어야 Mac을 찾을 수 있어요.")
            bindAccess(readState())
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_CODE) return
        if (resultCode != RESULT_OK) coordinator.cancelRequest()
        bindAccess(readState())
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onRetainNonConfigurationInstance(): Any? = coordinator

    override fun onDestroy() {
        coordinator.detach(observer)
        if (!isChangingConfigurations) coordinator.cancelRequest()
        super.onDestroy()
    }

    private companion object {
        const val REQUEST_CODE = 0x4e50
        const val PERMISSION_CODE = 0x4e51
        const val READ_ERROR = "read"
    }
}
