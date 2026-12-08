package local.androidrelay.companion.product

import android.app.Dialog
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.MainActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.permissions.MacPermissionRequests
import local.androidrelay.companion.permissions.PermissionCategory
import local.androidrelay.companion.permissions.PermissionRequestRecord
import local.androidrelay.companion.permissions.PermissionRequestStatus
import local.androidrelay.companion.permissions.PhonePermissionRequests
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlUiState

class ProductPermissionRequestActivity : local.androidrelay.companion.LocalizedActivity() {
    private lateinit var ui: ProductComponents
    private lateinit var permissions: ProductPermissions
    private lateinit var incomingList: LinearLayout
    private lateinit var outgoingList: LinearLayout
    private var incoming: List<PermissionRequestRecord> = emptyList()
    private var outgoing: PermissionRequestRecord? = null
    private var macState = MacControlUiState()
    private val macStateListener: (MacControlUiState) -> Unit = { state -> macState = state; renderOutgoing() }
    private var confirmation: Dialog? = null
    private var confirmationTicket: String? = null
    private var focus: PermissionRequestContinuation? = null
    private var focusProblem = false
    private val decisions = IncomingPermissionDecisions(
        currentFlow = { permissions.currentFlow },
        approve = { ticket ->
            PhonePermissionRequests.approve(ticket, this, permissions) { feature -> revealFeature(feature, ticket) }
        },
        continueAttempt = { ticket ->
            PhonePermissionRequests.continueLocalAttempt(ticket, this, permissions) { feature -> revealFeature(feature, ticket) }
        },
        deny = { PhonePermissionRequests.deny(it) },
        cancel = { PhonePermissionRequests.cancel(it) },
        complete = { PhonePermissionRequests.completeLocalAttempt(it) },
    )
    private val incomingListener: (List<PermissionRequestRecord>) -> Unit = { rows ->
        incoming = rows
        decisions.update(rows)
        confirmationTicket?.let { ticket ->
            if (rows.none { it.ticket == ticket && it.snapshot.status == PermissionRequestStatus.PENDING }) closeConfirmation()
        }
        renderIncoming()
    }
    private val outgoingListener: (PermissionRequestRecord?) -> Unit = { record -> outgoing = record; renderOutgoing() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        permissions = ProductPermissions(this) { renderIncoming() }
        permissions.flowEnded = { flow -> decisions.localFlowFinished(flow) }
        focus = PermissionRequestContinuation.read { savedInstanceState?.getString(it) }
            ?: PermissionRequestContinuation.read { intent.getStringExtra(it) }
        incomingList = ui.column()
        outgoingList = ui.column()
        val body = ui.column().apply {
            setPadding(theme.dp(theme.gutter), theme.dp(4), theme.dp(theme.gutter), theme.dp(24))
            addView(ui.sectionCaption(UiText.text("이 휴대폰에 온 요청")))
            addView(incomingList)
            addView(ui.sectionCaption(UiText.text("Mac에 권한 요청")))
            addView(outgoingList)
            addView(ui.caption(UiText.text("요청을 받은 기기에서 직접 승인하고 시스템 확인까지 마쳐야 허용돼요. 이 앱이 권한을 대신 켜지 않아요.")).apply {
                setPadding(theme.dp(8), theme.dp(10), theme.dp(8), 0)
            })
        }
        setContentView(ProductScreens.frame(this, ui, UiText.text("권한 요청"), body))
        findViewById<View>(android.R.id.content).requestApplyInsets()
        PhonePermissionRequests.addListener(incomingListener)
        MacPermissionRequests.addListener(outgoingListener)
    }

    override fun onResume() {
        super.onResume()
        permissions.resume()
        PhonePermissionRequests.resume()
        MacControlClient.addListener(macStateListener)
        MacControlClient.requestState(refreshPermissions = true)
        renderOutgoing()
    }

    override fun onPause() {
        MacControlClient.removeListener(macStateListener)
        macState = MacControlUiState()
        super.onPause()
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, names, results)
        permissions.onRequestPermissionsResult(code)
        PhonePermissionRequests.resume()
    }

    override fun onSaveInstanceState(out: Bundle) {
        focus?.write { key, value -> out.putString(key, value) }
        super.onSaveInstanceState(out)
    }

    override fun onDestroy() {
        PhonePermissionRequests.removeListener(incomingListener)
        MacPermissionRequests.removeListener(outgoingListener)
        permissions.flowEnded = null
        decisions.detachFlows()
        closeConfirmation()
        super.onDestroy()
    }

    private fun peerName(record: PermissionRequestRecord) =
        PermissionRequestPresentation.peerName(record.owner,
            runCatching { RelayConfigurationStore.loadProfiles(this) }.getOrDefault(emptyList()))

    private fun renderIncoming() {
        if (!::incomingList.isInitialized || isFinishing) return
        incomingList.removeAllViews()
        val pairingID = RelayConfigurationStore.load(this)?.pairingID
        var rows = incoming.takeLast(PermissionRequestPresentation.VISIBLE_RECORDS).asReversed()
        focus?.let { continued ->
            when (continued.state(incoming, pairingID)) {
                PermissionRequestContinuation.State.CURRENT -> {
                    val record = incoming.first { it.ticket == continued.ticket }
                    rows = listOf(record) + rows.filter { it.ticket != record.ticket }
                    incomingList.addView(notice(UiText.text("설정에서 돌아왔어요. ‘이어서 진행’을 누르면 Android 권한 화면을 다시 열어요. 허용하면 자동으로 확인되고, 허용하지 않았다면 ‘설정을 마쳤어요’를 눌러 주세요.")))
                }
                PermissionRequestContinuation.State.FINISHED -> focus = null
                PermissionRequestContinuation.State.INVALID -> { focus = null; focusProblem = true }
            }
        }
        if (focusProblem) incomingList.addView(notice(UiText.text("이어서 할 요청이 끝났거나 다른 Mac 연결의 요청이에요. 아래 현재 요청을 확인해 주세요.")))
        if (rows.isEmpty()) {
            incomingList.addView(ui.group(null, ui.settingsRow("permissions", UiText.text("받은 권한 요청이 없어요."), "")))
            return
        }
        rows.forEach { record ->
            val model = PermissionRequestRowModel.of(record, PermissionRequestDirection.INCOMING, peerName(record))
            incomingList.addView(card(model, decisions.choices(record, focus, pairingID)) { choice ->
                when (choice) {
                    PermissionRequestChoice.APPROVE -> confirmApproval(model)
                    PermissionRequestChoice.CONTINUE -> continueFocused(model.ticket)
                    else -> if (decisions.perform(model.ticket, choice)) renderIncoming()
                }
            })
        }
    }

    private fun continueFocused(ticket: String) {
        val continuation = focus?.takeIf { it.ticket == ticket } ?: return
        PhonePermissionRequests.resume()
        if (decisions.continueRequest(continuation, RelayConfigurationStore.load(this)?.pairingID)) renderIncoming()
    }

    private fun renderOutgoing() {
        if (!::outgoingList.isInitialized || isFinishing) return
        outgoingList.removeAllViews()
        val current = outgoing
        val pairingID = RelayConfigurationStore.load(this)?.pairingID
        val requestable = OutgoingPermissionDecisions.canRequest(MacPermissionRequests.supported, current)
        outgoingList.addView(ui.sectionCaption(UiText.text("현재 기본 Mac의 권한")))
        outgoingList.addView(ui.settingsGroup().apply {
            PermissionRequestPresentation.macCategories.forEachIndexed { index, category ->
                if (index > 0) addView(ui.groupDivider())
                val granted = CurrentPermissionPresentation.macGrant(category, macState, pairingID)
                addView(ui.enabled(ui.settingsRow("permissions", PermissionRequestPresentation.title(category),
                    CurrentPermissionPresentation.label(granted), action = { request(category) }), requestable && granted != true))
            }
        })
        outgoingList.addView(ui.action(UiText.text("현재 Mac 권한 다시 확인")) {
            MacControlClient.requestState(refreshPermissions = true)
        })
        outgoingList.addView(notice(UiText.text("아래는 일회성 권한 요청의 이력이에요. 요청 취소나 만료는 운영체제 권한을 취소하지 않아요.")))
        if (!MacPermissionRequests.supported) {
            outgoingList.addView(ui.caption(UiText.text("연결된 Mac이 권한 요청을 지원하지 않거나 연결되어 있지 않아요.")).apply {
                setPadding(ui.theme.dp(8), ui.theme.dp(10), ui.theme.dp(8), 0)
            })
        }
        if (current != null) {
            outgoingList.addView(ui.sectionCaption(UiText.text("최근 권한 요청 이력")))
            val model = PermissionRequestRowModel.of(current, PermissionRequestDirection.OUTGOING,
                peerName(current))
            outgoingList.addView(card(model, PermissionRequestPresentation.choices(current.snapshot.status, PermissionRequestDirection.OUTGOING)) {
                OutgoingPermissionDecisions.cancel(outgoing, model.ticket) { MacPermissionRequests.cancel() }
            }.apply { (layoutParams as? LinearLayout.LayoutParams)?.topMargin = ui.theme.dp(12) })
        }
    }

    private fun notice(text: String) = ui.caption(text).apply {
        setPadding(ui.theme.dp(8), 0, ui.theme.dp(8), ui.theme.dp(10))
    }

    private fun request(category: PermissionCategory) {
        if (!OutgoingPermissionDecisions.canRequest(MacPermissionRequests.supported, outgoing)) return
        if (CurrentPermissionPresentation.macGrant(category, macState, RelayConfigurationStore.load(this)?.pairingID) == true) return
        MacPermissionRequests.request(category)
    }

    private fun card(model: PermissionRequestRowModel, choices: List<PermissionRequestChoice>,
                     act: (PermissionRequestChoice) -> Unit): View = ui.settingsGroup().apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = ui.theme.dp(12) }
        if (model.direction == PermissionRequestDirection.INCOMING) {
            addView(ui.settingsRow("permissions", UiText.text("이 휴대폰의 현재 권한"),
                CurrentPermissionPresentation.label(PhonePermissionRequests.currentPermissionGranted(this@ProductPermissionRequestActivity,
                    model.category))))
            addView(ui.groupDivider())
        }
        addView(ui.settingsRow("permissions", model.permission, model.summary).apply {
            contentDescription = model.permission + "\n" + model.summary
        })
        if (model.detail.isNotEmpty()) addView(ui.caption(model.detail).apply {
            setPadding(ui.theme.dp(8), 0, ui.theme.dp(8), ui.theme.dp(10))
        })
        if (choices.isNotEmpty()) addView(ui.actionRow(*choices.map { choice ->
            val title = PermissionRequestPresentation.choiceTitle(choice)
            ui.action(title, if (choice.primary) ProductDialogAction.Role.PRIMARY else ProductDialogAction.Role.SECONDARY) { act(choice) }
                .apply { contentDescription = model.permission + ", " + title }
        }.toTypedArray()), LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = ui.theme.dp(8) })
    }

    private fun confirmApproval(model: PermissionRequestRowModel) {
        closeConfirmation()
        confirmationTicket = model.ticket
        confirmation = ui.message(UiText.text("이 권한 요청을 승인할까요?"),
            model.summary + "\n\n" + model.detail,
            listOf(
                ProductDialogAction(UiText.text("취소")) { confirmationTicket = null },
                ProductDialogAction(PermissionRequestPresentation.choiceTitle(PermissionRequestChoice.APPROVE), ProductDialogAction.Role.PRIMARY) {
                    val ticket = confirmationTicket
                    confirmationTicket = null
                    val now = incoming.firstOrNull { it.ticket == model.ticket }?.let { record ->
                        PermissionRequestRowModel.of(record, PermissionRequestDirection.INCOMING,
                            peerName(record))
                    }
                    if (ticket == model.ticket && now == model && decisions.perform(model.ticket, PermissionRequestChoice.APPROVE)) renderIncoming()
                },
            ),
        ) { confirmationTicket = null }
    }

    private fun closeConfirmation() {
        confirmationTicket = null
        confirmation?.takeIf { it.isShowing }?.dismiss()
        confirmation = null
    }

    private fun revealFeature(feature: String, ticket: String) {
        val record = incoming.firstOrNull { it.ticket == ticket } ?: return
        val continuation = PermissionRequestContinuation.from(record, feature) ?: return
        startActivity(revealIntent(this, continuation))
    }

    companion object {
        const val ACTION_REVEAL_FEATURE = "local.androidrelay.action.REVEAL_PERMISSION_FEATURE"

        fun intent(context: Context) = Intent(context, ProductPermissionRequestActivity::class.java)

        internal fun continueIntent(context: Context, continuation: PermissionRequestContinuation) =
            intent(context).also { target -> continuation.write { key, value -> target.putExtra(key, value) } }

        internal fun revealIntent(context: Context, continuation: PermissionRequestContinuation) =
            Intent(context, MainActivity::class.java).setAction(ACTION_REVEAL_FEATURE)
                .also { target -> continuation.write { key, value -> target.putExtra(key, value) } }
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)

        internal fun consumeReveal(intent: Intent, reveal: (PermissionRequestContinuation) -> Unit): Boolean {
            if (intent.action != ACTION_REVEAL_FEATURE) return false
            val continuation = PermissionRequestContinuation.read { intent.getStringExtra(it) }
            intent.action = null
            continuation?.let(reveal)
            return true
        }
    }
}
