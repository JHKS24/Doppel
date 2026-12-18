package local.androidrelay.companion.product.v4

import local.androidrelay.companion.product.*

import local.androidrelay.companion.AppAppearance
import local.androidrelay.companion.UiText

import android.app.Activity
import android.app.Dialog
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.text.InputFilter
import android.util.Size
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.adb.ConnectionDebugging
import local.androidrelay.companion.adb.ConnectionDebuggingPolicy
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayPairingProfile
import local.androidrelay.companion.relay.RelayRuntimeState
import local.androidrelay.companion.sharing.OutgoingFileStore
import local.androidrelay.companion.sharing.ShareFileProblems
import java.util.concurrent.Executors

private const val DELIVERY_WAIT_MS = 10 * 60_000L

private const val PHOTO_SLOTS = 5

internal class V4Shell(
    private val activity: Activity,
    private val settings: ProductSettings,
    private val callbacks: UiShellCallbacks,
    savedTrail: String?,
) : ProductUiShell {
    private val theme = ProductTheme(activity, V4Colors.accent(V4Colors.preset(settings.prefs),
        activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK == android.content.res.Configuration.UI_MODE_NIGHT_YES))
    private val ui = ProductComponents(activity, theme).also { it.workspace = true }
    private val palette = V4Palette(theme)
    private val pages = ProductPages(activity, settings, ui)
    private val back = V4BackStack.restore(savedTrail)
    private val root = V4Root(activity)
    override val rootView: View get() = root
    override val column: LinearLayout get() = root.column
    private val snackbar = V4Snackbar(root.overlay, theme)
    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()

    private val bar = V4ConnectionBarView(activity, theme, palette, onOpen = { showMacSheet() }, onButton = ::runConnection)
    private val tabs = V4TabBar(activity, theme, palette) { selectTab(it) }

    private var scroll: ScrollView? = null
    private var renderedKey: String? = null
    private val refreshers = ArrayList<() -> Unit>()
    private var macSheet: Dialog? = null
    private var macSheetRefresh: (() -> Unit)? = null
    private var macSheetSnackbar: V4Snackbar? = null
    private val selectedPhotos = LinkedHashSet<Uri>()
    private val selectionMarks = ArrayList<() -> Unit>()
    private var sendReserve = 0
    private var sendControlsUpdate: (() -> Unit)? = null
    private var delivery: V4PhotoDelivery? = null
    private var deliveryStore: OutgoingFileStore? = null
    private val deliverySignalQueued = java.util.concurrent.atomic.AtomicBoolean()
    private val deliverySignal: () -> Unit = {
        if (deliverySignalQueued.compareAndSet(false, true)) handler.post { deliverySignalQueued.set(false); deliveryWatch.signal() }
    }
    private val deliveryWatch = V4DeliveryWatch(
        subscribe = { ProductSignals.addTransferListener(deliverySignal) },
        unsubscribe = { ProductSignals.removeTransferListener(deliverySignal) },
        check = { checkDelivery() },
    )
    private val screenWork = V4ScreenWork()
    private val photoGate = V4PhotoBatches.gate
    private val photoResult: (V4PhotoBatches.Finished) -> Boolean = { done -> showPhotoResult(done) }
    private var pendingPermission: String? = null

    private val helperSheet = V4HelperSheet(activity, ui, palette) { page -> navigate(V4Destinations.settings(page)) }
    private val helperPages = V4HelperPages(activity, ui, palette, label = { label(it) }, group = { group(it) },
        open = { navigate(V4Destinations.settings(it)) }, snack = { snack(it) })
    private var helperWatch: (() -> Unit)? = null
    private var shellApproval: Dialog? = null
    private var shellApprovalId: String? = null
    private var runPause: Dialog? = null
    private var runPauseId: String? = null
    private var keyOffer: Dialog? = null
    private var keyOfferId: String? = null
    private var planNotice: Dialog? = null

    init {
        root.setBackgroundColor(palette.page)
        ProductInsets.apply(activity, root)
        snackbar.bottomOffset = { tabs.height + theme.dp(8) }
    }

    override val showsFeatures: Boolean get() =
        V4Destinations.tabOf(back.current) == V4Tab.FEATURES

    override val showsMac: Boolean get() = macSheet?.isShowing == true

    override fun save(out: Bundle) { out.putString("proposalTrail", back.save()) }

    override fun snack(message: String, action: String?, run: (() -> Unit)?) {
        val target = macSheetSnackbar?.takeIf { macSheet?.isShowing == true } ?: snackbar
        if (action == null && run == null && HelperWords.looksLikeFailure(message)) {
            target.show(message, UiText.text("왜 안 돼요?")) { helperSheet.show(HelperOrigin.Problem(message)) }
        } else target.show(message, action, run)
    }

    private val barTick: Runnable = Runnable { if (!activity.isFinishing && barSubscription.active) { updateBar(); macSheetRefresh?.invoke() } }
    private val connectionRefresh: Runnable = Runnable { if (!activity.isFinishing && barSubscription.active) refresh() }
    private val connectionSignal: () -> Unit = { handler.removeCallbacks(connectionRefresh); handler.post(connectionRefresh) }
    private val barSubscription: V4BarSubscription = V4BarSubscription(
        subscribe = { ProductSignals.addListener(connectionSignal); ProductSignals.addLocalListener(connectionSignal) },
        unsubscribe = { ProductSignals.removeListener(connectionSignal); ProductSignals.removeLocalListener(connectionSignal) },
        cancelTick = { handler.removeCallbacks(barTick); handler.removeCallbacks(connectionRefresh) },
        refresh = { refresh() },
    )
    init {
        barSubscription.start()
        readStorageFor(back.current)
    }

    private fun readStorageFor(destination: String) {
        if (V4Destinations.settingsOf(destination) in setOf("storage", "monitor") || destination == V4Destinations.feature("files"))
            ProductStorageModel.refresh(activity)
    }

    override fun pause() { barSubscription.pause(); watchHelper(false); V4PhotoBatches.stopListening(photoResult) }
    override fun resume() {
        barSubscription.resume(); watchHelper(true); V4PhotoBatches.listen(photoResult)
        if (resumedBefore && showsFeatures) render(force = true)
        resumedBefore = true
    }
    private var resumedBefore = false

    override fun destroy() {
        barSubscription.pause()
        watchHelper(false)
        helperSheet.dismiss()
        shellApproval?.dismiss()
        runPause?.dismiss()
        keyOffer?.dismiss()
        planNotice?.dismiss()
        snackbar.hide()
        macSheet?.dismiss()
        V4PhotoBatches.stopListening(photoResult)
        endDelivery()
        screenWork.begin()
        worker.shutdown()
    }

    override fun open(target: String, askPermission: Boolean) {
        when (val route = V4Route.resolve(target)) {
            V4Route.MacSheet -> showMacSheet()
            is V4Route.Page -> {
                pendingPermission = if (askPermission) target.removePrefix("f:") else null
                navigate(route.destination)
            }
        }
    }

    private fun navigate(destination: String) {
        val tab = V4Tab.of(destination)
        if (tab != null) back.selectTab(tab) else back.open(destination)
        readStorageFor(destination)
        render(force = true)
    }

    private fun selectTab(tab: V4Tab) {
        pendingPermission = null
        back.selectTab(tab)
        render(force = true)
    }

    override fun onBack(): Boolean {
        if (back.back() == null) return false
        pendingPermission = null
        render(force = true)
        return true
    }

    override fun refresh() {
        refreshers.forEach { it() }
        updateBar()
        macSheetRefresh?.invoke()
    }

    override fun render(force: Boolean) {
        if (activity.isFinishing) return
        val destination = back.current
        val previousScroll = if (renderedKey == destination) scroll?.scrollY ?: 0 else 0
        screenWork.begin()
        refreshers.clear()
        selectionMarks.clear(); sendControlsUpdate = null
        pages.anchors.clear()
        root.column.removeAllViews()
        (bar.parent as? LinearLayout)?.removeView(bar)
        (tabs.parent as? LinearLayout)?.removeView(tabs)
        topBar(destination)?.let { root.column.addView(it) }
        val body = buildPage(destination)
        if (showsFeatures) callbacks.continuationViews().forEachIndexed { index, view -> body.addView(view, index) }
        body.setPadding(theme.dp(theme.gutter), theme.dp(8), theme.dp(theme.gutter),
            if (destination == V4Tab.HOME.id) maxOf(theme.dp(16), sendReserve) else theme.dp(16))
        val page = ScrollView(activity).apply {
            isFillViewport = true
            isVerticalScrollBarEnabled = false
            addView(body)
        }
        scroll = page
        renderedKey = destination
        if (destination == V4Tab.HOME.id) {
            val send = sendBox()
            val margin = theme.dp(8)
            root.column.addView(FrameLayout(activity).apply {
                addView(page, FrameLayout.LayoutParams(-1, -1))
                addView(send, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM).apply {
                    setMargins(theme.dp(16), 0, theme.dp(16), margin)
                })
            }, LinearLayout.LayoutParams(-1, 0, 1f))
            send.addOnLayoutChangeListener { view, _, top, _, bottom, _, _, _, _ ->
                val reserve = bottom - top + margin + theme.dp(16)
                sendReserve = reserve
                if (body.paddingBottom != reserve) view.post { body.setPadding(body.paddingLeft, body.paddingTop, body.paddingRight, reserve) }
            }
        } else root.column.addView(page, LinearLayout.LayoutParams(-1, 0, 1f))
        root.column.addView(tabs, LinearLayout.LayoutParams(-1, -2))
        tabs.select(V4Destinations.tabOf(destination))
        updateBar()
        macSheetRefresh?.invoke()
        if (previousScroll > 0) page.post { page.scrollTo(0, previousScroll) }
        pendingPermission?.let { feature ->
            pendingPermission = null
            page.post { callbacks.requestAccess(feature) }
        }
    }

    private fun topBar(destination: String): View? {
        if (V4Tab.of(destination) != null) return null
        val title = screenTitle(destination)
        val helper = V4Destinations.settingsOf(destination)?.let { V4HelperPages.owns(it) } != true
        return LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = theme.dp(56)
            setPadding(theme.dp(4), theme.dp(4), if (helper) theme.dp(4) else theme.dp(theme.gutter), theme.dp(4))
            addView(ui.chevron(back = true, color = theme.label).apply {
                contentDescription = UiText.text("뒤로")
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                isClickable = true; isFocusable = true
                background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
                setOnClickListener { if (!onBack()) activity.finish() }
            }, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
            addView(title(title, 22f), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = theme.dp(4) })
            if (helper) addView(helperButton(destination))
        }
    }

    private fun screenTitle(destination: String): String = V4Tab.of(destination)?.let { UiText.text(it.title) }
        ?: V4Destinations.featureOf(destination)?.let { V4Features.title(it) }
        ?: V4Destinations.settingsOf(destination)?.let {
            UiText.text(V4SettingsLayout.titles[it] ?: V4HelperPages.titles[it] ?: pages.settingsSubTitle(it))
        }
        ?: UiText.text(if (destination == V4Destinations.HOME_EDIT) "홈 구성" else "Mac 조작")

    private fun helperButton(destination: String) = FrameLayout(activity).apply {
        isClickable = true; isFocusable = true
        contentDescription = UiText.text("Dopp에게 묻기")
        tooltipText = contentDescription
        background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
        addView(ProductGlyphView(activity, "helper", theme.label), FrameLayout.LayoutParams(theme.dp(24), theme.dp(24), Gravity.CENTER))
        setOnClickListener { helperSheet.show(HelperOrigin.Screen(destination, screenTitle(destination))) }
        layoutParams = LinearLayout.LayoutParams(theme.dp(48), theme.dp(48))
    }

    private fun watchHelper(on: Boolean) {
        HelperScreenModel.inFront = on
        if (!on) { helperWatch?.invoke(); helperWatch = null; return }
        if (helperWatch != null) return
        helperWatch = HelperScreenModel.observe {
            showShellApproval(it.shellApproval);showRunPause(it.runPause);showKeyOffer(it.keyOffer);showOfferResult(it.keyOfferResult)
            showPlanNotice(it.planNoticePending)
        }
        showShellApproval(HelperScreenModel.state.shellApproval)
        showRunPause(HelperScreenModel.state.runPause)
        openNotifiedCard()
        if (local.androidrelay.companion.product.DoppReminders.openRequested) {
            local.androidrelay.companion.product.DoppReminders.openRequested = false
            V4DoppReminders(activity, palette, sortedTab = local.androidrelay.companion.product.DoppReminders.openSorted).show()
        }
        showKeyOffer(HelperScreenModel.state.keyOffer)
        showOfferResult(HelperScreenModel.state.keyOfferResult)
        showPlanNotice(HelperScreenModel.state.planNoticePending)
    }

    private fun showOfferResult(result: HelperKeyOfferResult?) {
        if (result == null || result.offerId == HelperScreenModel.offerResultSaid || activity.isFinishing) return
        HelperScreenModel.offerResultSaid = result.offerId
        snack(HelperWords.offerOutcome(result.outcome), null, null)
    }

    private fun showPlanNotice(pending: Boolean) {
        if (!pending || planNotice != null || activity.isFinishing) return
        planNotice = helperPages.planNotice { planNotice = null }
    }

    private fun showShellApproval(card: HelperShellApproval?) {
        if (card?.id == shellApprovalId || activity.isFinishing) return
        shellApprovalId = card?.id
        shellApproval?.dismiss()
        shellApproval = card?.let { helperPages.shellApproval(it) }
        if (card != null) V4HelperNotice.clearCard(activity)
    }

    private fun showRunPause(card: HelperPauseCard?) {
        if (card?.id == runPauseId || activity.isFinishing) return
        runPauseId = card?.id
        runPause?.dismiss()
        runPause = card?.let { helperPages.pause(it) }
        if (card != null) V4HelperNotice.clearCard(activity)
    }

    private fun openNotifiedCard() {
        val opened = HelperScreenModel.openedCard ?: return
        HelperScreenModel.openedCard = null
        val state = HelperScreenModel.state
        if (opened.isNotEmpty() && (state.shellApproval?.id == opened || state.runPause?.id == opened)) return
        helperSheet.show(HelperOrigin.Screen(back.current, screenTitle(back.current)))
    }

    private fun showKeyOffer(offer: HelperKeyOffer?) {
        if (offer?.id == keyOfferId || activity.isFinishing) return
        keyOfferId = offer?.id
        keyOffer?.dismiss()
        keyOffer = offer?.let { helperPages.offerKey(it) }
        if (offer != null) V4HelperNotice.clearKeyOffer(activity)
    }

    private fun buildPage(destination: String): LinearLayout {
        V4Destinations.featureOf(destination)?.let { return featurePage(it) }
        V4Destinations.settingsOf(destination)?.let { return settingsSubPage(it) }
        return when (destination) {
            V4Tab.HOME.id -> homePage()
            V4Tab.FEATURES.id -> featuresPage()
            V4Tab.SETTINGS.id -> settingsPage()
            V4Destinations.MAC_CONTROLS -> macControlsPage()
            V4Destinations.HOME_EDIT -> homeLayoutPage()
            else -> homePage()
        }
    }

    private fun title(text: String, size: Float) = TextView(activity).apply {
        this.text = text
        setTextColor(theme.label)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        maxLines = 1
        ellipsize = android.text.TextUtils.TruncateAt.END
    }

    private fun pageHeader(over: String, heading: String, trailing: View? = null) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.BOTTOM
        setPadding(theme.dp(4), theme.dp(8), 0, theme.dp(8))
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            if (over.isNotEmpty()) addView(ui.caption(over))
            addView(title(heading, 22f))
        }, LinearLayout.LayoutParams(0, -2, 1f))
        trailing?.let { addView(it, LinearLayout.LayoutParams(-2, -2).apply { bottomMargin = theme.dp(12) }) }
        addView(helperButton(back.current))
    }

    private fun label(text: String) = TextView(activity).apply {
        this.text = text
        setTextColor(theme.secondary)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        letterSpacing = 0.02f
        setPadding(theme.dp(4), theme.dp(24), theme.dp(4), theme.dp(8))
    }

    private fun card() = ui.column().apply {
        background = theme.rounded(palette.surface, 24)
        setPadding(theme.dp(16), theme.dp(16), theme.dp(16), theme.dp(16))
    }

    private fun pill(text: String, filled: Boolean, danger: Boolean = false, action: () -> Unit) = TextView(activity).apply {
        this.text = text
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        minHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        maxLines = 1
        setPadding(theme.dp(16), 0, theme.dp(16), 0)
        isClickable = true; isFocusable = true
        setTextColor(when { filled -> palette.onFill; danger -> theme.danger; else -> theme.label })
        background = if (filled) theme.ripple(palette.fill, 24, stroke = null)
        else theme.ripple(Color.TRANSPARENT, 24, stroke = if (danger) theme.withAlpha(theme.danger, 110) else theme.divider)
        setOnClickListener { action() }
    }

    private fun tile(glyph: String, text: String, action: () -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        minimumHeight = theme.dp(64)
        setPadding(theme.dp(4), theme.dp(8), theme.dp(4), theme.dp(8))
        isClickable = true; isFocusable = true
        contentDescription = text
        background = theme.ripple(palette.tile, 8, stroke = null)
        setOnClickListener { action() }
        addView(ProductGlyphView(activity, glyph, theme.label), LinearLayout.LayoutParams(theme.dp(24), theme.dp(24)))
        addView(TextView(activity).apply {
            this.text = text
            setTextColor(theme.label)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            maxLines = 1
        }, LinearLayout.LayoutParams(-2, -2).apply { topMargin = theme.dp(4) })
    }

    private fun row(views: List<View>, gap: Int = 8, grid: Boolean = false) =
        ProductEqualRow(activity, gap = theme.dp(gap), lineGap = theme.dp(8), grid = grid).apply {
        views.forEach { addView(it, android.view.ViewGroup.LayoutParams(-1, -2)) }
    }

    private fun gap(height: Int) = View(activity).apply { layoutParams = LinearLayout.LayoutParams(1, theme.dp(height)) }

    private fun group(rows: List<View>) = ui.workspaceGroup().apply {
        background = theme.rounded(palette.surface, 24)
        rows.forEachIndexed { index, view ->
            if (index > 0) addView(ui.groupDivider())
            addView(view)
        }
    }

    private fun connectionFrame(now: Long = System.currentTimeMillis()): ProductConnectionActions.Frame {
        val seen = ProductRuntime.lastMacSeen
        val direct = RelayRuntimeState.isConnected
        val linked = ProductConnectionFreshness.isConnected(true, direct, seen, now)
        val off = settings.offUntil
        return ProductConnectionActions.frame(settings.connectionEnabled, settings.pausedUntil, now, linked, direct, seen,
            off, if (now < off) PhoneOff.noticeText(activity, off) else "")
    }

    private fun barState(): ProductConnectionActions.State = connectionFrame().state

    private fun macName(): String = ProductRuntime.macName.ifBlank { primaryProfile()?.displayName ?: "Mac" }

    private fun updateBar() {
        val frame = connectionFrame()
        bar.show(macName(), frame.state, frame.display.text)
        bar.showBattery(ProductRuntime.macBattery.takeIf { frame.state == ProductConnectionActions.State.CONNECTED })
        handler.removeCallbacks(barTick)
        if (barSubscription.active) V4BarSchedule.delay(frame.nextDelay)?.let { handler.postDelayed(barTick, it) }
    }

    private fun runConnection(action: ProductConnectionActions.Action) {
        val result = runCatching {
            when (action) {
                ProductConnectionActions.Action.PAUSE -> settings.pause()
                ProductConnectionActions.Action.DISCONNECT -> settings.disconnect()
                ProductConnectionActions.Action.RESUME -> callbacks.resumeConnection()
                ProductConnectionActions.Action.CONNECT -> {
                    val waiting = barState() == ProductConnectionActions.State.WAITING
                    callbacks.resumeConnection()
                    if (waiting) settings.retryRelayConnection()
                }
                ProductConnectionActions.Action.TURN_OFF -> { activity.startActivity(android.content.Intent(activity, PhoneOffActivity::class.java)); return }
                ProductConnectionActions.Action.TURN_ON -> { settings.turnOn(); local.androidrelay.companion.QuickShareNotificationActions.clearDisconnected(activity) }
            }
        }
        if (result.isFailure) { snack(UiText.text("처리하지 못했어요. 다시 시도해 주세요.")); return }
        if (V4ConnectionBar.undoable(action)) snack(ProductConnectionActions.result(action), ProductConnectionActions.undoLabel()) { callbacks.resumeConnection() }
        else snack(ProductConnectionActions.result(action))
        refresh()
    }

    private fun homePage(): LinearLayout = ui.column().apply {
        val battery = TextView(activity).apply {
            setTextColor(theme.secondary)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setPadding(theme.dp(12), theme.dp(4), theme.dp(12), theme.dp(4))
            background = theme.rounded(palette.tile, 12)
        }
        fun update() {
            val value = phoneBattery() ?: ""
            if (battery.text.toString() != value) battery.text = value
            battery.visibility = if (value.isEmpty()) View.GONE else View.VISIBLE
        }
        update()
        refreshers += { update() }
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(theme.dp(4), theme.dp(8), 0, 0)
            addView(ui.caption(phoneName()), LinearLayout.LayoutParams(0, -2, 1f))
            addView(battery)
            addView(helperButton(back.current))
        })
        addView(bar, LinearLayout.LayoutParams(-1, -2).apply { marginStart = theme.dp(4) })
        addView(debuggingPills(), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(16) })
        val alerts = pages.home { callbacks.requestAccess(it) }
        refreshers += { alerts.refresh() }
        addView(alerts)
        addView(labelWithAction(UiText.text("Mac 조작"), UiText.text("더 보기")) { navigate(V4Destinations.MAC_CONTROLS) })
        val controls = macControlsCard()
        fun dim() { val target = if (V4ConnectionBar.dimsControls(barState())) 0.45f else 1f; if (controls.alpha != target) controls.alpha = target }
        dim()
        refreshers += { dim() }
        addView(controls)
    }

    private fun debuggingPills(): View = row(listOf(
        ConnectionDebugging.Scope.WIRELESS to "무선 디버깅",
        ConnectionDebugging.Scope.USB to "USB 디버깅",
    ).map { (scope, key) ->
        val name = UiText.text(key)
        val title = TextView(activity).apply {
            text = name
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            maxLines = 1
        }
        val state = TextView(activity).apply { setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f); maxLines = 1 }
        val pill = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            minimumHeight = theme.dp(56)
            setPadding(theme.dp(16), theme.dp(4), theme.dp(16), theme.dp(4))
            isClickable = true; isFocusable = true
            addView(title)
            addView(state)
        }
        fun on() = if (scope == ConnectionDebugging.Scope.USB) ConnectionDebugging.usbEnabled(activity) else ConnectionDebugging.wirelessEnabled(activity)
        fun update() {
            val enabled = on()
            pill.background = if (enabled) theme.ripple(palette.fill, 24, stroke = null) else theme.ripple(Color.TRANSPARENT, 24, stroke = theme.divider)
            title.setTextColor(if (enabled) palette.onFill else theme.label)
            state.setTextColor(if (enabled) palette.onFill else theme.secondary)
            state.text = UiText.text(if (enabled) "켜짐" else "꺼짐")
            pill.contentDescription = UiText.format(if (enabled) "{0} 켜짐, 누르면 꺼져요" else "{0} 꺼짐, 누르면 켜져요", name)
        }
        pill.setOnClickListener {
            val enabled = !on()
            val sent = ConnectionDebugging.request(activity, enabled, scope) { result ->
                handler.post {
                    update()
                    if (result["superseded"] != true && on() != enabled) {
                        if (result["blocked"] == ConnectionDebuggingPolicy.NO_MAC_CONNECTION) {
                            snack(UiText.text(ConnectionDebuggingPolicy.NO_MAC_CONNECTION_SHORT), UiText.text("연결 관리")) { showMacSheet() }
                        } else snack(UiText.text(ConnectionDebuggingPolicy.failureWords(result)))
                    }
                }
            }
            if (!sent) snack(UiText.text(ConnectionDebuggingPolicy.PERMISSION_WORDS))
        }
        update()
        refreshers += { update() }
        pill
    })

    private fun labelWithAction(text: String, actionText: String, action: () -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        addView(label(text), LinearLayout.LayoutParams(0, -2, 1f))
        addView(TextView(activity).apply {
            this.text = actionText
            setTextColor(theme.accent)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            minHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
            setPadding(theme.dp(12), 0, theme.dp(8), 0)
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
            setOnClickListener { action() }
        })
    }

    private fun macControlsCard(): View {
        val lock = V4LockRequest()
        val find = V4LockRequest.find()
        var last = local.androidrelay.companion.maccontrol.MacControlUiState()
        fun press(button: V4MacButton) {
            when (button) {
                V4MacButton.TRACKPAD -> activity.startActivity(ProductTrackpadActivity.intent(activity))
                V4MacButton.LOCK -> lock.tap(last) { MacControlClient.lock() }?.let { snack(it) }
                V4MacButton.FIND -> find.tap(last) { if (last.findMacActive) MacControlClient.stopFindingMac() else MacControlClient.findMac() }?.let { snack(it) }
                V4MacButton.MEDIA -> activity.startActivity(Intent(activity, ProductMacMediaActivity::class.java))
                V4MacButton.SCREEN -> activity.startActivity(Intent(activity, ReverseScreenViewerActivity::class.java))
            }
        }
        val shown = V4MacButton.shown { ProductHomeLayout.visible(activity, it) }
        val tiles = LinkedHashMap<V4MacButton, View>()
        shown.forEach { button -> tiles[button] = tile(button.glyph, UiText.text(button.title)) { press(button) } }
        val brightness = V4Slider(activity, theme, "sun", UiText.text("밝기")).apply {
            onStart = { MacControlClient.beginSliderInteraction(local.androidrelay.companion.maccontrol.MacControlAction.SET_BRIGHTNESS) }
            onChange = { value, finished -> MacControlClient.setBrightness(value, finished) }
        }
        val volume = V4Slider(activity, theme, "speaker", UiText.text("소리")).apply {
            onStart = { MacControlClient.beginSliderInteraction(local.androidrelay.companion.maccontrol.MacControlAction.SET_VOLUME) }
            onChange = { value, finished -> MacControlClient.setVolume(value, finished) }
        }
        val mute = TextView(activity).apply {
            gravity = Gravity.CENTER
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setTextColor(theme.label)
            maxLines = 1
            minWidth = theme.dp(ProductTheme.MIN_TARGET_DP); minHeight = theme.dp(36)
            setPadding(theme.dp(12), 0, theme.dp(12), 0)
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 24, stroke = theme.divider)
            setOnClickListener { last.muted?.let { MacControlClient.setMuted(!it) } }
            visibility = View.GONE
        }
        val card = card().apply {
            if (tiles.isNotEmpty()) addView(row(tiles.values.toList(), grid = true).apply { tag = V4ViewTags.MAC_BUTTONS })
            addView(brightness, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(volume, LinearLayout.LayoutParams(0, -2, 1f))
                addView(mute, LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(12) })
            })
        }
        val observer: (local.androidrelay.companion.maccontrol.MacControlUiState) -> Unit = { state ->
            last = state
            val session = state.connected && state.supported
            val reason = if (!state.connected) UiText.text("Mac 연결 필요") else if (!state.supported) UiText.text("지원 안 됨") else null
            tiles[V4MacButton.LOCK]?.let { view ->
                val target = if (MacLockPresentation.ready(state) || local.androidrelay.companion.maccontrol.MacControlAction.LOCK in state.busy) 1f else 0.5f
                if (view.alpha != target) view.alpha = target
                view.contentDescription = UiText.text("잠그기") + ", " + MacLockPresentation.subtitle(state)
            }
            tiles[V4MacButton.FIND]?.let { view ->
                val target = if (MacFindPresentation.ready(state)) 1f else 0.5f
                if (view.alpha != target) view.alpha = target
                view.contentDescription = MacFindPresentation.title(state) + ", " + MacFindPresentation.subtitle(state)
            }
            brightness.show(state.brightness, session && state.brightness != null, reason,
                state.brightnessError?.takeIf { session }?.let(MacControlErrorWords::short))
            volume.show(state.volume, session && state.volume != null, reason,
                state.volumeError?.takeIf { session }?.let(MacControlErrorWords::short))
            val muteText = when (state.muted) { true -> UiText.text("음소거 해제"); false -> UiText.text("음소거"); null -> "" }
            if (mute.text.toString() != muteText) mute.text = muteText
            val muteShown = if (muteText.isEmpty()) View.GONE else View.VISIBLE
            if (mute.visibility != muteShown) mute.visibility = muteShown
            mute.isEnabled = session && state.volume != null && state.muted != null
            lock.observe(state)?.let { snack(it) }
            find.observe(state)?.let { snack(it) }
        }
        observeWhileVisible(card,
            subscribe = { MacControlClient.addListener(observer); MacControlClient.requestState() },
            unsubscribe = { MacControlClient.flushSliders(); MacControlClient.removeListener(observer) })
        return card
    }

    private fun observeWhileVisible(view: View, subscribe: () -> Unit, unsubscribe: () -> Unit) {
        lateinit var observation: V4VisibleObservation
        val windowListener = android.view.ViewTreeObserver.OnWindowVisibilityChangeListener { visibility ->
            observation.visibilityChanged(visibility == View.VISIBLE)
        }
        var tree: android.view.ViewTreeObserver? = null
        observation = V4VisibleObservation(
            addWindowListener = {
                if (android.os.Build.VERSION.SDK_INT >= 34) {
                    tree = view.viewTreeObserver.also { it.addOnWindowVisibilityChangeListener(windowListener) }
                }
            },
            removeWindowListener = {
                if (android.os.Build.VERSION.SDK_INT >= 34) tree?.takeIf { it.isAlive }?.removeOnWindowVisibilityChangeListener(windowListener)
                tree = null
            },
            subscribe = subscribe,
            unsubscribe = unsubscribe,
        )
        view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(attached: View) = observation.attach(attached.windowVisibility == View.VISIBLE)
            override fun onViewDetachedFromWindow(detached: View) = observation.detach()
        })
    }

    private fun homeLayoutPage(): LinearLayout = ui.column().apply {
        addView(ui.caption(UiText.text("홈의 Mac 조작 줄에 보일 단추를 골라요. 끈 단추도 더 보기의 Mac 조작 페이지에 있어요.")),
            LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(12) })
        addView(group(V4MacButton.available.map { button ->
            val title = UiText.text(button.title)
            ui.settingsRow(button.glyph, title, "", ui.toggle(ProductHomeLayout.visible(activity, button.id), title) {
                ProductHomeLayout.setVisible(activity, button.id, it)
            })
        }))
    }

    private fun macControlsPage(): LinearLayout = ui.column().apply {
        addView(MacControlsView(activity, ui, fullPage = true))
        addView(group(listOf(ui.settingsRow("pad", UiText.text("트랙패드"), UiText.text("폰을 Mac의 트랙패드로 써요"), action = {
            activity.startActivity(ProductTrackpadActivity.intent(activity))
        }))), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
    }

    private fun phoneName(): String =
        runCatching { android.provider.Settings.Global.getString(activity.contentResolver, "device_name") }.getOrNull()
            ?.takeIf { it.isNotBlank() } ?: android.os.Build.MODEL

    private fun phoneBattery(): String? {
        val snapshot = local.androidrelay.companion.device.DeviceStateCollector.read(activity)
        val percent = snapshot.batteryPercent ?: return null
        return if (snapshot.isCharging) UiText.format("{0}%, 충전 중", percent) else "$percent%"
    }

    private fun sendBox(): View = card().apply {
        background = theme.rounded(palette.surface, 24, stroke = palette.line)
        elevation = theme.dp(6).toFloat()
        setPadding(theme.dp(16), theme.dp(4), theme.dp(16), theme.dp(16))
        val sendPhotos = pill(UiText.text("사진"), filled = true) { sendPhotosOrPick() }.apply { tag = V4ViewTags.SEND_PHOTOS }
        fun updateLabel() {
            sendPhotos.text = when {
                photoGate.busy -> UiText.text("준비 중")
                selectedPhotos.isEmpty() -> UiText.text("사진")
                else -> UiText.format("{0}장 보내기", selectedPhotos.size)
            }
            sendPhotos.alpha = if (photoGate.busy) 0.6f else 1f
        }
        val photos = FrameLayout(activity)
        val toggle = TextView(activity).apply {
            setTextColor(theme.accent)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            gravity = Gravity.CENTER
            minHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
            setPadding(theme.dp(12), 0, theme.dp(8), 0)
            isClickable = true; isFocusable = true
            background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
        }
        fun showPhotos(on: Boolean) {
            toggle.text = UiText.text(if (on) "사진 가리기" else "사진 보이기")
            photos.removeAllViews()
            if (on) photos.addView(recentPhotos { updateLabel() }) else { selectedPhotos.clear(); selectionMarks.clear() }
            photos.visibility = if (on) View.VISIBLE else View.GONE
            updateLabel()
        }
        toggle.setOnClickListener {
            val on = !ProductHomeLayout.visible(activity, ProductHomeLayout.RECENT_PHOTOS)
            ProductHomeLayout.setVisible(activity, ProductHomeLayout.RECENT_PHOTOS, on)
            showPhotos(on)
        }
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(ui.caption(UiText.text("Mac으로 보내기")), LinearLayout.LayoutParams(0, -2, 1f))
            addView(toggle)
        }, LinearLayout.LayoutParams(-1, -2))
        addView(photos, LinearLayout.LayoutParams(-1, -2))
        showPhotos(ProductHomeLayout.visible(activity, ProductHomeLayout.RECENT_PHOTOS))
        sendControlsUpdate = { updateLabel() }
        addView(row(listOf(
            sendPhotos,
            pill(UiText.text("파일"), filled = false) { sendFrom("files") },
            pill(UiText.text("클립보드"), filled = false) { sendFrom("clipboard") },
        )), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        fun dim() { val target = if (V4ConnectionBar.dimsControls(barState())) 0.45f else 1f; if (alpha != target) alpha = target }
        dim()
        refreshers += { dim() }
    }

    private fun updateSendControls() {
        selectionMarks.forEach { it() }
        sendControlsUpdate?.invoke()
    }

    private fun sendFrom(feature: String) {
        if (!settings.allows(feature)) {
            snack(ProductHomeShortcutPresentation.blocked(settings.connected, settings.enabled(feature)) ?: UiText.text("꺼져 있어요"))
            navigate(V4Destinations.feature(feature))
            return
        }
        when (feature) {
            "photos" -> callbacks.pick(true)
            "files" -> callbacks.pick(false)
            else -> callbacks.sendClipboard()
        }
    }

    private fun sendPhotosOrPick() {
        if (photoGate.busy) { snack(UiText.text("사진을 준비하는 중이에요")); return }
        if (selectedPhotos.isEmpty()) { sendFrom("photos"); return }
        if (!settings.allows("photos")) { sendFrom("photos"); return }
        val uris = selectedPhotos.toList()
        if (!V4PhotoBatches.send(activity.applicationContext, uris)) return
        selectedPhotos.clear()
        snack(UiText.text("사진을 준비하는 중이에요"))
        updateSendControls()
    }

    private fun showPhotoResult(done: V4PhotoBatches.Finished): Boolean {
        if (activity.isFinishing || activity.isDestroyed) return false
        val summary = done.summary ?: return true
        if (!done.job.take()) return true
        photoGate.finished(done.job)
        selectedPhotos.addAll(summary.failed)
        val message = V4PhotoSend.message(summary) { ShareFileProblems.message(ShareFileProblems.classify(it, null)) }
        if (summary.sentIDs.isEmpty()) snack(message)
        else {
            startDelivery(V4PhotoDelivery(summary.sentIDs, System.currentTimeMillis() + DELIVERY_WAIT_MS), done.store)
            snack(message, UiText.text("되돌리기")) { cancelPhotos(done.store, summary.sentIDs) }
        }
        updateSendControls()
        return true
    }

    private fun startDelivery(next: V4PhotoDelivery, store: OutgoingFileStore?) {
        endDelivery()
        if (store == null) return
        delivery = next
        deliveryStore = store
        deliveryWatch.start()
    }

    private fun endDelivery() {
        deliveryWatch.stop()
        delivery = null
        deliveryStore = null
    }

    private fun checkDelivery() {
        val waiting = delivery ?: run { deliveryWatch.checkEnded(); return }
        val store = deliveryStore ?: run { endDelivery(); deliveryWatch.checkEnded(); return }
        val submitted = runCatching {
            worker.execute {
                val result = waiting.check({ id -> V4PhotoCancel.presence { store.manifest(id) } }, System.currentTimeMillis())
                handler.post {
                    if (!activity.isDestroyed && delivery === waiting) when (result) {
                        V4PhotoDelivery.Result.DELIVERED -> { endDelivery(); snack(waiting.message()) }
                        V4PhotoDelivery.Result.GAVE_UP -> endDelivery()
                        V4PhotoDelivery.Result.WAITING -> Unit
                    }
                    deliveryWatch.checkEnded()
                }
            }
        }
        if (submitted.isFailure) deliveryWatch.checkEnded()
    }

    private fun cancelPhotos(store: OutgoingFileStore?, ids: List<String>) {
        if (store == null || ids.isEmpty()) return
        if (delivery?.ids == ids) endDelivery()
        worker.execute {
            val result = V4PhotoCancel.cancel(ids, { id -> V4PhotoCancel.presence { store.manifest(id) } }, store::acknowledge)
            handler.post { if (!activity.isDestroyed) snack(V4PhotoCancel.message(result)) }
        }
    }

    private fun recentPhotos(changed: () -> Unit): View {
        if (!ProductPermissions.hasPhotoAccess(activity)) {
            return TextView(activity).apply {
                text = UiText.text("사진 접근을 허용하면 최근 사진이 여기에 보여요")
                setTextColor(theme.accent)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                minHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
                gravity = Gravity.CENTER_VERTICAL
                isClickable = true; isFocusable = true
                setOnClickListener { callbacks.requestAccess("photos") }
            }
        }
        val strip = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val size = theme.dp(52)
        val generation = screenWork.current
        screenWork.track(worker.submit {
            if (!screenWork.isCurrent(generation)) return@submit
            val items = latestPhotos(PHOTO_SLOTS)
            handler.post {
                if (activity.isFinishing || activity.isDestroyed || !screenWork.isCurrent(generation)) return@post
                if (items.isEmpty()) { strip.addView(ui.caption(UiText.text("보낼 사진이 아직 없어요"))); return@post }
                selectedPhotos.retainAll(items.toSet())
                items.forEachIndexed { index, uri ->
                    val frame = FrameLayout(activity)
                    val mark = View(activity).apply {
                        background = android.graphics.drawable.GradientDrawable().apply {
                            shape = android.graphics.drawable.GradientDrawable.OVAL
                            setColor(theme.accent); setStroke(theme.dp(2), Color.WHITE)
                        }
                    }
                    val image = ImageView(activity).apply {
                        scaleType = ImageView.ScaleType.CENTER_CROP
                        background = theme.rounded(theme.withAlpha(theme.label, 20), 8)
                        clipToOutline = true
                    }
                    fun showSelection() {
                        val on = uri in selectedPhotos
                        mark.visibility = if (on) View.VISIBLE else View.GONE
                        frame.contentDescription = UiText.format("최근 사진 {0}", index + 1) + if (on) ", " + UiText.text("선택됨") else ""
                    }
                    frame.apply {
                        isClickable = true; isFocusable = true
                        setOnClickListener {
                            if (!selectedPhotos.add(uri)) selectedPhotos.remove(uri)
                            showSelection(); changed()
                        }
                        addView(image, FrameLayout.LayoutParams(-1, -1))
                        addView(mark, FrameLayout.LayoutParams(theme.dp(16), theme.dp(16), Gravity.TOP or Gravity.END).apply {
                            setMargins(0, theme.dp(4), theme.dp(4), 0)
                        })
                    }
                    showSelection()
                    selectionMarks += { showSelection() }
                    strip.addView(frame, LinearLayout.LayoutParams(0, size, 1f).apply { if (index > 0) marginStart = theme.dp(8) })
                    screenWork.track(worker.submit {
                        if (!screenWork.isCurrent(generation)) return@submit
                        val bitmap = runCatching { activity.contentResolver.loadThumbnail(uri, Size(size * 2, size * 2), null) }.getOrNull()
                        handler.post {
                            if (bitmap != null && !activity.isDestroyed && screenWork.isCurrent(generation)) image.setImageBitmap(bitmap)
                        }
                    })
                }
                repeat(PHOTO_SLOTS - items.size) {
                    strip.addView(android.widget.Space(activity), LinearLayout.LayoutParams(0, size, 1f).apply { marginStart = theme.dp(8) })
                }
                changed()
            }
        })
        return strip
    }

    private fun latestPhotos(limit: Int): List<Uri> = runCatching {
        val query = Bundle().apply {
            putInt(ContentResolver.QUERY_ARG_LIMIT, limit)
            putStringArray(ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(MediaStore.Images.Media.DATE_ADDED))
            putInt(ContentResolver.QUERY_ARG_SORT_DIRECTION, ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
        }
        activity.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.Images.Media._ID), query, null)?.use { cursor ->
            buildList {
                while (cursor.moveToNext() && size < limit) add(ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, cursor.getLong(0)))
            }
        }.orEmpty()
    }.getOrDefault(emptyList())

    private fun featureStatus(feature: String): V4Features.Status = when {
        !settings.enabled(feature) -> V4Features.Status.OFF
        feature == "notifications" && !ProductPermissions.hasNotificationAccess(activity) -> V4Features.Status.NEEDS_PERMISSION
        feature == "messages" && !ProductPermissions.hasMessagesAccess(activity) -> V4Features.Status.NEEDS_PERMISSION
        feature == "calls" && CallCapabilityPresentation.missing(CallCapabilityPresentation.ready(CallCapabilityReadiness.snapshot(activity))).isNotEmpty() ->
            V4Features.Status.NEEDS_PERMISSION
        feature == "photos" && !ProductPermissions.hasPhotoAccess(activity) -> V4Features.Status.NEEDS_PERMISSION
        else -> V4Features.Status.ON
    }

    private fun featuresPage(): LinearLayout = ui.column().apply {
        addView(pageHeader(UiText.text("Mac과 나누는 것"), UiText.text("기능")))
        addView(pill(UiText.text("모두 켜고 권한 요청"), filled = true) { ProductEnableAll.run(settings) { callbacks.requestAccess(it) } }
            .apply { tag = V4ViewTags.ENABLE_ALL },
            LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(8) })
        addView(ui.caption(UiText.text("알림, 문자, 전화는 Mac에서 보고 답해요. 여기서는 켜고 끄거나 권한을 확인해요. 항목을 누르면 해당 기능 페이지로 이동해요.")),
            LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(12) })
        addView(group(V4Features.order.map(::featureListRow)))
        addView(group(listOf(doppRow())), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        addView(label(UiText.text("권한")))
        addView(pages.permissionRows { callbacks.requestAccess(it) })
    }

    private fun doppRow(): View {
        val book = local.androidrelay.companion.product.DoppReminders.book(activity)
        val today = book.today.values.sum()
        val detail = if (book.enabled) UiText.format("오늘 {0}개", today.toString()) else ""
        return ui.settingsRow("list", UiText.text("Dopp 알림"), detail, null, action = {
            V4DoppReminders(activity, palette, sortedTab = book.enabled).show()
        })
    }

    private fun featureListRow(feature: String): View {
        val status = featureStatus(feature)
        val trailing: View = if (status == V4Features.Status.NEEDS_PERMISSION) smallAction(UiText.text("허용")) { callbacks.requestAccess(feature) }
        else ui.toggle(settings.enabled(feature), V4Features.title(feature)) { setFeature(feature, it) }
        val row = ui.settingsRow(V4Features.glyph(feature), V4Features.title(feature), V4Features.statusText(status), trailing,
            action = { navigate(V4Destinations.feature(feature)) })
        ui.rowSubtitle(row)?.setTextColor(when (status) {
            V4Features.Status.ON -> theme.success
            V4Features.Status.NEEDS_PERMISSION -> palette.warning
            V4Features.Status.OFF -> theme.secondary
        })
        return row
    }

    private fun setFeature(feature: String, on: Boolean) {
        settings.set(feature, on)
        if (on && needsAccess(feature)) callbacks.requestAccess(feature)
    }

    private fun needsAccess(feature: String): Boolean = when (feature) {
        "files" -> FileAccessPresentation.isProblem(FileAccessPresentation.summary(
            local.androidrelay.companion.sharing.RecentShareCatalog.fileAccess(activity),
            local.androidrelay.companion.sharing.RecentShareCatalog.chosenScope(activity),
            local.androidrelay.companion.sharing.RecentShareCatalog.hasRememberedFolder(activity)))
        "clipboard" -> ClipboardHealthPresentation.isProblem(local.androidrelay.companion.clipboard.BackgroundClipboard.health.state)
        else -> featureStatus(feature) == V4Features.Status.NEEDS_PERMISSION
    }

    private fun smallAction(text: String, action: () -> Unit) = TextView(activity).apply {
        this.text = text
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setTextColor(palette.onFill)
        minWidth = theme.dp(ProductTheme.MIN_TARGET_DP); minHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        maxLines = 1
        setPadding(theme.dp(12), 0, theme.dp(12), 0)
        background = theme.ripple(palette.fill, 24, stroke = null)
        isClickable = true; isFocusable = true
        setOnClickListener { action() }
    }

    private fun featurePage(feature: String): LinearLayout = ui.column().apply {
        val status = featureStatus(feature)
        addView(ui.column().apply {
            background = theme.rounded(palette.surface, 24)
            setPadding(theme.dp(16), theme.dp(16), theme.dp(8), theme.dp(16))
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(ui.column().apply {
                    addView(title(V4Features.switchTitle(feature), 15f))
                    addView(ui.caption(V4Features.statusText(status) + ", " + V4Features.detail(feature)))
                }, LinearLayout.LayoutParams(0, -2, 1f))
                addView(ui.toggle(settings.enabled(feature), V4Features.switchTitle(feature)) { setFeature(feature, it) })
            })
        })
        val permissions = permissionRowsFor(feature)
        if (permissions.isNotEmpty()) {
            addView(label(UiText.text("권한")))
            addView(group(permissions))
        }
        val options = optionRowsFor(feature)
        if (options.isNotEmpty()) {
            addView(label(UiText.text("옵션")))
            addView(group(options))
        }
    }

    private fun permissionRow(glyph: String, title: String, granted: Boolean, detail: String? = null, action: () -> Unit): View =
        ui.settingsRow(glyph, title, detail ?: if (granted) UiText.text("허용됨") else UiText.text("허용이 필요해요"),
            if (granted) null else smallAction(UiText.text("허용"), action), action = if (granted) action else null).also { row ->
            ui.rowSubtitle(row)?.setTextColor(if (granted) theme.success else palette.warning)
        }

    private fun permissionRowsFor(feature: String): List<View> = when (feature) {
        "notifications" -> listOf(permissionRow("notifications", UiText.text("알림 접근"),
            ProductPermissions.hasNotificationAccess(activity)) { callbacks.requestAccess("notifications") })
        "messages" -> listOf(permissionRow("messages", UiText.text("문자 읽기와 보내기"),
            ProductDevice.granted(activity, android.Manifest.permission.READ_SMS) &&
                ProductDevice.granted(activity, android.Manifest.permission.SEND_SMS)) { callbacks.requestAccess("messages") },
            permissionRow("messages", UiText.text("SIM 확인"),
                ProductDevice.granted(activity, android.Manifest.permission.READ_PHONE_STATE)) { callbacks.requestAccess("messages") })
        "calls" -> {
            val ready = CallCapabilityPresentation.ready(CallCapabilityReadiness.snapshot(activity))
            CallCapability.values().filter { it !in CallCapabilityPresentation.optional }.map { capability ->
                permissionRow("calls", CallCapabilityPresentation.label(capability), ready[capability] == true) { callbacks.requestAccess("calls") }
            } + permissionRow("contact", CallCapabilityPresentation.label(CallCapability.CONTACTS), ready[CallCapability.CONTACTS] == true,
                CallCapabilityPresentation.contactsNote(ready)) { callbacks.beginContacts() }
        }
        "photos" -> listOf(permissionRow("photo", UiText.text("사진 접근"), ProductPermissions.hasPhotoAccess(activity)) {
            callbacks.requestAccess("photos")
        })
        "files" -> {
            val access = FileAccessPresentation.summary(local.androidrelay.companion.sharing.RecentShareCatalog.fileAccess(activity),
                local.androidrelay.companion.sharing.RecentShareCatalog.chosenScope(activity),
                local.androidrelay.companion.sharing.RecentShareCatalog.hasRememberedFolder(activity))
            val line = FileAccessPresentation.line(access, local.androidrelay.companion.sharing.RecentShareCatalog.selectedFolderName(activity))
            listOf(permissionRow("file", UiText.text("파일 접근"), !FileAccessPresentation.isProblem(access), line) {
                if (FileAccessPresentation.reselectsFolder(access)) callbacks.chooseRecentFilesFolder() else callbacks.chooseFileAccess()
            })
        }
        "clipboard" -> {
            val health = local.androidrelay.companion.clipboard.BackgroundClipboard.health
            listOf(permissionRow("clip", UiText.text("백그라운드 복사 감지"), !ClipboardHealthPresentation.isProblem(health.state),
                ClipboardHealthPresentation.line(health.state, health.lastSuccessAt, System.currentTimeMillis())) {
                ProductAccess.openAdbSettings(activity)
            })
        }
        "screen" -> {
            val adb = local.androidrelay.companion.adb.adbSetupState(activity)
            val adbReady = local.androidrelay.companion.adb.AdbSetupGuide.ready(adb)
            listOfNotNull(
                if (android.os.Build.VERSION.SDK_INT >= 31) ui.settingsRow("screen", UiText.text("화면 공유 승인"),
                    UiText.text("ADB 없이 합성 화면 보기 승인"), action = { ProductAccess.startScreenConsent(activity) }).also {
                    ui.enabled(it, settings.allows(feature))
                } else null,
                permissionRow("permissions", UiText.text("ADB 페어링"), adbReady,
                    UiText.text(local.androidrelay.companion.adb.AdbSetupGuide.summary(adb))) { ProductAccess.openAdbSettings(activity) },
            )
        }
        else -> emptyList()
    }

    private fun optionRowsFor(feature: String): List<View> = when (feature) {
        "notifications" -> {
            fun cellularState() = UiText.text(if (settings.pauseNotificationsOnCellular) "켜짐, 연결 관리에서 바꿔요" else "꺼짐, 연결 관리에서 바꿔요")
            val cellular = ui.settingsRow("mobile", UiText.text("모바일 데이터에서는 알림 멈춤"), cellularState(), action = { showMacSheet() })
            refreshers += { ui.rowSubtitle(cellular)?.let { if (it.text.toString() != cellularState()) it.text = cellularState() } }
            listOf(
                ui.enabled(ui.settingsRow("notifications", UiText.text("알림 내용"), UiText.text("Mac에 보낼 내용과 민감한 알림 숨기기"), action = {
                    activity.startActivity(Intent(activity, ProductNotificationPrivacyActivity::class.java))
                }), settings.enabled(feature)),
                ui.settingsRow("computer", UiText.text("기본이 아닌 Mac"), UiText.text("알림 내용은 숨기고 함께 보내요")),
                cellular,
            )
        }
        "messages" -> listOf(ui.settingsRow("computer", UiText.text("Mac에서 읽고 답장"),
            UiText.text("문자 목록과 답장은 Mac의 문자 화면에서 해요")))
        "calls" -> listOf(ui.settingsRow("computer", UiText.text("Mac에서 받고 걸기"),
            UiText.text("전화 받기, 걸기, 최근 통화는 Mac의 전화 화면에서 해요")))
        "photos" -> listOf(
            ui.enabled(ui.settingsRow("photo", UiText.text("사진 보내기"), UiText.text("고른 사진을 Mac이 가져가도록 준비해요"),
                action = { callbacks.pick(true) }), settings.enabled(feature)),
            ui.settingsRow("archive", UiText.text("콘텐츠 내려받기"), UiText.text("목록과 미리보기를 미리 받아요, 연결 관리에서 바꿔요"),
                action = { showMacSheet() }),
        )
        "files" -> listOf(
            ui.enabled(ui.settingsRow("file", UiText.text("파일 보내기"), "", action = { callbacks.pick(false) }), settings.enabled(feature)),
            ui.settingsRow("share", UiText.text("다른 앱에서 보내기"), UiText.text("Quick Share 등"), action = { callbacks.chooseSystemShare() }),
            ProductReceiveFolder.row(activity, ui),
        )
        "clipboard" -> listOf(
            ui.enabled(ui.settingsRow("clip", UiText.text("복사한 내용 보내기"), "", action = { callbacks.sendClipboard() }), settings.enabled(feature)),
        )
        "screen" -> listOf(
            ui.settingsRow("shield", UiText.text("화면 보호"), UiText.text("미러링 중 폰 화면 가리기"),
                action = { pages.openScreenProtection() }),
            ui.settingsRow("computer", UiText.text("화질과 데이터"), UiText.text("화면 화질과 데이터 사용량은 Mac에서 조절해요")),
        )
        else -> emptyList()
    }

    private fun settingsPage(): LinearLayout = ui.column().apply {
        addView(pageHeader("", UiText.text("설정")))
        V4SettingsLayout.groups.forEach { section ->
            addView(label(UiText.text(section.title)))
            addView(group(section.rows.map(::settingsEntry)))
        }
    }

    private fun settingsEntry(id: String): View {
        val title = UiText.text(V4SettingsLayout.titles[id].orEmpty())
        return when (id) {
            "mode" -> ui.settingsRow("sun", title, "", action = { AppAppearance.choose(activity) },
                value = AppAppearance.label(AppAppearance.current(activity)))
            "accent" -> ui.column().apply {
                setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(8))
                addView(ui.body(title))
                addView(V4AccentSwatches(activity, theme, V4Colors.preset(settings.prefs)) { preset ->
                    ProductAccent.set(settings, preset)
                }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(4) })
            }
            "homeedit" -> ui.settingsRow("sliders", title, UiText.text("홈의 Mac 조작 줄에 보일 단추"),
                action = { navigate(V4Destinations.HOME_EDIT) })
            "connection" -> ui.settingsRow("computer", title, UiText.text("저장된 Mac, 연결 방법, 인터넷 연결"),
                action = { showMacSheet() })
            "language" -> ui.settingsRow("language", title, "", action = { UiText.choose(activity) },
                value = if (UiText.language == "en") "English" else UiText.text("한국어"))
            "about" -> ui.settingsRow("refresh", title, "", action = { navigate(V4Destinations.settings(id)) }, value = ProductAppVersion.label(activity))
            "helper" -> ui.settingsRow("helper", title, UiText.text("OpenAI 연결, 모델, 한도, 바꾼 기록"),
                action = { navigate(V4Destinations.settings(id)) })
            else -> ui.settingsRow(settingsGlyph(id), title, "", action = { navigate(V4Destinations.settings(id)) })
        }
    }

    private fun settingsGlyph(id: String) = when (id) {
        "download", "storage" -> "archive"
        "guard" -> "shield"
        "monitor" -> "chart"
        "diagnostics" -> "info"
        else -> "settings"
    }

    private fun settingsSubPage(id: String): LinearLayout =
        if (V4HelperPages.owns(id)) helperPages.page(id)
        else pages.settingsSub(id, { callbacks.copyDiagnostics(); snack(UiText.text("진단 정보를 복사했어요.")) })

    private fun primaryProfile(): RelayPairingProfile? = runCatching {
        val primary = RelayConfigurationStore.primaryPairingID(activity)
        RelayConfigurationStore.loadProfiles(activity).firstOrNull { it.pairingID == primary }
    }.getOrNull()

    private fun showMacSheet() {
        if (macSheet?.isShowing == true) return
        val card = MacCard()
        val content = ui.column().apply {
            addView(card.view)
            if (V4Capabilities.remoteResume) {
                val text = UiText.text("Mac에서 다시 연결 허용")
                addView(group(listOf(ui.settingsRow("computer", text, UiText.text("여기서 멈춘 연결을 Mac에서도 풀 수 있어요"),
                    ui.toggle(V4Capabilities.allowMacResume(settings.prefs), text) { V4Capabilities.setAllowMacResume(settings.prefs, it) })
                )), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            }
            addView(ProductMacConnectionsSection(activity, settings, ui) { showRenameSheet(it) },
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(4) })
            addView(label(UiText.text("연결 방법")))
            addView(pages.mobileData())
        }
        macSheetRefresh = { card.update() }
        val sharingListener: () -> Unit = { activity.runOnUiThread { macSheetRefresh?.invoke() } }
        ProductSignals.addSharingStateListener(sharingListener)
        macSheet = V4Sheet.show(activity, ui, UiText.text("연결 관리"), content, onDismiss = {
            ProductSignals.removeSharingStateListener(sharingListener)
            macSheetSnackbar?.hide(); macSheetSnackbar = null
            macSheetRefresh = null; macSheet = null; refresh()
        })
        macSheetSnackbar = (macSheet?.findViewById<android.view.View>(android.R.id.content) as? android.widget.FrameLayout)
            ?.let { V4Snackbar(it, theme) }
    }

    private inner class MacCard {
        private val name = title("", 22f)
        private val detail = ui.caption("")
        private val buttons = ProductEqualRow(activity, gap = theme.dp(8), lineGap = theme.dp(8))
        private var shown: V4CardDisplay? = null
        val view: View = ui.column().apply {
            background = theme.rounded(palette.surface, 24)
            setPadding(theme.dp(16), theme.dp(16), theme.dp(16), theme.dp(16))
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = theme.dp(48)
                addView(ProductDeviceIcon(activity, theme, true, theme.secondary), LinearLayout.LayoutParams(theme.dp(24), theme.dp(24)))
                addView(name, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = theme.dp(12) })
                addView(FrameLayout(activity).apply {
                    isClickable = true; isFocusable = true
                    contentDescription = UiText.text("Mac 이름 바꾸기")
                    background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
                    addView(ProductGlyphView(activity, "edit", theme.label), FrameLayout.LayoutParams(theme.dp(24), theme.dp(24), Gravity.CENTER))
                    setOnClickListener { showRenameSheet() }
                }, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
            })
            addView(detail)
            addView(buttons, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
            addView(ui.caption(UiText.text("일시 중지, 연결 끊기, 끄기는 이 폰에 연결된 모든 Mac에 적용돼요.")), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        }

        init { update() }

        fun update() {
            val frame = connectionFrame()
            val next = V4CardDisplay(macName(), frame.display.text, frame.display.actions)
            val changes = V4CardDisplay.changes(shown, next)
            if (changes.name) name.text = next.name
            if (changes.detail) detail.text = next.detail
            if (changes.actions) {
                buttons.removeAllViews()
                next.actions.forEachIndexed { index, action ->
                    val stop = action == ProductConnectionActions.Action.DISCONNECT || action == ProductConnectionActions.Action.TURN_OFF
                    buttons.addView(pill(ProductConnectionActions.label(action), filled = index == 0 && !stop, danger = stop) { runConnection(action) },
                        android.view.ViewGroup.LayoutParams(-1, -2))
                }
            }
            shown = next
        }
    }

    private fun showRenameSheet(profile: RelayPairingProfile? = null) {
        val current = profile ?: primaryProfile()
        if (current == null) { snack(UiText.text("먼저 Mac을 연결해 주세요")); return }
        val shown = current.displayName
        lateinit var dialog: Dialog
        val input = EditText(activity).apply {
            setSingleLine()
            filters = arrayOf(InputFilter.LengthFilter(80))
            imeOptions = EditorInfo.IME_ACTION_DONE
            contentDescription = UiText.text("Mac 이름")
            styleProductField(this, theme)
            setText(shown)
            selectAll()
        }
        val error = ui.fieldError()
        fun commit() {
            val name = input.text.toString().trim()
            when {
                !ProductMacConnectionPresentation.validName(name) -> {
                    error.text = UiText.text("1~80자의 Mac 이름을 입력해 주세요.")
                    error.visibility = View.VISIBLE
                }
                name == shown -> dialog.dismiss()
                else -> {
                    dialog.dismiss()
                    val previous = current.alias
                    runCatching { settings.renameMac(current.pairingID, name) }
                        .onSuccess {
                            snack(UiText.format("Mac 이름을 {0}(으)로 바꿨어요", name), UiText.text("되돌리기")) {
                                runCatching { if (previous == null) settings.resetMacName(current.pairingID) else settings.renameMac(current.pairingID, previous) }
                                refresh()
                            }
                            refresh()
                        }
                        .onFailure { snack(UiText.text("이름을 바꾸지 못했어요. 다시 시도해 주세요.")) }
                }
            }
        }
        input.setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_DONE) { commit(); true } else false }
        val content = ui.column().apply {
            addView(input, LinearLayout.LayoutParams(-1, -2))
            addView(error, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(4) })
            current.name.trim().takeIf { it.isNotEmpty() }?.let {
                addView(ui.caption(UiText.format("Mac이 알려 준 이름: {0}", it)), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            }
            val reset = pill(UiText.text("원래 이름으로"), filled = false) {
                dialog.dismiss()
                runCatching { settings.resetMacName(current.pairingID) }
                    .onSuccess { refresh(); snack(UiText.text("Mac이 알려 준 이름으로 돌렸어요")) }
                    .onFailure { snack(UiText.text("이름을 바꾸지 못했어요. 다시 시도해 주세요.")) }
            }
            reset.isEnabled = current.alias != null
            reset.alpha = if (current.alias != null) 1f else 0.4f
            addView(row(listOf(reset, pill(UiText.text("저장"), filled = true) { commit() }), gap = 8),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
            addView(ui.caption(UiText.text("바꾼 이름은 연결 막대, 홈, 알림 제목에 모두 나와요. Mac이 이름을 다시 알려 와도 덮어쓰지 않아요.")),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        }
        dialog = V4Sheet.show(activity, ui, UiText.text("Mac 이름 바꾸기"), content, input = true)
        input.requestFocus()
    }
}

internal class V4BarSubscription(
    private val subscribe: () -> Unit,
    private val unsubscribe: () -> Unit,
    private val cancelTick: () -> Unit,
    private val refresh: () -> Unit,
) {
    var active = false
        private set
    fun start() { if (active) return; active = true; subscribe() }
    fun pause() { if (!active) return; active = false; unsubscribe(); cancelTick() }
    fun resume() {
        if (!active) { active = true; subscribe() }
        refresh()
    }
}

internal object V4BarSchedule {
    const val MINIMUM_MS = 250L
    fun delay(next: Long?): Long? = next?.coerceAtLeast(MINIMUM_MS)
}
