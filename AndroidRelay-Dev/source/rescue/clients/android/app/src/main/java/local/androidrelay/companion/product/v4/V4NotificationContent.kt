package local.androidrelay.companion.product.v4

import android.content.Intent
import android.content.IntentSender
import android.view.View
import local.androidrelay.companion.UiText
import local.androidrelay.companion.notifications.NotificationSensitiveAccess
import local.androidrelay.companion.product.NotificationAccessCoordinator
import local.androidrelay.companion.product.NotificationAccessPresentation
import local.androidrelay.companion.product.ProductNotificationPrivacyActivity
import local.androidrelay.companion.product.ProductRow
import local.androidrelay.companion.relay.RelayConfigurationStore

internal class V4NotificationContent(private val host: V4PageHost) : NotificationAccessCoordinator.Observer {
    private val ui = host.ui
    private val coordinator = NotificationAccessCoordinator(host.activity)
    private var applying = false
    private var known = false
    private val hide = ui.switchRow(UiText.text("민감한 알림 내용 숨기기"), true) { if (!applying) coordinator.setHidden(it) }

    private val panel = ui.panel(
        hide,
        host.live({ NotificationAccessPresentation.read(host.activity) }) { state ->
            val open = { host.activity.startActivity(Intent(host.activity, ProductNotificationPrivacyActivity::class.java)) }
            val title = UiText.text("Android에서 민감한 알림 허용")
            NotificationAccessPresentation.message(state)?.let { ui.row(title, it, action = open) }
                ?: ui.stateRow(title, NotificationAccessPresentation.permission(state), action = open)
        },
        pause(),
    )

    val view: View = ui.column().apply {
        addView(panel)
        addView(host.live({
            val saved = runCatching { RelayConfigurationStore.loadProfiles(host.activity).size }.getOrDefault(0)
            NotificationAccessPresentation.otherMacsNote(saved)
        }) { note ->
            ui.note(note.orEmpty()).apply { visibility = if (note == null) View.GONE else View.VISIBLE }
        })
    }

    init {
        privacy(null, true, false)
        host.follow(::describe)
        view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(attached: View) {
                coordinator.attach(this@V4NotificationContent)
                coordinator.refreshPrivacy()
            }
            override fun onViewDetachedFromWindow(detached: View) { coordinator.detach(this@V4NotificationContent) }
        })
    }

    private fun pause(): View {
        lateinit var row: ProductRow
        row = ui.switchRow(UiText.text("모바일 데이터에서는 알림 멈춤"), host.settings.pauseNotificationsOnCellular,
            UiText.text("Wi-Fi에 연결되면 다시 보내요")) {
            if (!host.settings.setPauseNotificationsOnCellular(it)) {
                row.toggle?.isChecked = host.settings.pauseNotificationsOnCellular
                ui.toast(UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."))
            }
        }
        host.follow { row.toggle?.isChecked = host.settings.pauseNotificationsOnCellular }
        return row
    }

    private fun describe() {
        if (known) hide.showDetail(UiText.text(when {
            NotificationSensitiveAccess.withholds(host.activity) -> "이 Mac에는 아직 허용하지 않아 꺼도 숨겨요"
            hide.toggle?.isChecked == true -> "앱이 잠금 화면에서 숨기는 내용은 Mac에도 보내지 않아요"
            else -> "알림 내용을 그대로 Mac에 보내요"
        }))
    }

    override fun privacy(value: Boolean?, busy: Boolean, saveFailed: Boolean) {
        val usable = value != null && !busy
        known = usable && !saveFailed
        applying = true
        try {
            hide.toggle?.isChecked = value ?: true
            hide.toggle?.isEnabled = usable
            hide.usable(usable || busy)
            hide.isEnabled = usable
        } finally { applying = false }
        val theme = ui.theme
        when {
            busy -> Unit
            value == null -> hide.showDetail(UiText.text("설정을 읽지 못했어요. 숨김으로 표시해요"), theme.warning)
            saveFailed -> hide.showDetail(UiText.text("저장하지 못했어요. 다시 시도해 주세요."), theme.warning)
            else -> describe()
        }
    }

    override fun state(state: NotificationSensitiveAccess.State) = Unit
    override fun launch(sender: IntentSender) = Unit
    override fun failed() = Unit
}
