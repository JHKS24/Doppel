package local.androidrelay.companion.product

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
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
import local.androidrelay.companion.product.send.FolderChoice
import local.androidrelay.companion.sharing.RecentFileAccess
import local.androidrelay.companion.sharing.RecentShareCatalog

internal class PermissionRequestFront(private val activity: Activity) {
    private val arrivals = PermissionRequestArrivals()
    private val listener: (List<PermissionRequestRecord>) -> Unit = { rows ->
        arrivals.next(rows)?.let { activity.startActivity(ProductPermissionRequestActivity.askIntent(activity, it)) }
    }

    fun resume() {
        arrivals.restart()
        MacRequestNotice.inFront = true
        PhonePermissionRequests.addListener(listener)
    }

    fun pause() {
        MacRequestNotice.inFront = false
        PhonePermissionRequests.removeListener(listener)
    }
}

class ProductPermissionRequestActivity : local.androidrelay.companion.LocalizedActivity() {
    private lateinit var ui: ProductComponents
    private lateinit var permissions: ProductPermissions
    private lateinit var incomingList: LinearLayout
    private lateinit var outgoingList: LinearLayout
    private var incoming: List<PermissionRequestRecord> = emptyList()
    private var outgoing: PermissionRequestRecord? = null
    private var macTakesRequests = false
    private var macState = MacControlUiState()
    private val macStateListener: (MacControlUiState) -> Unit = { state ->
        val old = macState
        macState = state
        if (old.connectionToken != state.connectionToken || old.pairingID != state.pairingID || old.connected != state.connected ||
            old.supported != state.supported || old.permissionStateSupported != state.permissionStateSupported ||
            old.accessibilityGranted != state.accessibilityGranted || old.screenRecordingGranted != state.screenRecordingGranted) renderOutgoing()
    }
    private var focus: PermissionRequestContinuation? = null
    private var focusProblem = false
    private lateinit var fileAccess: ProductFileAccess
    private val main = Handler(Looper.getMainLooper())
    private val arrivals = PermissionRequestArrivals()
    private var asked: String? = null
    private var openedByRequest = false
    private var inFront = false
    private var continuing = false
    private val close = Runnable { if (answered() && hasWindowFocus()) finish() }
    private val decisions = IncomingPermissionDecisions(
        currentFlow = { permissions.currentFlow },
        approve = { ticket ->
            PhonePermissionRequests.approve(ticket, this, permissions, { openFiles(ticket) }) { feature -> revealFeature(feature, ticket) }
        },
        continueAttempt = { ticket ->
            PhonePermissionRequests.continueLocalAttempt(ticket, this, permissions, { openFiles(ticket) }) { feature -> revealFeature(feature, ticket) }
        },
        deny = { PhonePermissionRequests.deny(it) },
        cancel = { PhonePermissionRequests.cancel(it) },
        complete = { PhonePermissionRequests.completeLocalAttempt(it) },
    )
    private val incomingListener: (List<PermissionRequestRecord>) -> Unit = { rows ->
        incoming = rows
        decisions.update(rows)
        renderIncoming()
        answer()
    }
    private val outgoingListener: (PermissionRequestRecord?) -> Unit = { record ->
        val supported = MacPermissionRequests.supported
        if (record != outgoing || supported != macTakesRequests) {
            outgoing = record
            macTakesRequests = supported
            renderOutgoing()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        permissions = ProductPermissions(this) { renderIncoming() }
        permissions.flowEnded = { flow -> decisions.localFlowFinished(flow) }
        fileAccess = ProductFileAccess(this, ProductSettings(this), FILE_FOLDER, ALL_FILES_ACCESS,
            { RecentShareCatalog.fileAccess(this) == RecentFileAccess.PERMISSION_REQUIRED },
            { FileAccessPresentation.appliesAllFiles(explicitChoice = true, granted = RecentShareCatalog.hasAllFilesAccess()) },
            ::applyAllFilesChoice) { ui.toast(it) }
        fileAccess.allFilesChoicePending = savedInstanceState?.getBoolean(FILES_PENDING) == true
        savedInstanceState?.getString(FILES_TICKET)?.let(decisions::settingsOpened)
        if (savedInstanceState == null) asked = intent.getStringExtra(ASKED)
        openedByRequest = asked != null || savedInstanceState?.getBoolean(ASKED) == true
        focus = PermissionRequestContinuation.read { savedInstanceState?.getString(it) }
            ?: PermissionRequestContinuation.read { intent.getStringExtra(it) }
        incomingList = ui.column()
        outgoingList = ui.column()
        val body = ui.column().apply {
            addView(ui.sectionCaption(UiText.text("이 폰에 온 요청")).apply { setPadding(paddingLeft, 0, paddingRight, paddingBottom) })
            addView(incomingList)
            addView(ui.sectionCaption(UiText.text("기본 Mac에 권한 요청")))
            addView(outgoingList)
            addView(ui.note(UiText.text("허용은 요청을 받은 기기에서 직접 해요.")))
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
        inFront = true
        decisions.resumed()
        MacRequestNotice.inFront = true
        arrivals.returned(continuing, incoming)
        continuing = false
        answer()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) closeWhenAnswered()
    }

    override fun onPause() {
        inFront = false
        continuing = decisions.opening
        MacRequestNotice.inFront = false
        MacControlClient.removeListener(macStateListener)
        macState = MacControlUiState()
        super.onPause()
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, names, results)
        permissions.onRequestPermissionsResult(code)
        PhonePermissionRequests.resume()
    }

    @Deprecated("Dependency-free activity result adapter")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code, result, data)
        when (code) {
            ALL_FILES_ACCESS -> {
                val chosen = fileAccess.allFilesChoicePending
                fileAccess.allFilesChoicePending = false
                if (FileAccessPresentation.appliesAllFiles(chosen, RecentShareCatalog.hasAllFilesAccess())) applyAllFilesChoice()
            }
            FILE_FOLDER -> if (result == RESULT_OK && data != null) {
                FolderChoice.take(this, ProductSettings(this), data)?.let { ui.toast(it) }
                PhonePermissionRequests.resume()
                ProductSignals.changed()
            }
            else -> return
        }
        decisions.settingsClosed()
    }

    override fun onSaveInstanceState(out: Bundle) {
        focus?.write { key, value -> out.putString(key, value) }
        out.putBoolean(ASKED, openedByRequest)
        out.putBoolean(FILES_PENDING, fileAccess.allFilesChoicePending)
        out.putString(FILES_TICKET, decisions.settingsTicket)
        super.onSaveInstanceState(out)
    }

    override fun onDestroy() {
        PhonePermissionRequests.removeListener(incomingListener)
        MacPermissionRequests.removeListener(outgoingListener)
        permissions.flowEnded = null
        main.removeCallbacks(close)
        decisions.detachFlows()
        super.onDestroy()
    }

    private fun answer() {
        if (inFront && !decisions.opening) {
            asked = arrivals.pick(asked, incoming)
            asked?.let { if (decisions.perform(it, PermissionRequestChoice.APPROVE)) { asked = null; renderIncoming() } }
        }
        closeWhenAnswered()
    }

    private fun answered() = openedByRequest && PermissionRequestPresentation.waiting(incoming).isEmpty()

    private fun closeWhenAnswered() {
        main.removeCallbacks(close)
        if (answered()) main.postDelayed(close, CLOSE_DELAY_MILLIS)
    }

    private fun openFiles(ticket: String) {
        val summary = FileAccessPresentation.summary(RecentShareCatalog.fileAccess(this),
            RecentShareCatalog.chosenScope(this), RecentShareCatalog.hasRememberedFolder(this))
        when (FileAccessPresentation.requestStep(summary, Build.VERSION.SDK_INT)) {
            FileRequestStep.FEATURE_PAGE -> revealFeature("files", ticket)
            FileRequestStep.FOLDER -> { decisions.settingsOpened(ticket); fileAccess.chooseRecentFilesFolder() }
            FileRequestStep.ALL_FILES -> { decisions.settingsOpened(ticket); fileAccess.chooseAllFilesScope() }
        }
    }

    private fun applyAllFilesChoice() {
        runCatching { RecentShareCatalog.chooseAllFiles(this) }
            .onFailure { ui.toast(UiText.text("모든 파일 접근을 확인하지 못했어요. 다시 시도해 주세요.")) }
        PhonePermissionRequests.resume()
        ProductSignals.changed()
    }

    private fun peerName(record: PermissionRequestRecord) =
        PermissionRequestPresentation.peerName(record.owner,
            runCatching { RelayConfigurationStore.loadProfiles(this) }.getOrDefault(emptyList()))

    private fun renderIncoming() {
        if (!::incomingList.isInitialized || isFinishing) return
        incomingList.removeAllViews()
        val pairingID = RelayConfigurationStore.load(this)?.pairingID
        var rows = PermissionRequestPresentation.listed(incoming)
        focus?.let { continued ->
            when (continued.state(incoming, pairingID)) {
                PermissionRequestContinuation.State.CURRENT -> {
                    val record = incoming.first { it.ticket == continued.ticket }
                    rows = listOf(record) + rows.filter { it.ticket != record.ticket }
                    incomingList.addView(notice(UiText.text("설정에서 돌아왔어요. ‘이어서 진행’을 누르면 Android 권한 화면을 다시 열어요. 허용하면 자동으로 확인되고, 허용하지 않고 돌아왔다면 ‘설정을 마쳤어요’를 눌러 주세요.")))
                }
                PermissionRequestContinuation.State.FINISHED -> focus = null
                PermissionRequestContinuation.State.INVALID -> { focus = null; focusProblem = true }
            }
        }
        if (focusProblem) incomingList.addView(notice(UiText.text("이어서 할 요청이 끝났거나 다른 Mac 연결의 요청이에요. 아래 현재 요청을 확인해 주세요.")))
        if (rows.isEmpty()) {
            incomingList.addView(ui.panel(ui.row(UiText.text("받은 권한 요청이 없어요."))))
            return
        }
        rows.forEach { record ->
            val model = PermissionRequestRowModel.of(record, PermissionRequestDirection.INCOMING, peerName(record))
            incomingList.addView(card(model, decisions.choices(record, focus, pairingID)) { choice ->
                when (choice) {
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
        val supported = MacPermissionRequests.supported
        val requestable = OutgoingPermissionDecisions.canRequest(supported, current)
        outgoingList.addView(ui.panel().apply {
            PermissionRequestPresentation.macCategories.forEachIndexed { index, category ->
                val granted = CurrentPermissionPresentation.macGrant(category, macState, pairingID)
                val name = PermissionRequestPresentation.title(category)
                addView(ui.stateRow(name, ProductState.permission(granted), if (!requestable || granted == true) null
                    else ui.smallButton(UiText.text("요청")) { request(category) }.apply { contentDescription = UiText.format("{0} 권한 요청", name) }))
            }
        })
        outgoingList.addView(ui.link(UiText.text("현재 Mac 권한 다시 확인")) {
            if (macState.connected) MacControlClient.requestState(refreshPermissions = true)
            else ui.toast(UiText.text("지금은 다시 확인할 수 없어요. 연결 상태를 확인해 주세요."))
        })
        PermissionRequestPresentation.requestNote(supported, macState.connected)?.let { outgoingList.addView(ui.note(it)) }
        if (current != null) {
            outgoingList.addView(ui.sectionCaption(UiText.text("최근 권한 요청 기록")))
            val model = PermissionRequestRowModel.of(current, PermissionRequestDirection.OUTGOING,
                peerName(current))
            outgoingList.addView(card(model, PermissionRequestPresentation.choices(current.snapshot.status, PermissionRequestDirection.OUTGOING)) {
                OutgoingPermissionDecisions.cancel(outgoing, model.ticket) { MacPermissionRequests.cancel() }
            })
        }
    }

    private fun notice(text: String) = ui.note(text)

    private fun request(category: PermissionCategory) {
        if (!OutgoingPermissionDecisions.canRequest(MacPermissionRequests.supported, outgoing)) return
        if (CurrentPermissionPresentation.macGrant(category, macState, RelayConfigurationStore.load(this)?.pairingID) == true) return
        MacPermissionRequests.request(category)
    }

    private fun card(model: PermissionRequestRowModel, choices: List<PermissionRequestChoice>,
                     act: (PermissionRequestChoice) -> Unit): View = ui.panel().apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = ui.theme.dp(12) }
        val incoming = model.direction == PermissionRequestDirection.INCOMING
        addView(ui.row(model.permission).apply {
            showDetail(model.statusText, if (model.status.pending) ui.theme.warning else ui.theme.secondary)
            contentDescription = model.permission + "\n" + model.summary
        })
        addView(if (incoming) ui.valueRow(UiText.text("요청한 기기"), model.requester) else ui.valueRow(UiText.text("대상 기기"), model.target))
        if (incoming) addView(ui.stateRow(UiText.text("이 폰의 현재 권한"),
            ProductState.permission(PhonePermissionRequests.currentPermissionGranted(this@ProductPermissionRequestActivity, model.category))))
        if (model.detail.isEmpty() && choices.isEmpty()) return@apply
        addView(ui.column().apply {
            setPadding(ui.theme.dp(18), ui.theme.dp(12), ui.theme.dp(14), ui.theme.dp(14))
            if (model.detail.isNotEmpty()) addView(ui.caption(model.detail))
            if (choices.isNotEmpty()) addView(ui.actionRow(*choices.map { choice ->
                val title = PermissionRequestPresentation.choiceTitle(choice)
                (if (choice.primary) ui.mainButton(title) { act(choice) } else ui.ghostButton(title) { act(choice) })
                    .apply { contentDescription = model.permission + ", " + title }
            }.toTypedArray()), LinearLayout.LayoutParams(-1, -2).apply { if (model.detail.isNotEmpty()) topMargin = ui.theme.dp(12) })
        })
    }

    private fun revealFeature(feature: String, ticket: String) {
        val record = incoming.firstOrNull { it.ticket == ticket } ?: return
        val continuation = PermissionRequestContinuation.from(record, feature) ?: return
        startActivity(revealIntent(this, continuation))
    }

    companion object {
        const val ACTION_REVEAL_FEATURE = "local.androidrelay.action.REVEAL_PERMISSION_FEATURE"

        private const val ASKED = "permissionRequestAsked"
        private const val FILES_PENDING = "allFilesChoicePending"
        private const val FILES_TICKET = "filesRequestTicket"
        private const val FILE_FOLDER = 912
        private const val ALL_FILES_ACCESS = 914
        private const val CLOSE_DELAY_MILLIS = 1_500L

        fun intent(context: Context) = Intent(context, ProductPermissionRequestActivity::class.java)

        internal fun askIntent(context: Context, ticket: String) = intent(context).putExtra(ASKED, ticket)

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
