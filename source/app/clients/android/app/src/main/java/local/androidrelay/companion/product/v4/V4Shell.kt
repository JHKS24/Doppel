package local.androidrelay.companion.product.v4

import local.androidrelay.companion.product.*
import local.androidrelay.companion.product.WhatsNew
import local.androidrelay.companion.UiText
import android.app.Activity
import android.app.Dialog
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Parcelable
import android.os.SystemClock
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacFindRuntime
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayPairingProfile
import local.androidrelay.companion.relay.RelayRuntimeState

internal class V4Shell(
    private val activity: Activity,
    private val settings: ProductSettings,
    private val callbacks: UiShellCallbacks,
    saved: Bundle?,
) : ProductUiShell {
    private val theme = ProductTheme(activity)
    private val ui = ProductComponents(activity, theme)
    private val pages = ProductPages(activity, settings, ui)
    private val back = V4BackStack.restore(saved?.getString("proposalTrail")).apply { restorePlaces(saved?.getString("places")) }
    private val root = V4Root(activity)
    override val rootView: View get() = root
    override val column: LinearLayout get() = root.column
    private val handler = Handler(Looper.getMainLooper())
    private val host = object : V4Host {
        override val activity get() = this@V4Shell.activity
        override val settings get() = this@V4Shell.settings
        override val ui get() = this@V4Shell.ui
        override val callbacks get() = this@V4Shell.callbacks
        override fun frame() = connectionFrame()
        override fun face() = homeFace()
        override fun primaryMac() = primaryProfile()?.pairingID
        override fun alerts() = pages.homeAlerts({ callbacks.requestAccess(it) }) { navigate(V4Destinations.settings("about")) }
        override fun run(action: ProductConnectionActions.Action) = runConnection(action)
        override fun go(destination: String) = navigate(destination)
        override fun addMac() = this@V4Shell.addMac()
        override fun showToday() = notices.show(false)
        override fun askHelper() = openDopp()
        override fun say(message: String, action: String?, run: (() -> Unit)?) = snack(message, action, run)
        override fun refresh() = this@V4Shell.refresh()
    }
    private val dock = V4PhotoDock(host, saved?.getBundle("photos"))
    private val lock = V4LockRequest()
    private val find = V4LockRequest.find()
    private val findSheet = MacFindSheet(activity, ui, { text -> host.say(text) })
    private var home: V4Home? = null
    private var inFront = false
    private var askedAt: Long? = null
    private var openedAt = SystemClock.elapsedRealtime()
    private var offSheet: ProductOffSheet? = null
    private var storage: ProductStoragePage? = null
    private var scroll: ScrollView? = null
    private var renderedKey: String? = null
    private var placed = false
    private var reopening = saved?.getBundle("sheets")
    private val refreshers = ArrayList<() -> Unit>()
    private var renaming: V4RenameSheet? = null
    private val notices = V4Notices(activity, ui, ::navigate, saved?.getBundle("notices"))
    private var pendingPermission: String? = null

    private val helperPages = V4HelperPages(activity, ui, open = { navigate(V4Destinations.settings(it)) }, snack = { snack(it) })
    private val settingsPages = V4SettingsPages(V4PageHost(activity, settings, ui, callbacks, refreshers, open = ::navigate,
        openConnection = ::openConnection, face = { homeFace() },
        macName = ::macName, phoneName = ::phoneName, waitingRequests = pages::waitingPermissionRequests, alerts = pages::featureAlerts), saved?.getString("settingsQuery").orEmpty())
    private val dialogs = V4DoppDialogs(activity, ui)
    private var chat: V4Chat? = null
    private var chatSaved = saved?.getBundle("chat")
    private var askedFrom = saved?.getString("askedFrom") ?: V4Tab.HOME.id
    private var forgotten = saved != null && saved.getInt("process") != android.os.Process.myPid()
    private var helperWatch: (() -> Unit)? = null
    private var shellApproval: Dialog? = null
    private var shellApprovalId: String? = null
    private var runPause: Dialog? = null
    private var runPauseId: String? = null
    private var keyOffer: Dialog? = null
    private var keyOfferId: String? = null
    private var planNotice: Dialog? = null
    private var news: Dialog? = null

    init {
        if (forgotten && saved != null) HelperScreenModel.restoreDrafts(saved::getString)
        root.background = theme.screen()
        ProductInsets.apply(activity, root)
    }

    override val showsFeatures: Boolean get() =
        back.current == V4Tab.FEATURES.id || V4Destinations.featureOf(back.current) != null

    override fun shows(feature: String) = V4Destinations.featureOf(back.current) == feature

    override fun save(out: Bundle) {
        keepPlace()
        out.putString("proposalTrail", back.save())
        out.putString("places", back.savePlaces())
        out.putString("settingsQuery", settingsPages.query)
        out.putBundle("photos", dock.saved())
        out.putBundle("notices", notices.save())
        out.putBundle("chat", chat?.save())
        HelperScreenModel.saveDrafts(out::putString)
        out.putString("askedFrom", askedFrom)
        out.putInt("process", android.os.Process.myPid())
        out.putBundle("sheets", reopening ?: openSheets())
    }

    private fun keepPlace() {
        val key = renderedKey ?: return
        chat?.let { back.leave(key, it.place) }
        if (placed) scroll?.let { back.leave(key, it.scrollY) }
    }

    private fun openSheets() = Bundle().apply {
        renaming?.let { putString("renameMac", it.mac); putString("renameText", it.typed) }
        offSheet?.place?.let { putInt("off", it) }
        ProductReceiveFolder.typed?.let { putString("folder", it) }
        storage?.limitDraft?.let { putParcelable("cacheLimit", it) }
        home?.player?.let { putString("player", it) }
    }

    private fun reopen(sheets: Bundle) {
        if (sheets.containsKey("mac")) openConnection()
        sheets.getString("renameMac")?.let { mac ->
            val profile = runCatching { RelayConfigurationStore.loadProfiles(activity) }.getOrNull()?.firstOrNull { it.pairingID == mac }
            if (profile != null) showRenameSheet(profile, sheets.getString("renameText"))
        }
        if (sheets.containsKey("off")) offSheet = ProductOffSheet(activity, ui).also { it.show(sheets.getInt("off")) }
        sheets.getString("folder")?.let { ProductReceiveFolder.edit(activity, it) }
        @Suppress("DEPRECATION")
        sheets.getParcelable<Parcelable>("cacheLimit")?.let { storage?.typeLimit(it) }
        sheets.getString("player")?.let { home?.openPlayer(it) }
    }

    override fun snack(message: String, action: String?, run: (() -> Unit)?) {
        if (action == null && run == null && HelperWords.looksLikeFailure(message)) {
            ui.toast(message, UiText.text("문제 진단")) { openDopp(HelperOrigin.Problem(message)) }
        } else if (action != null || home?.say(message) != true) ui.toast(message, action, null, run)
    }

    private val barTick: Runnable = Runnable { if (!activity.isFinishing && barSubscription.active) refresh() }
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
        if (V4Destinations.settingsOf(destination) == "storage" || destination == V4Tab.SETTINGS.id)
            ProductStorageModel.refresh(activity)
    }

    override fun pause() {
        inFront = false
        findSheet.pause()
        barSubscription.pause()
        watchHelper(false)
        home?.front(false)
        dock.pause()
    }

    override fun resume() {
        inFront = true
        MacFindRuntime.front(findSheet, back.current == V4Tab.HOME.id)
        openedAt = SystemClock.elapsedRealtime()
        reopening?.let { reopening = null; notices.reopen(); reopen(it) }
        dock.resume()
        home?.front(true)
        barSubscription.resume()
        watchHelper(true)
        showNews()
    }

    override fun findSoundPicked(uri: android.net.Uri?) = findSheet.picked(uri)

    override fun destroy() {
        findSheet.destroy()
        barSubscription.pause()
        watchHelper(false)
        chat?.leave()
        shellApproval?.dismiss()
        runPause?.dismiss()
        keyOffer?.dismiss()
        planNotice?.dismiss()
        news?.dismiss()
        notices.dismiss()
        renaming?.dismiss()
        offSheet?.dismiss()
        ProductReceiveFolder.dismiss()
        home?.leave()
        dock.destroy()
        handler.removeCallbacksAndMessages(null)
    }

    override fun open(target: String, askPermission: Boolean) {
        if (target == V4MacButton.FIND.id) {
            MacControlClient.findMac()
            return
        }
        pendingPermission = if (askPermission) target.removePrefix("f:") else null
        navigate(V4Route.resolve(target))
    }

    private fun navigate(destination: String) {
        back.open(destination)
        readStorageFor(destination)
        render(force = true)
    }

    private fun openConnection() = navigate(V4Destinations.CONNECTION)

    private fun openDopp(origin: HelperOrigin? = null) {
        forgotten = false
        if (chat == null) askedFrom = back.current
        if (chat == null || origin != null) HelperScreenModel.actions?.opened(origin ?: askedScreen())
        navigate(V4Destinations.DOPP)
    }

    private fun askedScreen() = HelperOrigin.Screen(askedFrom, screenTitle(askedFrom))

    override fun onBack(): Boolean {
        if (chat?.back() == true || home != null && dock.back()) return true
        if (back.back() == null) return false
        pendingPermission = null
        render(force = true)
        return true
    }

    override fun refresh() {
        home?.refresh()
        refreshers.toList().forEach { it() }
        schedule()
    }

    private fun schedule() {
        handler.removeCallbacks(barTick)
        if (!barSubscription.active) return
        val frame = connectionFrame()
        val settles = V4HomeFace.settlesIn(RelayRuntimeState.connection.phase, sinceAsked(), sinceOpened()).takeIf { frame.state == ProductConnectionActions.State.WAITING }
        V4BarSchedule.delay(listOfNotNull(frame.nextDelay, settles).minOrNull())?.let { handler.postDelayed(barTick, it) }
    }

    override fun render(force: Boolean) {
        if (activity.isFinishing) return
        val destination = back.current
        if (inFront) MacFindRuntime.front(findSheet, destination == V4Tab.HOME.id)
        if (chat != null && renderedKey == destination) return
        keepPlace()
        placed = false
        val start = back.place
        home?.leave()
        home = null
        storage = null
        chat?.leave()
        chat = null
        refreshers.clear()
        root.column.removeAllViews()
        val page: ScrollView
        if (destination == V4Tab.HOME.id) {
            val next = V4Home(host, dock, lock, find)
            home = next
            page = next.scroll
            root.column.addView(next.view, LinearLayout.LayoutParams(-1, 0, 1f))
            next.front(inFront)
        } else if (destination == V4Destinations.DOPP || destination == V4Destinations.MAC_CHAT) {
            showChat(destination, start)
            return
        } else {
            val opened = openedPage(destination)
            page = opened.scroll
            root.column.addView(opened, LinearLayout.LayoutParams(-1, 0, 1f))
        }
        scroll = page
        renderedKey = destination
        schedule()
        root.beforeDrawing {
            if (scroll === page) { page.scrollTo(0, start); placed = true }
            true
        }
        pendingPermission?.let { feature ->
            pendingPermission = null
            page.post { callbacks.requestAccess(feature) }
        }
    }

    private fun showChat(destination: String, start: Int) {
        val saved = chatSaved
        chatSaved = null
        if (forgotten && destination == V4Destinations.DOPP) {
            forgotten = false
            HelperScreenModel.actions?.opened(askedScreen())
        }
        val close = { if (!onBack()) activity.finish() }
        val next = if (destination == V4Destinations.MAC_CHAT) V4MacChat(activity, ui, start, close)
            else V4DoppPage(activity, ui, { navigate(V4Destinations.settings(it)) },
                { if (it == V4Destinations.TODAY) notices.show(false) else navigate(it) }, start, saved, close)
        chat = next
        scroll = null
        renderedKey = destination
        root.column.addView(V4ChatViewport(next.page, ui), LinearLayout.LayoutParams(-1, 0, 1f))
        schedule()
    }

    private fun openedPage(destination: String): ProductPage {
        val title = screenTitle(destination)
        val helper = V4Destinations.settingsOf(destination)?.let { V4HelperPages.owns(it) } != true
        val add = if (destination == V4Destinations.CONNECTION) listOf(ui.iconButton("plus", UiText.text("다른 Mac 추가")) { addMac() }) else emptyList()
        val end = add + (if (helper) listOf(helperButton()) else emptyList()) + notices.end(destination) + settingsPages.end(destination)
        return ui.page(title, end, settingsPages.field(destination)) {
            if (!onBack()) activity.finish()
        }.apply {
            if (notices.fill(destination, this)) return@apply
            val content = buildPage(destination)
            storage = content as? ProductStoragePage
            if (showsFeatures) callbacks.continuationViews().forEachIndexed { index, view -> content.addView(view, index) }
            body.addView(content)
            if (destination == V4Destinations.HOME_EDIT) subtitle(UiText.text("켠 것만 홈에 보여요."))
        }
    }

    private fun screenTitle(destination: String): String = V4Destinations.settingsOf(destination)?.let { V4HelperPages.titles[it] }?.let { UiText.text(it) }
        ?: settingsPages.title(destination)
        ?: V4Tab.of(destination)?.let { UiText.text(it.title) }
        ?: notices.title(destination)
        ?: V4Destinations.settingsOf(destination)?.let { UiText.text("설정") }
        ?: when (destination) {
            V4Destinations.CONNECTION -> UiText.text("연결", "page")
            V4Destinations.DOWNLOAD -> UiText.text("미리 받아 둘 것")
            V4Destinations.DOPP -> UiText.text("Dopp")
            V4Destinations.MAC_CHAT -> UiText.text("Mac 대화")
            else -> UiText.text("홈 편집")
        }

    private fun helperButton() = ui.iconButton("helper", UiText.text("Dopp에게 묻기")) { openDopp() }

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
            notices.arrive(local.androidrelay.companion.product.DoppReminders.openSorted)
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
        planNotice = dialogs.planNotice { planNotice = null }
    }

    private fun showNews() {
        if (news != null || activity.isFinishing || back.current != V4Tab.HOME.id) return
        val editions = WhatsNew.unread(activity, settings.prefs)
        if (editions.isEmpty()) return
        news = V4WhatsNew(activity, ui).show(editions) {
            news = null
            WhatsNew.close(activity, settings.prefs)
        }
    }

    private fun showShellApproval(card: HelperShellApproval?) {
        if (card?.id == shellApprovalId || activity.isFinishing) return
        shellApprovalId = card?.id
        shellApproval?.dismiss()
        shellApproval = card?.let { dialogs.shellApproval(it) }
        if (card != null) V4HelperNotice.clearCard(activity)
    }

    private fun showRunPause(card: HelperPauseCard?) {
        if (card?.id == runPauseId || activity.isFinishing) return
        runPauseId = card?.id
        runPause?.dismiss()
        runPause = card?.let { dialogs.pause(it) }
        if (card != null) V4HelperNotice.clearCard(activity)
    }

    private fun openNotifiedCard() {
        val opened = HelperScreenModel.openedCard ?: return
        HelperScreenModel.openedCard = null
        val state = HelperScreenModel.state
        if (opened.isNotEmpty() && (state.shellApproval?.id == opened || state.runPause?.id == opened)) return
        openDopp()
    }

    private fun showKeyOffer(offer: HelperKeyOffer?) {
        if (offer?.id == keyOfferId || activity.isFinishing) return
        keyOfferId = offer?.id
        keyOffer?.dismiss()
        keyOffer = offer?.let { dialogs.offerKey(it) }
        if (offer != null) V4HelperNotice.clearKeyOffer(activity)
    }

    private fun buildPage(destination: String): LinearLayout {
        V4Destinations.featureOf(destination)?.let { return settingsPages.page(destination) }
        V4Destinations.settingsOf(destination)?.let { return if (V4HelperPages.owns(it)) helperPages.page(it) else settingsPages.page(destination) }
        return when (destination) {
            V4Tab.FEATURES.id, V4Tab.SETTINGS.id -> settingsPages.page(destination)
            V4Destinations.CONNECTION -> V4Connection(host) { showRenameSheet(it) }.also { page -> refreshers += { page.refresh() } }.view
            V4Destinations.DOWNLOAD -> pages.contentDownloadGroup()
            else -> V4HomeEdit(host).view
        }
    }

    private fun label(text: String) = ui.sectionCaption(text)

    private fun group(rows: List<View>) = ui.panel(*rows.toTypedArray())

    private fun connectionFrame(now: Long = System.currentTimeMillis()): ProductConnectionActions.Frame {
        val seen = ProductRuntime.lastMacSeen
        val direct = RelayRuntimeState.isConnected
        val linked = ProductConnectionFreshness.isConnected(true, direct, seen, now)
        val off = settings.offUntil
        return ProductConnectionActions.frame(settings.connectionEnabled, settings.pausedUntil, now, linked, direct, seen,
            off, if (now < off) PhoneOff.stateText(activity, off) else "")
    }

    private fun sinceAsked() = askedAt?.let { SystemClock.elapsedRealtime() - it }

    private fun sinceOpened() = SystemClock.elapsedRealtime() - openedAt

    private fun homeFace(): V4HomeFace {
        val profiles = runCatching { RelayConfigurationStore.loadProfiles(activity) }.getOrNull()
        val primary = primaryProfile()
        val unread = profiles == null || RelayConfigurationStore.readFailure != null
        val phase = RelayRuntimeState.connection.phase
        return V4HomeFace.of(unread || !profiles.isNullOrEmpty(), macName(), connectionFrame(), ProductRuntime.macBattery,
            V4HomeFace.connecting(phase, sinceAsked(), sinceOpened()),
            if (unread) UiText.text("연결 정보를 읽지 못했어요")
            else V4HomeFace.reason(phase, PhoneNetwork.away(activity), settings.mobileDataEnabled, primary?.configuration?.localOnly == true),
            choose = noMacOn(profiles))
    }

    private fun noMacOn(profiles: List<RelayPairingProfile>?) = !profiles.isNullOrEmpty() && profiles.none { it.enabled }

    private fun macName(): String = ProductRuntime.macName.ifBlank { primaryProfile()?.displayName ?: "Mac" }

    private fun phoneName(): String =
        runCatching { android.provider.Settings.Global.getString(activity.contentResolver, "device_name") }.getOrNull()
            ?.takeIf { it.isNotBlank() } ?: android.os.Build.MODEL

    private fun addMac() {
        ProductConnectGuideActivity.start(activity, another = primaryProfile() != null)
    }

    private fun runConnection(action: ProductConnectionActions.Action) {
        val result = runCatching {
            when (action) {
                ProductConnectionActions.Action.PAUSE -> { stopSharing(action, 3_600) { settings.pause() }; return }
                ProductConnectionActions.Action.DISCONNECT -> { stopSharing(action, 0) { settings.disconnect() }; return }
                ProductConnectionActions.Action.RESUME -> { askedAt = SystemClock.elapsedRealtime(); callbacks.resumeConnection() }
                ProductConnectionActions.Action.CONNECT -> {
                    val waiting = connectionFrame().state == ProductConnectionActions.State.WAITING
                    if (waiting && noMacOn(RelayConfigurationStore.loadProfiles(activity))) { snack(UiText.text(V4HomeFace.CHOOSE)); return }
                    askedAt = SystemClock.elapsedRealtime()
                    callbacks.resumeConnection()
                    if (waiting) settings.retryRelayConnection()
                }
                ProductConnectionActions.Action.TURN_OFF -> { offSheet = ProductOffSheet(activity, ui).also { it.show() }; return }
                ProductConnectionActions.Action.TURN_ON -> { askedAt = SystemClock.elapsedRealtime(); settings.turnOn(); local.androidrelay.companion.QuickShareNotificationActions.clearDisconnected(activity) }
            }
        }
        if (result.isFailure) { snack(UiText.text("처리하지 못했어요. 다시 시도해 주세요.")); return }
        refresh()
        if (home == null) snack(if (action == ProductConnectionActions.Action.TURN_ON && !settings.connectionEnabled) UiText.text("연결을 끊어 두었어요")
            else ProductConnectionActions.result(action))
    }

    private fun stopSharing(action: ProductConnectionActions.Action, seconds: Long, stop: () -> Unit) = PhoneOff.tellFarMacs(seconds) {
        val stopped = runCatching(stop).isSuccess
        if (activity.isDestroyed) return@tellFarMacs
        if (!stopped) { snack(UiText.text("처리하지 못했어요. 다시 시도해 주세요.")); return@tellFarMacs }
        refresh()
        snack(ProductConnectionActions.result(action), ProductConnectionActions.undoLabel()) { runConnection(ProductConnectionActions.Action.RESUME) }
    }


    private fun primaryProfile(): RelayPairingProfile? = runCatching {
        val primary = RelayConfigurationStore.primaryPairingID(activity)
        RelayConfigurationStore.loadProfiles(activity).firstOrNull { it.pairingID == primary }
    }.getOrNull()

    private fun showRenameSheet(profile: RelayPairingProfile, typed: String? = null) {
        renaming = V4RenameSheet(host, profile, typed) { renaming = null }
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
