package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.widget.CompoundButton
import android.widget.LinearLayout
import android.widget.Toast
import local.androidrelay.companion.UiText
import local.androidrelay.companion.adb.AdbSetupGuide
import local.androidrelay.companion.adb.adbSetupState
import local.androidrelay.companion.bridge.NativeLANNetwork
import local.androidrelay.companion.bridge.NativeLANRuntime
import local.androidrelay.companion.product.*
import local.androidrelay.companion.product.send.Sending
import local.androidrelay.companion.relay.PathManager
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayExecution
import local.androidrelay.companion.relay.RelayPairingProfile
import local.androidrelay.companion.relay.RelayPhoneSessions
import local.androidrelay.companion.relay.RelayRuntimeState
import local.androidrelay.companion.relay.RelaySerialQueue
import local.androidrelay.companion.sharing.OutgoingFileStore
import local.androidrelay.companion.sharing.SharedFileManifest
import java.util.concurrent.Executor

internal class V4Connection(private val host: V4Host, private val rename: (RelayPairingProfile) -> Unit) {
    private data class Mac(val id: String, val name: String, val primary: Boolean, val enabled: Boolean, val kind: MacKind, val line: String, val detail: String)

    private val activity: Activity = host.activity
    private val settings = host.settings
    private val ui = host.ui
    private val theme = ui.theme
    private val handler = Handler(Looper.getMainLooper())
    private val removals = PairingReceiptRemoval(RelayExecution.inbound, Executor { handler.post(it) }, settings::removeMac)
    private var saved: Map<String, RelayPairingProfile> = emptyMap()
    private var macs: List<Mac>? = null
    private var drawn: List<String>? = null
    private var built = false
    private var waiting: Map<String, WaitingFiles> = emptyMap()
    private var shown = false
    private val reads = RelaySerialQueue(RelayExecution.inbound)
    private var listed = emptyMap<String, List<SharedFileManifest>>()
    private val preparing = { readWaiting(refreshFiles = false) }
    private val reload = Runnable { if (shown) readWaiting() }
    private val transfers: () -> Unit = { handler.removeCallbacks(reload); handler.post(reload) }
    private var sheet: Dialog? = null
    private val writers = ArrayList<() -> Unit>()
    val view: LinearLayout = ui.column()

    init {
        refresh()
        view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(attached: View) {
                shown = true
                ProductSignals.addTransferListener(transfers)
                Sending.watch(preparing)
                readWaiting()
            }
            override fun onViewDetachedFromWindow(detached: View) {
                shown = false
                ProductSignals.removeTransferListener(transfers)
                Sending.unwatch(preparing)
                sheet?.dismiss()
            }
        })
    }

    fun refresh() {
        read()
        val next = macs?.map { it.id + if (it.primary) "*" else "" }
        if (built && next == drawn) writers.forEach { it() } else {
            built = true
            drawn = next
            build()
            if (shown) readWaiting()
        }
    }

    private fun read() {
        val profiles = runCatching { RelayConfigurationStore.loadProfiles(activity) }.getOrNull()
        val primary = runCatching { RelayConfigurationStore.primaryPairingID(activity) }
        val known = profiles?.takeIf { primary.isSuccess && RelayConfigurationStore.readFailure == null }
        saved = known.orEmpty().associateBy { it.pairingID }
        macs = known?.map { mac(it, it.pairingID == primary.getOrNull()) }
    }

    private fun mac(profile: RelayPairingProfile, primary: Boolean): Mac {
        val id = profile.pairingID
        val localOnly = profile.configuration.localOnly
        val paths = RelayPhoneSessions.current(id)?.paths
        val path = paths?.kind.takeIf { paths?.current != null && (!localOnly || it?.nearby == true) }
        val hold = ProductMacConnectionPresentation.phoneHold(activity, settings)
        val status = ProductMacConnectionPresentation.status(profile.enabled, settings.connected, settings.mobileDataEnabled,
            RelayRuntimeState.connection(id), System.currentTimeMillis(), SystemClock.elapsedRealtime(),
            localOnly = localOnly, authenticatedPath = path != null, phoneHold = hold)
        val unreachable = profile.enabled && settings.connected && path == null && NativeLANRuntime.hasLocalSignal
        val battery = ProductRuntime.macBattery.takeIf { primary }
        val line = when {
            primary && host.face().screen == V4HomeFace.Screen.CONNECTING -> host.face().line
            else -> V4MacWords.line(profile.enabled, hold, path, battery?.chip(), primary && host.face().usable,
                if (path == PathManager.Kind.LAN) NativeLANRuntime.networkFor(paths?.current) else NativeLANNetwork.NETWORK)
        }
        return Mac(id, profile.displayName, primary, profile.enabled, MacKind.of(battery, ProductHomeLayout.macKind(activity, id), profile.name.ifBlank { profile.displayName }), line,
            V4MacWords.detail(status, primary, unreachable))
    }

    private fun build() {
        writers.clear()
        view.removeAllViews()
        val list = macs
        if (list == null) {
            view.addView(ui.empty(UiText.text("저장된 Mac을 읽지 못했어요. 연결 정보는 바꾸지 않았어요.")))
            view.addView(ui.mainButton(UiText.text("다시 시도")) { refresh() }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
            return
        }
        if (list.isEmpty()) {
            view.addView(ui.empty(UiText.text("아직 연결한 Mac이 없어요")))
            view.addView(ui.mainButton(UiText.text("Mac 연결하기")) { host.addMac() }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
        } else {
            cards(list)
            view.addView(controls(), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12); bottomMargin = theme.dp(20) })
            list.firstOrNull { it.primary }?.let { view.addView(own(it.id, list.size == 1)) }
        }
        away()
        keep()
        if (list.size > 1 || list.any { !it.enabled }) others(list)
        state(list)
        if (list.size == 1) {
            view.addView(ui.space(30))
            view.addView(ui.panel(ui.row(UiText.text("연결 정보 삭제"), mark = ProductMark.NONE, action = { saved[list.single().id]?.let(::remove) })))
        }
    }

    private fun current(id: String) = macs?.firstOrNull { it.id == id }

    private fun follow(write: () -> Unit) { write(); writers += write }

    private fun cards(list: List<Mac>) {
        val columns = if (theme.roomForControls < NARROW_DP) 1 else 2
        list.chunked(columns).forEachIndexed { index, line ->
            view.addView(LinearLayout(activity).apply {
                line.forEachIndexed { at, mac ->
                    val card = ProductMacCard(activity, ui) { choose(mac.id) }
                    addView(card, LinearLayout.LayoutParams(0, -1, 1f).apply { if (at > 0) marginStart = theme.dp(8) })
                    follow { current(mac.id)?.let { card.show(it.kind, it.name, it.line, it.primary) } }
                }
                if (list.size > 1 && line.size < columns) addView(View(activity), LinearLayout.LayoutParams(0, 0, 1f).apply { marginStart = theme.dp(8) })
            }, LinearLayout.LayoutParams(-1, -2).apply { if (index > 0) topMargin = theme.dp(8) })
        }
    }

    private fun choose(id: String) {
        val mac = current(id) ?: return
        if (mac.primary) return
        change {
            if (!mac.enabled) settings.setMacConnectionEnabled(id, true)
            settings.selectPrimaryMac(id)
        }
    }

    private fun controls(): View {
        val box = ui.column()
        var offered: List<ProductConnectionActions.Action>? = null
        follow {
            val actions = host.frame().display.actions
            if (actions != offered) {
                offered = actions
                box.removeAllViews()
                val main = actions.first().takeIf { it != ProductConnectionActions.Action.DISCONNECT }
                val rest = if (main != null && actions.size > 3) actions.drop(1) else actions
                if (rest.size < actions.size) box.addView(button(main!!, true), LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(8) })
                box.addView(line(rest.map { button(it, it == main) }))
            }
        }
        return box
    }

    private fun button(action: ProductConnectionActions.Action, main: Boolean): View {
        val run = { host.run(action) }
        return if (main) ui.mainButton(ProductConnectionActions.label(action), run)
            else ui.ghostButton(ProductConnectionActions.label(action), danger = ProductConnectionActions.ends(action), action = run)
    }

    private fun line(buttons: List<View>): View = if (theme.roomForControls < NARROW_DP) ui.actionRow(*buttons.toTypedArray())
        else LinearLayout(activity).apply {
            buttons.forEachIndexed { index, button ->
                addView(button, (if (index == 0) LinearLayout.LayoutParams(0, -1, 1f) else LinearLayout.LayoutParams(-2, -1)).apply { if (index > 0) marginStart = theme.dp(8) })
            }
        }

    private fun own(id: String, single: Boolean) = ui.panel().apply {
        val name = ui.row(UiText.text("이름 바꾸기"), mark = ProductMark.NONE, action = { saved[id]?.let(rename) })
        follow { name.showValue(current(id)?.name) }
        addView(name)
        addView(waitingRow(id, if (single) true else null))
    }

    private fun waitingRow(id: String, main: Boolean?): View {
        val row = ui.row("", trailing = ui.smallButton(UiText.text("보내기 취소")) { waiting[id]?.let { readWaiting(it::withdraw) } })
        follow {
            val files = waiting[id]
            row.visibility = if (files == null) View.GONE else View.VISIBLE
            if (files != null) {
                row.title.text = files.label()
                row.showDetail(UiText.text(files.detail(main ?: (current(id)?.primary == true))))
            }
        }
        return row
    }

    private fun away() {
        view.addView(ui.sectionCaption(UiText.text("밖에 있을 때")))
        view.addView(ui.panel().apply {
            val internet = ui.switchRow(UiText.text("인터넷으로 연결"), settings.mobileDataEnabled, UiText.text("같은 Wi-Fi가 아니어도 이어져요")) {
                if (it != settings.mobileDataEnabled) settings.setMobileData(it)
            }
            follow { internet.toggle?.isChecked = settings.mobileDataEnabled }
            addView(internet)
            if (activity.packageManager.getLaunchIntentForPackage(TailscaleAddress.PACKAGE) != null) {
                addView(tailscale())
                addView(ui.row(UiText.text(V4TailscaleSteps.TITLE), action = { activity.startActivity(Intent(activity, V4TailscaleGuideActivity::class.java)) }))
            }
            lateinit var pause: ProductRow
            pause = ui.switchRow(UiText.text("모바일 데이터에서는 알림 멈춤"), settings.pauseNotificationsOnCellular) {
                val saved = if (it != settings.pauseNotificationsOnCellular) settings.setPauseNotificationsOnCellular(it) else true
                if (!saved) {
                    pause.toggle?.isChecked = settings.pauseNotificationsOnCellular
                    ui.toast(UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."))
                }
            }
            follow { pause.toggle?.isChecked = settings.pauseNotificationsOnCellular }
            addView(pause)
            val ahead = ui.row(UiText.text("미리 받아 둘 것"), action = { host.go(V4Destinations.DOWNLOAD) })
            follow { ahead.showValue(V4MacWords.ahead(settings.automaticContentSync, settings.allowCellularContentSync)) }
            addView(ahead)
        })
    }

    private fun tailscale(): View {
        fun on() = TailscaleAddress.inUse(activity)
        lateinit var toggle: CompoundButton
        var changing: Runnable? = null
        toggle = ui.toggle(on(), "Tailscale") { wanted ->
            if (changing != null || wanted != on()) {
                changing?.let { toggle.removeCallbacks(it) }
                activity.sendBroadcast(Intent(TailscaleAddress.PACKAGE + if (wanted) ".CONNECT_VPN" else ".DISCONNECT_VPN").setClassName(TailscaleAddress.PACKAGE, TailscaleAddress.PACKAGE + ".IPNReceiver"))
                changing = Runnable {
                    changing = null
                    val actual = on()
                    toggle.isChecked = actual
                    if (toggle.isAttachedToWindow && actual != wanted) host.say(UiText.text("바꾸지 못했어요. Tailscale 앱에서 확인해 주세요"), UiText.text("열기")) {
                        activity.packageManager.getLaunchIntentForPackage(TailscaleAddress.PACKAGE)?.let(activity::startActivity)
                    }
                }.also { toggle.postDelayed(it, VPN_WAIT_MS) }
            }
        }
        follow { if (changing == null) toggle.isChecked = on() }
        return ui.row("Tailscale", UiText.text("삼성 월렛처럼 VPN을 막는 앱을 쓸 땐 잠시 꺼 두세요"), toggle)
    }

    private fun keep() {
        view.addView(ui.sectionCaption(UiText.text("연결 유지")))
        view.addView(ui.panel().apply {
            if (V4Capabilities.remoteResume) {
                val resume = ui.switchRow(UiText.text("Mac에서 다시 연결 허용"), V4Capabilities.allowMacResume(settings.prefs)) { on ->
                    if (on != V4Capabilities.allowMacResume(settings.prefs)) change { settings.setAllowMacResume(on) }
                }
                follow { resume.toggle?.isChecked = V4Capabilities.allowMacResume(settings.prefs) }
                addView(resume)
            }
            val battery = ui.row(UiText.text("배터리 제한 없이 실행"), mark = ProductMark.OUTSIDE, action = { activity.startActivity(ProductAccess.backgroundConnection(activity)) })
            follow { battery.showState(ProductState.permission(ProductAccess.backgroundAllowed(activity))) }
            addView(battery)
            val adb = ui.row(UiText.text("ADB 페어링"), action = { ProductAccess.openAdbSettings(activity) })
            follow {
                val state = adbSetupState(activity)
                val ready = AdbSetupGuide.ready(state)
                adb.showValue(if (ready) UiText.text("끝남") else null)
                adb.showDetail(if (ready) "" else UiText.text(AdbSetupGuide.summary(state, V4FeatureAccess.reachedByAdb())))
                if (adb.isEnabled != state.supported) ui.enabled(adb, state.supported)
            }
            addView(adb)
            val pause = ui.row(UiText.text(V4SettingsLayout.titles.getValue(V4SettingsLayout.DEBUGGING)),
                action = { host.go(V4Destinations.settings(V4SettingsLayout.DEBUGGING)) })
            follow { pause.showValue(V4DebuggingPausePage.value(activity)) }
            addView(pause)
        })
    }

    private fun others(list: List<Mac>) {
        view.addView(ui.sectionCaption(UiText.text("함께 연결할 Mac")))
        view.addView(ui.panel(*list.map { mac ->
            val row = ui.switchRow(mac.name, mac.enabled, mac.detail, page = { details(mac.id) }) { on ->
                if (on != current(mac.id)?.enabled) change { settings.setMacConnectionEnabled(mac.id, on) }
            }
            follow {
                val now = current(mac.id) ?: return@follow
                if (row.title.text.toString() != now.name) {
                    row.title.text = now.name
                    row.toggle?.contentDescription = now.name
                }
                row.showDetail(now.detail)
                row.toggle?.isChecked = now.enabled
            }
            row
        }.toTypedArray()))
        view.addView(ui.note(UiText.text("클립보드, 파일 보내기, Mac 조작은 기본 Mac에서 써요. 다른 Mac에도 잠금 화면에 공개되는 알림 내용은 보내요.")))
    }

    private fun details(id: String) {
        val mac = current(id) ?: return
        val rows = ui.sheetRows()
        fun row(title: String, action: () -> Unit) = ui.row(UiText.text(title), mark = ProductMark.NONE, action = { sheet?.dismiss(); action() })
        if (!mac.primary) rows.addView(row("기본 Mac으로 쓰기") { choose(id) })
        rows.addView(row("이 Mac만 연결") { change { settings.switchToMac(id) } })
        rows.addView(waitingRow(id, null))
        val live = writers[writers.lastIndex]
        rows.addView(row("이름 바꾸기") { saved[id]?.let(rename) })
        rows.addView(row("연결 정보 삭제") { saved[id]?.let(::remove) })
        sheet = ui.sheet(mac.name, content = rows, onDismiss = { writers.remove(live); sheet = null })
    }

    private fun state(list: List<Mac>) {
        view.addView(ui.sectionCaption(UiText.text("지금 상태")))
        view.addView(ui.panel().apply {
            val network = ui.valueRow(UiText.text("폰 네트워크"))
            follow { network.showValue(PhoneNetwork.label(PhoneNetwork.kind(activity))) }
            addView(network)
            val battery = ui.valueRow(UiText.text("폰 배터리"))
            follow { battery.showValue(V4MacWords.phoneBattery(activity)) }
            addView(battery)
            addView(dataUse())
            val server = ui.row(UiText.text("연결 서버"))
            follow { server.showDetail(server()) }
            addView(server)
            if (list.isNotEmpty()) {
                val again = ui.row(UiText.text("지금 다시 연결"), mark = ProductMark.NONE, action = {
                    settings.retryRelayConnection()
                    host.say(UiText.text("다시 연결하는 중이에요"))
                })
                follow { again.visibility = if (settings.connected && macs?.any { it.enabled } == true) View.VISIBLE else View.GONE }
                addView(again)
            }
        })
    }

    private fun server(): String {
        val configuration = runCatching { RelayConfigurationStore.load(activity) }.getOrNull()
        return when {
            RelayConfigurationStore.readFailure != null -> UiText.text("연결 정보를 읽지 못했어요")
            configuration?.localOnly == true -> UiText.text("기본 Mac은 USB나 같은 Wi-Fi로 연결해요. 인터넷 연결은 해당 Mac에서 따로 설정해 주세요.")
            !settings.mobileDataEnabled -> UiText.text("인터넷 연결 꺼짐")
            !settings.connected -> ProductMacConnectionPresentation.phoneHold(activity, settings) ?: UiText.text("연결을 잠시 멈췄어요")
            configuration != null -> RelayConnectionPresentation.detail(RelayRuntimeState.connection, System.currentTimeMillis(), SystemClock.elapsedRealtime())
            else -> UiText.text(if (saved.isEmpty()) "Mac에서 먼저 페어링해 주세요" else V4HomeFace.CHOOSE)
        }
    }

    private fun dataUse(): View {
        val row = ui.row(DataUsagePresentation.title())
        follow {
            val reading = ProductDataUsage.today(activity)
            row.showValue(DataUsagePresentation.value(reading))
            row.showDetail(DataUsagePresentation.detail(reading))
        }
        return row
    }

    private fun readWaiting(change: (OutgoingFileStore) -> Unit = {}, refreshFiles: Boolean = true) {
        val ids = saved.keys.toList()
        reads.submit {
            val store = runCatching { if (refreshFiles) OutgoingFileStore(activity.applicationContext) else null }
            val changed = store.mapCatching { it?.let(change) }
            val read = store.mapCatching { value ->
                if (value != null) listed = value.waitingByMac()
                WaitingFiles.of(ids, Sending::left) { listed[it].orEmpty() }
            }
            handler.post {
                if (!shown || activity.isDestroyed) return@post
                if (changed.isFailure) host.say(UiText.text("취소하지 못했어요. 다시 시도해 주세요."))
                read.onSuccess { if (it != waiting) { waiting = it; refresh() } }
            }
        }
    }

    private fun change(action: () -> Unit) {
        if (runCatching(action).isFailure) ui.help(UiText.text("Mac 연결을 바꾸지 못했어요"), UiText.text("저장된 Mac과 지금 연결 상태를 확인한 뒤 다시 시도해 주세요."))
        host.refresh()
    }

    private fun remove(profile: RelayPairingProfile) {
        if (removals.contains(profile.pairingID)) return
        ui.confirm(UiText.format("{0} 연결 정보를 삭제할까요?", profile.displayName),
            UiText.text("선택한 Mac의 연결 정보와 이 Mac으로 보낼 대기 파일을 삭제해요. 다른 Mac과 받은 파일은 그대로 남아요. 다시 쓰려면 해당 Mac에서 페어링해 주세요."),
            UiText.text("삭제"), danger = true) {
            removals.start(profile.pairingID) { result ->
                if (!shown || activity.isDestroyed) return@start
                if (result.isFailure) ui.help(UiText.text("Mac 연결을 바꾸지 못했어요"),
                    UiText.text("연결 정보 삭제를 마치지 못했어요. 저장 상태를 확인한 뒤 다시 시도해 주세요."))
                host.refresh()
            }
        }
    }

    internal data class WaitingFiles(val ids: List<String>, val bytes: Long, val orders: List<String> = emptyList(), val left: Int = 0) {
        constructor(files: List<SharedFileManifest>, more: Pair<List<String>, Int> = NONE) :
            this(files.map { it.transferID }, files.sumOf { it.byteCount }, more.first, more.second)

        fun withdraw(store: OutgoingFileStore) {
            if (orders.isNotEmpty()) Sending.line?.cancel(orders)
            ids.forEach(store::withdraw)
        }
        fun label() = if (left > 0) UiText.format("보낼 항목 {0}개", ids.size + left) else UiText.format("보낼 항목 {0}개, {1}", ids.size, ProductSize.text(bytes))
        fun detail(main: Boolean) = if (main) "연결되면 보내요" else "기본 Mac으로 선택하면 보내요"

        companion object {
            private val NONE = emptyList<String>() to 0

            fun of(macs: List<String>, more: (String) -> Pair<List<String>, Int> = { NONE }, files: (String) -> List<SharedFileManifest>): Map<String, WaitingFiles> =
                macs.associateWith { WaitingFiles(files(it), more(it)) }.filterValues { it.ids.size + it.left > 0 }
        }
    }

    private companion object {
        const val NARROW_DP = 300
        const val VPN_WAIT_MS = 8_000L
    }
}

internal object V4MacWords {
    fun line(enabled: Boolean, hold: String?, path: PathManager.Kind?, battery: String?, linked: Boolean,
        network: NativeLANNetwork = NativeLANNetwork.NETWORK): String = when {
        !enabled -> UiText.text("연결 안 함")
        hold != null -> hold
        path == null && !linked -> UiText.text("연결이 끊겼어요")
        else -> listOfNotNull(if (path == null) UiText.text("연결됨") else way(path, network), battery?.let { UiText.format("배터리 {0}", it) }).joinToString(", ")
    }

    fun detail(status: String, primary: Boolean, unreachable: Boolean): String {
        val now = if (unreachable) UiText.format("이 Wi-Fi에서 Mac을 찾지 못했어요. {0}", status) else status
        return if (primary) UiText.format("기본 Mac, {0}", if (UiText.language == "en" && !now.startsWith("Mac")) now.replaceFirstChar { it.lowercase() } else now) else now
    }

    private fun way(path: PathManager.Kind, network: NativeLANNetwork) = when (path) {
        PathManager.Kind.USB -> UiText.text("USB로 연결")
        PathManager.Kind.LAN -> UiText.text(network.label)
        PathManager.Kind.WIRELESS_ADB -> UiText.text("무선 디버깅")
        PathManager.Kind.RELAY_DIRECT, PathManager.Kind.RELAY_WSS -> UiText.text("인터넷")
    }

    fun ahead(automatic: Boolean, cellular: Boolean): String = UiText.text(when {
        !automatic -> "꺼짐"
        cellular -> "모바일 데이터에서도"
        else -> "Wi-Fi에서만"
    })

    fun phoneBattery(activity: Activity): String {
        val snapshot = local.androidrelay.companion.device.DeviceStateCollector.read(activity)
        val percent = snapshot.batteryPercent ?: return "--"
        return if (snapshot.isCharging) UiText.format("{0}%, 충전 중", percent) else "$percent%"
    }
}

internal object TailscaleAddress {
    const val PACKAGE = "com.tailscale.ipn"

    fun inUse(context: Context): Boolean {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        return connectivity.getNetworkCapabilities(connectivity.activeNetwork)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true &&
            connectivity.getLinkProperties(connectivity.activeNetwork)?.linkAddresses.orEmpty().any { owns(it.address.address) }
    }

    fun owns(address: ByteArray): Boolean = when (address.size) {
        4 -> address[0] == 100.toByte() && address[1].toInt() and 0xC0 == 0x40
        16 -> address.take(6) == listOf(0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0).map(Int::toByte)
        else -> false
    }
}
