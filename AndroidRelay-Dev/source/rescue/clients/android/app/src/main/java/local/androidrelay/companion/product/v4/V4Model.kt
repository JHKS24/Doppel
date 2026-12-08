package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.AccentPreset
import local.androidrelay.companion.product.ProductAccent
import local.androidrelay.companion.product.ProductConnectionActions


internal enum class V4Tab(val id: String, val title: String, val glyph: String) {
    HOME("home", "홈", "home"),
    FEATURES("features", "기능", "sliders"),
    SETTINGS("settings", "설정", "settings");

    companion object {
        fun of(destination: String): V4Tab? = entries.firstOrNull { it.id == destination }
    }
}

internal object V4Destinations {
    const val MAC_CONTROLS = "mac-controls"
    const val HOME_EDIT = "home-edit"
    fun feature(name: String) = "feature:$name"
    fun settings(id: String) = "settings:$id"
    fun featureOf(destination: String): String? = destination.removePrefix("feature:").takeIf { destination.startsWith("feature:") }
    fun settingsOf(destination: String): String? = destination.removePrefix("settings:").takeIf { destination.startsWith("settings:") }

    fun tabOf(destination: String): V4Tab = when {
        V4Tab.of(destination) != null -> V4Tab.of(destination)!!
        featureOf(destination) != null -> V4Tab.FEATURES
        settingsOf(destination) != null || destination == HOME_EDIT -> V4Tab.SETTINGS
        else -> V4Tab.HOME
    }
}

internal sealed class V4Route {
    data class Page(val destination: String) : V4Route()
    object MacSheet : V4Route()

    companion object {
        private val connectionEntries = setOf("connection", "연결", "a:pairing", "chip", "status", "pairing", "mac", "manage", "download")
        private val settingsSubs = setOf("storage", "monitor", "about", "diagnostics", "dev") + V4HelperPages.titles.keys

        fun resolve(entry: String): V4Route {
            val key = entry.removePrefix("f:")
            return when {
                entry in connectionEntries -> MacSheet
                key == "contacts" -> Page(V4Destinations.feature("calls"))
                key in V4Features.order -> Page(V4Destinations.feature(key))
                key == "guard" -> Page(V4Destinations.feature("screen"))
                key in settingsSubs -> Page(V4Destinations.settings(key))
                key == "features" || key == "permissions" -> Page(V4Tab.FEATURES.id)
                key == "macControls" || key == "a:control" -> Page(V4Destinations.MAC_CONTROLS)
                key == "homeEdit" || key == "homeedit" || key == "a:homeedit" -> Page(V4Destinations.HOME_EDIT)
                key == "settings" || key == "설정" -> Page(V4Tab.SETTINGS.id)
                else -> Page(V4Tab.HOME.id)
            }
        }
    }
}

internal class V4BackStack(start: String = V4Tab.HOME.id) {
    var current: String = start
        private set
    private val trail = ArrayList<String>()

    fun open(destination: String) {
        if (destination == current) return
        val seen = trail.lastIndexOf(destination)
        if (seen >= 0) while (trail.size > seen) trail.removeAt(trail.size - 1) else trail.add(current)
        current = destination
    }

    fun selectTab(tab: V4Tab) {
        trail.clear()
        if (tab != V4Tab.HOME) trail.add(V4Tab.HOME.id)
        current = tab.id
    }

    fun back(): String? {
        if (trail.isEmpty()) return null
        current = trail.removeAt(trail.size - 1)
        return current
    }

    fun save(): String = "v4|" + (trail + current).joinToString("|")

    companion object {
        fun restore(saved: String?): V4BackStack {
            if (saved == null || !saved.startsWith("v4|")) return V4BackStack()
            val parts = saved.removePrefix("v4|").split('|').filter { it.isNotBlank() }
            val stack = V4BackStack(parts.lastOrNull() ?: V4Tab.HOME.id)
            parts.dropLast(1).take(16).forEach { stack.trail.add(it) }
            return stack
        }
    }
}

internal object V4ConnectionBar {
    fun state(enabled: Boolean, pausedUntilMs: Long, nowMs: Long, linked: Boolean): ProductConnectionActions.State =
        ProductConnectionActions.state(enabled, pausedUntilMs, nowMs, linked)

    fun detail(state: ProductConnectionActions.State, minutesLeft: Long): String =
        ProductConnectionActions.stateText(state, minutesLeft)

    fun button(state: ProductConnectionActions.State): ProductConnectionActions.Action =
        if (state == ProductConnectionActions.State.CONNECTED) ProductConnectionActions.Action.DISCONNECT
        else ProductConnectionActions.actions(state).first()

    fun sheetActions(state: ProductConnectionActions.State): List<ProductConnectionActions.Action> =
        ProductConnectionActions.actions(state)

    fun dimsControls(state: ProductConnectionActions.State) =
        state == ProductConnectionActions.State.PAUSED || state == ProductConnectionActions.State.DISCONNECTED ||
            state == ProductConnectionActions.State.OFF

    fun undoable(action: ProductConnectionActions.Action) =
        action == ProductConnectionActions.Action.PAUSE || action == ProductConnectionActions.Action.DISCONNECT
}

internal data class V4CardDisplay(val name: String, val detail: String, val actions: List<ProductConnectionActions.Action>) {
    data class Changes(val name: Boolean, val detail: Boolean, val actions: Boolean) {
        val any get() = name || detail || actions
    }

    companion object {
        fun changes(shown: V4CardDisplay?, next: V4CardDisplay) =
            Changes(shown?.name != next.name, shown?.detail != next.detail, shown?.actions != next.actions)
    }
}

internal class V4LockRequest(
    private val ready: (local.androidrelay.companion.maccontrol.MacControlUiState) -> Boolean =
        local.androidrelay.companion.product.MacLockPresentation::ready,
    private val reason: (local.androidrelay.companion.maccontrol.MacControlUiState) -> String =
        local.androidrelay.companion.product.MacLockPresentation::subtitle,
    private val actions: Set<local.androidrelay.companion.maccontrol.MacControlAction> =
        setOf(local.androidrelay.companion.maccontrol.MacControlAction.LOCK),
) {
    private var waiting = false
    private var sent = false

    fun tap(state: local.androidrelay.companion.maccontrol.MacControlUiState, send: () -> Unit): String? {
        if (!ready(state)) return reason(state)
        waiting = true; sent = false
        send()
        return null
    }

    fun observe(state: local.androidrelay.companion.maccontrol.MacControlUiState): String? {
        if (!waiting) return null
        if (state.busy.any { it in actions }) { sent = true; return null }
        if (!sent && state.connected && state.supported) return null
        waiting = false
        return state.message
    }

    companion object {
        fun find() = V4LockRequest(local.androidrelay.companion.product.MacFindPresentation::ready,
            local.androidrelay.companion.product.MacFindPresentation::subtitle,
            setOf(local.androidrelay.companion.maccontrol.MacControlAction.FIND_MAC, local.androidrelay.companion.maccontrol.MacControlAction.STOP_FIND_MAC))
    }
}

internal enum class V4MacButton(val id: String, val title: String, val glyph: String, val offered: Boolean = true) {
    TRACKPAD("trackpad", "트랙패드", "pad"),
    LOCK("v4.lock", "잠그기", "lock"),
    FIND("v4.find", "찾기", "notifications"),
    MEDIA("v4.media", "미디어", "media"),
    SCREEN("v4.screen", "화면", "computer", offered = local.androidrelay.companion.relay.ReverseScreenStatus.OFFERED);

    companion object {
        val available: List<V4MacButton> get() = entries.filter { it.offered }
        fun shown(isShown: (String) -> Boolean): List<V4MacButton> = available.filter { isShown(it.id) }
    }
}

internal class V4VisibleObservation(
    private val addWindowListener: () -> Unit,
    private val removeWindowListener: () -> Unit,
    private val subscribe: () -> Unit,
    private val unsubscribe: () -> Unit,
) {
    var attached = false
        private set
    var observing = false
        private set

    fun attach(visible: Boolean) {
        if (attached) return
        attached = true
        addWindowListener()
        sync(visible)
    }

    fun visibilityChanged(visible: Boolean) { if (attached) sync(visible) }

    fun detach() {
        if (!attached) return
        attached = false
        removeWindowListener()
        if (observing) { observing = false; unsubscribe() }
    }

    private fun sync(visible: Boolean) {
        if (visible && !observing) { observing = true; subscribe() }
        else if (!visible && observing) { observing = false; unsubscribe() }
    }
}

internal class V4ScreenWork {
    private val generation = java.util.concurrent.atomic.AtomicInteger()
    private val tasks = ArrayList<java.util.concurrent.Future<*>>()

    val current get() = generation.get()

    fun begin(): Int {
        tasks.forEach { it.cancel(true) }
        tasks.clear()
        return generation.incrementAndGet()
    }

    fun track(task: java.util.concurrent.Future<*>) { tasks.removeAll { it.isDone }; tasks += task }

    fun isCurrent(value: Int) = value == generation.get()

    val pending get() = tasks.count { !it.isDone }
}

internal class V4PhotoJob<K> {
    private enum class Stage { RUNNING, READY, SHOWN, CANCELLED }
    private val lock = Any()
    private var stage = Stage.RUNNING
    private var prepared: List<String> = emptyList()
    private var remove: (String) -> Unit = {}

    val cancelled get() = synchronized(lock) { stage == Stage.CANCELLED }

    class Cancelled : java.io.InterruptedIOException("cancelled")

    val active: () -> Unit = { if (cancelled) throw Cancelled() }

    fun cancel(onWorker: (Runnable) -> Unit = { it.run() }) {
        val toClean = synchronized(lock) {
            when (stage) {
                Stage.RUNNING -> { stage = Stage.CANCELLED; emptyList() }
                Stage.READY -> { stage = Stage.CANCELLED; prepared }
                Stage.SHOWN, Stage.CANCELLED -> return
            }
        }
        if (toClean.isEmpty()) return
        val removeCopy = remove
        onWorker(Runnable { toClean.forEach { runCatching { removeCopy(it) } } })
    }

    fun run(items: List<K>, stage: (K) -> String, remove: (String) -> Unit): V4PhotoSend.Summary<K>? {
        synchronized(lock) { this.remove = remove }
        val results = ArrayList<Result<String>>()
        for (item in items) {
            if (cancelled) break
            results += runCatching { stage(item) }
        }
        val sent = results.mapNotNull { it.getOrNull() }
        val ready = synchronized(lock) {
            if (this.stage == Stage.CANCELLED) false else { this.stage = Stage.READY; prepared = sent; true }
        }
        if (!ready) {
            sent.forEach { runCatching { remove(it) } }
            return null
        }
        return V4PhotoSend.summarize(items, results)
    }

    fun take(): Boolean = synchronized(lock) {
        if (stage == Stage.READY) { stage = Stage.SHOWN; true } else false
    }
}

internal class V4PhotoSendGate<K> {
    var running: V4PhotoJob<K>? = null
        private set
    val busy get() = running != null

    fun start(): V4PhotoJob<K>? = if (running != null) null else V4PhotoJob<K>().also { running = it }

    fun finished(job: V4PhotoJob<K>): Boolean {
        if (running !== job) return false
        running = null
        return true
    }

    fun cancel(onWorker: (Runnable) -> Unit = { it.run() }) { running?.cancel(onWorker); running = null }
}

internal object V4PhotoBatches {
    class Finished(val job: V4PhotoJob<android.net.Uri>, val summary: V4PhotoSend.Summary<android.net.Uri>?,
        val store: local.androidrelay.companion.sharing.OutgoingFileStore?)
    val gate = V4PhotoSendGate<android.net.Uri>()
    private val worker by lazy { java.util.concurrent.Executors.newSingleThreadExecutor() }
    private val main by lazy { android.os.Handler(android.os.Looper.getMainLooper()) }
    private var waiting: Finished? = null
    private var listener: ((Finished) -> Boolean)? = null

    fun listen(show: (Finished) -> Boolean) {
        listener = show
        waiting?.let { waiting = null; hand(it) }
    }

    fun stopListening(show: (Finished) -> Boolean) { if (listener === show) listener = null }

    fun send(app: android.content.Context, uris: List<android.net.Uri>): Boolean {
        val job = gate.start() ?: return false
        worker.execute {
            val store = runCatching { local.androidrelay.companion.sharing.OutgoingFileStore(app) }
            val summary = job.run(uris, { uri -> store.getOrThrow().stage(uri, feature = "photos", authorize = job.active).transferID },
                { id -> store.getOrNull()?.acknowledge(id) })
            main.post { hand(Finished(job, summary, store.getOrNull())) }
        }
        return true
    }

    private fun hand(done: Finished) {
        if (listener?.invoke(done) != true) waiting = done
    }
}

internal object V4PhotoSend {
    data class Summary<K>(val sentIDs: List<String>, val failed: List<K>, val firstError: Throwable?)

    fun <K> summarize(items: List<K>, results: List<Result<String>>): Summary<K> {
        require(items.size == results.size)
        val failed = items.filterIndexed { index, _ -> results[index].isFailure }
        return Summary(results.mapNotNull { it.getOrNull() }, failed, results.firstOrNull { it.isFailure }?.exceptionOrNull())
    }

    fun <K> message(summary: Summary<K>, errorText: (Throwable) -> String): String {
        val sent = summary.sentIDs.size
        val failed = summary.failed.size
        return when {
            failed == 0 -> UiText.format("사진 {0}장을 Mac이 가져가도록 준비했어요", sent)
            sent == 0 -> errorText(summary.firstError ?: IllegalStateException()) + " " + UiText.text("못 보낸 사진은 선택해 뒀어요")
            else -> UiText.format("사진 {0}장을 준비했고 {1}장은 준비하지 못했어요. 못 보낸 사진은 선택해 뒀어요", sent, failed)
        }
    }
}

internal class V4DeliveryWatch(
    private val subscribe: () -> Unit,
    private val unsubscribe: () -> Unit,
    private val check: () -> Unit,
) {
    var active = false
        private set
    var checking = false
        private set
    var held = false
        private set

    fun start() {
        if (!active) { active = true; subscribe() }
        request()
    }

    fun signal() { if (active) request() }

    fun checkEnded() {
        checking = false
        if (active && held) { held = false; request() }
    }

    fun stop() {
        held = false
        if (active) { active = false; unsubscribe() }
    }

    private fun request() {
        if (checking) { held = true; return }
        checking = true
        check()
    }
}

internal class V4PhotoDelivery(val ids: List<String>, private val deadlineMs: Long) {
    enum class Result { WAITING, DELIVERED, GAVE_UP }

    fun check(presence: (String) -> V4PhotoCancel.Presence, nowMs: Long): Result {
        val gone = ids.all { runCatching { presence(it) }.getOrDefault(V4PhotoCancel.Presence.UNKNOWN) == V4PhotoCancel.Presence.GONE }
        return when {
            gone -> Result.DELIVERED
            nowMs >= deadlineMs -> Result.GAVE_UP
            else -> Result.WAITING
        }
    }

    fun message(): String = UiText.format("Mac이 사진 {0}장을 가져갔어요", ids.size)
}

internal object V4PhotoCancel {
    enum class Outcome { CANCELLED, ALREADY_TAKEN, FAILED }

    enum class Presence { WAITING, GONE, UNKNOWN }

    fun presence(check: () -> Unit): Presence = try {
        check(); Presence.WAITING
    } catch (failure: local.androidrelay.companion.product.TransferFailure) {
        when (failure.reason) {
            "not_found" -> Presence.GONE
            "expired" -> Presence.WAITING
            else -> Presence.UNKNOWN
        }
    } catch (_: Exception) {
        Presence.UNKNOWN
    }

    fun cancel(ids: List<String>, presence: (String) -> Presence, remove: (String) -> Unit): Map<Outcome, Int> =
        ids.map { id ->
            when (runCatching { presence(id) }.getOrDefault(Presence.UNKNOWN)) {
                Presence.GONE -> Outcome.ALREADY_TAKEN
                Presence.UNKNOWN -> Outcome.FAILED
                Presence.WAITING -> if (runCatching { remove(id) }.isSuccess) Outcome.CANCELLED else Outcome.FAILED
            }
        }.groupingBy { it }.eachCount()

    fun message(result: Map<Outcome, Int>): String {
        val cancelled = result[Outcome.CANCELLED] ?: 0
        val taken = result[Outcome.ALREADY_TAKEN] ?: 0
        val failed = result[Outcome.FAILED] ?: 0
        return when {
            taken == 0 && failed == 0 -> UiText.text("보내기를 취소했어요")
            cancelled == 0 && failed == 0 -> UiText.text("Mac이 이미 가져가서 취소할 수 없어요")
            cancelled == 0 && taken == 0 -> UiText.text("취소하지 못했어요. 다시 시도해 주세요.")
            cancelled == 0 -> UiText.format("{0}장은 Mac이 이미 가져갔고 {1}장은 취소하지 못했어요", taken, failed)
            failed == 0 -> UiText.format("{0}장은 취소했고 {1}장은 Mac이 이미 가져갔어요", cancelled, taken)
            taken == 0 -> UiText.format("{0}장은 취소했고 {1}장은 취소하지 못했어요", cancelled, failed)
            else -> UiText.format("{0}장은 취소했고, {1}장은 Mac이 이미 가져갔고, {2}장은 취소하지 못했어요", cancelled, taken, failed)
        }
    }
}

internal object V4Colors {
    const val WHITE = 0xFFFFFFFF.toInt()
    private const val BLACK = 0xFF000000.toInt()

    fun preset(prefs: android.content.SharedPreferences): AccentPreset =
        ProductAccent.shown(prefs)

    fun lightFill(accent: Int): Int {
        var fill = accent
        var step = 0
        while (ProductAccent.contrast(WHITE, fill) < 4.5 && step < 40) {
            step++
            fill = ProductAccent.blend(accent, BLACK, step * 0.025f)
        }
        return fill
    }

    fun accent(preset: AccentPreset, dark: Boolean): Int = if (dark) preset.color(true) else lightFill(preset.color(false))

    fun onFill(fill: Int, dark: Boolean): Int = if (dark) ProductAccent.onAccentText(fill) else WHITE
}

internal object V4Features {
    val order = listOf("notifications", "messages", "calls", "clipboard", "photos", "files", "screen")

    fun title(feature: String): String = UiText.text(when (feature) {
        "notifications" -> "알림"
        "messages" -> "문자"
        "calls" -> "전화와 연락처"
        "clipboard" -> "클립보드"
        "photos" -> "사진"
        "files" -> "파일"
        "screen" -> "화면"
        else -> feature
    })

    fun glyph(feature: String): String = when (feature) {
        "notifications" -> "bell"
        "messages" -> "chat"
        "calls" -> "phone"
        "clipboard" -> "clip"
        "photos" -> "photo"
        "files" -> "file"
        "screen" -> "screen"
        else -> "settings"
    }

    fun switchTitle(feature: String): String = UiText.text(when (feature) {
        "notifications" -> "Mac으로 알림 보내기"
        "messages" -> "Mac에서 문자 읽고 보내기"
        "calls" -> "Mac에서 전화 받고 걸기"
        "clipboard" -> "클립보드 주고받기"
        "photos" -> "Mac에서 사진 보기"
        "files" -> "Mac에서 파일 보기"
        "screen" -> "Mac에서 폰 화면 보기"
        else -> feature
    })

    fun detail(feature: String): String = UiText.text(when (feature) {
        "notifications" -> "Mac에서 확인"
        "messages" -> "Mac에서 읽고 답장"
        "calls" -> "Mac에서 받고 기록 확인"
        "clipboard" -> "두 기기에서 함께"
        "photos" -> "Mac으로 가져오기"
        "files" -> "허용한 폴더만"
        "screen" -> "Mac에서 보고 조작"
        else -> ""
    })

    enum class Status { ON, OFF, NEEDS_PERMISSION }

    fun statusText(status: Status): String = UiText.text(when (status) {
        Status.ON -> "사용 중"
        Status.OFF -> "꺼져 있어요"
        Status.NEEDS_PERMISSION -> "권한 확인이 필요해요"
    })
}

internal object V4SettingsLayout {
    data class Group(val title: String, val rows: List<String>)

    val groups = listOf(
        Group("연결", listOf("connection")),
        Group("모양", listOf("mode", "accent")),
        Group("앱", listOf("language", "homeedit", "storage", "monitor")),
        Group("정보와 도움", listOf("helper", "about", "diagnostics", "dev")),
    )

    val titles = mapOf(
        "connection" to "Mac 연결 관리", "mode" to "화면 모드", "accent" to "강조 색", "language" to "앱 언어",
        "homeedit" to "홈 구성", "storage" to "저장 공간", "about" to "업데이트", "monitor" to "앱 부하",
        "diagnostics" to "진단", "dev" to "개발자", "helper" to "도우미",
    )
}

