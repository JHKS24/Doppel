package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText

internal enum class V4Tab(val id: String, val title: String) {
    HOME("home", "홈"),
    FEATURES("features", "Mac에서 쓰는 기능"),
    SETTINGS("settings", "설정");

    companion object {
        fun of(destination: String): V4Tab? = entries.firstOrNull { it.id == destination }
    }
}

internal object V4Destinations {
    const val CONNECTION = "connection"
    const val DOWNLOAD = "download"
    const val HOME_EDIT = "home-edit"
    const val TODAY = "today"
    const val RULES = "rules"
    const val DOPP = "dopp"
    const val MAC_CHAT = "dopp-mac"
    fun feature(name: String) = "feature:$name"
    fun settings(id: String) = "settings:$id"
    fun featureOf(destination: String): String? = destination.removePrefix("feature:").takeIf { destination.startsWith("feature:") }
    fun settingsOf(destination: String): String? = destination.removePrefix("settings:").takeIf { destination.startsWith("settings:") }

    fun group(name: String) = "$TODAY:$name"
    fun groupOf(destination: String): String? = destination.removePrefix("$TODAY:").takeIf { destination.startsWith("$TODAY:") }
    fun app(id: String) = "$RULES:" + java.net.URLEncoder.encode(id, "UTF-8")
    fun appOf(destination: String): String? = if (destination.startsWith("$RULES:"))
        java.net.URLDecoder.decode(destination.removePrefix("$RULES:"), "UTF-8") else null

    fun now(destination: String) = when (destination) {
        "mac-controls" -> V4Tab.HOME.id
        settings("guard") -> feature("screen")
        settings("download") -> DOWNLOAD
        else -> destination
    }
}

internal object V4Route {
    private val connectionEntries = setOf("connection", "연결", "a:pairing", "chip", "status", "pairing", "mac", "manage")
    private val settingsSubs = setOf("storage", "monitor", "about", "diagnostics", V4SettingsLayout.ACCESS, V4SettingsLayout.DEBUGGING, V4SettingsSearch.ID) + V4HelperPages.titles.keys

    fun resolve(entry: String): String {
        val key = entry.removePrefix("f:")
        return when {
            entry in connectionEntries -> V4Destinations.CONNECTION
            entry == "download" -> V4Destinations.DOWNLOAD
            entry == V4Destinations.TODAY || entry == V4Destinations.RULES || entry == V4Destinations.DOPP -> entry
            key == "contacts" -> V4Destinations.feature("calls")
            key in V4Features.order -> V4Destinations.feature(key)
            key == "guard" -> V4Destinations.feature("screen")
            key in settingsSubs -> V4Destinations.settings(key)
            key == "features" || key == "permissions" -> V4Tab.FEATURES.id
            key == "homeEdit" || key == "homeedit" || key == "a:homeedit" -> V4Destinations.HOME_EDIT
            key == "settings" || key == "설정" -> V4Tab.SETTINGS.id
            else -> V4Tab.HOME.id
        }
    }
}

internal class V4BackStack {
    var current: String = V4Tab.HOME.id
        private set
    private val trail = ArrayList<String>()
    private val places = LinkedHashMap<String, Int>()
    val place: Int get() = places[current] ?: when (current) {
        V4Destinations.DOPP, V4Destinations.MAC_CHAT -> local.androidrelay.companion.product.PLACE_END
        else -> 0
    }

    fun leave(destination: String, place: Int) { places[destination] = place }

    fun open(destination: String) {
        if (destination == current) return
        if (destination == V4Tab.HOME.id) trail.clear()
        else {
            val seen = trail.lastIndexOf(destination)
            if (seen >= 0) while (trail.size > seen) trail.removeAt(trail.size - 1)
            else { places.remove(destination); trail.add(current) }
        }
        current = destination
    }

    fun back(): String? {
        if (trail.isEmpty()) return null
        current = trail.removeAt(trail.size - 1)
        return current
    }

    fun save(): String = "v4|" + (trail + current).joinToString("|")

    fun savePlaces(): String = places.filterKeys { it == current || it in trail }
        .entries.joinToString("|") { it.key + "=" + it.value }

    fun restorePlaces(saved: String?) {
        saved.orEmpty().split('|').forEach { part ->
            part.substringAfterLast('=', "").toIntOrNull()?.let { places[part.substringBeforeLast('=')] = it }
        }
    }

    companion object {
        fun restore(saved: String?): V4BackStack = V4BackStack().apply {
            if (saved == null || !saved.startsWith("v4|")) return@apply
            saved.removePrefix("v4|").split('|').filter { it.isNotBlank() }.takeLast(MOST).map(V4Destinations::now).forEach(::open)
        }

        private const val MOST = 17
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
    private var waitingOn: String? = null

    fun tap(state: local.androidrelay.companion.maccontrol.MacControlUiState, send: () -> Unit): String? {
        if (!ready(state)) return reason(state)
        waitingOn = state.connectionToken.takeIf { actions.isNotEmpty() }
        send()
        return null
    }

    fun observe(state: local.androidrelay.companion.maccontrol.MacControlUiState): String? {
        val connection = waitingOn ?: return null
        if (state.connected && state.supported && connection == state.connectionToken &&
            (state.busy.any { it in actions } || state.lockMessage == null)) return null
        waitingOn = null
        if (!state.connected || !state.supported) return state.message
        return state.lockMessage.takeIf { connection == state.connectionToken }
    }

    companion object {
        fun find() = V4LockRequest(local.androidrelay.companion.product.MacFindPresentation::ready,
            local.androidrelay.companion.product.MacFindPresentation::subtitle,
            emptySet())
    }
}

internal enum class V4MacButton(val id: String, val title: String, val glyph: String, val basic: Boolean = true, val offered: Boolean = true) {
    TRACKPAD("trackpad", "트랙패드", "pad"),
    LOCK("v4.lock", "잠그기", "lock"),
    FIND("v4.find", "Mac 찾기", "find"),
    MUTE("v4.mute", "음소거", "mute"),
    SCREEN("v4.screen", "화면", "computer", offered = local.androidrelay.companion.relay.ReverseScreenStatus.OFFERED),
    PAUSE("v4.pause", "1시간 멈춤", "hold", basic = false),
    OFF("v4.off", "앱 끄기", "power", basic = false);

    companion object {
        val available: List<V4MacButton> get() = entries.filter { it.offered }
        fun shown(isShown: (String) -> Boolean): List<V4MacButton> = available.filter { isShown(it.id) }
        fun more(shown: List<V4MacButton>): Boolean = available.any { it.basic && it !in shown }
    }
}

internal enum class V4HomeRow(val id: String, val title: String, val glyph: String) {
    TODAY("v4.today", "오늘", "today"),
    PLAYING("v4.media", "미디어", "music"),
    DEBUGGING("v4.debugging", "디버깅", "wireless"),
    PHOTOS(local.androidrelay.companion.product.ProductHomeLayout.RECENT_PHOTOS, "최근 사진", "photo"),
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

internal object V4PhotoSend {
    data class Summary<K>(val sentIDs: List<String>, val failed: List<K>, val firstError: Throwable?, private val prepared: Set<K> = emptySet()) {
        fun remaining(selected: List<K>) = selected.filterNot(prepared::contains)
        fun restoreFor(order: String, submitted: MutableSet<String>, restore: () -> Boolean) =
            submitted.remove(order) && failed.isNotEmpty() && restore()
    }

    fun <K> summarize(items: List<K>, results: List<Result<String>>): Summary<K> {
        require(items.size == results.size)
        val failed = items.filterIndexed { index, _ -> results[index].isFailure }
        return Summary(results.mapNotNull { it.getOrNull() }, failed, results.firstOrNull { it.isFailure }?.exceptionOrNull(),
            items.filterIndexed { index, _ -> results[index].isSuccess }.toSet())
    }

    fun <K> message(summary: Summary<K>, kept: Boolean = true, photos: Boolean = true, errorText: (Throwable) -> String): String {
        val sent = summary.sentIDs.size
        val failed = summary.failed.size
        return when {
            failed == 0 -> UiText.format(if (photos) "사진 {0}장을 Mac으로 보낼 준비를 마쳤어요" else "파일 {0}개를 Mac으로 보낼 준비를 마쳤어요", sent)
            sent == 0 -> errorText(summary.firstError ?: IllegalStateException()) + if (kept) " " +
                UiText.text(if (photos) "못 보낸 사진은 선택해 뒀어요" else "못 보낸 파일은 선택해 뒀어요") else ""
            !kept -> UiText.format(if (photos) "사진 {0}장을 준비했고 {1}장은 준비하지 못했어요"
                else "파일 {0}개를 준비했고 {1}개는 준비하지 못했어요", sent, failed)
            else -> UiText.format(if (photos) "사진 {0}장을 준비했고 {1}장은 준비하지 못했어요. 못 보낸 사진은 선택해 뒀어요"
                else "파일 {0}개를 준비했고 {1}개는 준비하지 못했어요. 못 보낸 파일은 선택해 뒀어요", sent, failed)
        }
    }
}

internal object V4PhotoCancel {
    enum class Outcome { CANCELLED, ALREADY_TAKEN, FAILED }

    fun message(result: Map<Outcome, Int>, photos: Boolean = true): String {
        val cancelled = result[Outcome.CANCELLED] ?: 0
        val taken = result[Outcome.ALREADY_TAKEN] ?: 0
        val failed = result[Outcome.FAILED] ?: 0
        return when {
            taken == 0 && failed == 0 -> UiText.text("보내기를 취소했어요")
            cancelled == 0 && failed == 0 -> UiText.text("Mac이 이미 받아서 취소할 수 없어요")
            cancelled == 0 && taken == 0 -> UiText.text("취소하지 못했어요. 다시 시도해 주세요.")
            cancelled == 0 -> UiText.format(if (photos) "{0}장은 Mac이 이미 받았고 {1}장은 취소하지 못했어요" else "{0}개는 Mac이 이미 받았고 {1}개는 취소하지 못했어요", taken, failed)
            failed == 0 -> UiText.format(if (photos) "{0}장은 취소했고 {1}장은 Mac이 이미 받았어요" else "{0}개는 취소했고 {1}개는 Mac이 이미 받았어요", cancelled, taken)
            taken == 0 -> UiText.format(if (photos) "{0}장은 취소했고 {1}장은 취소하지 못했어요" else "{0}개는 취소했고 {1}개는 취소하지 못했어요", cancelled, failed)
            else -> UiText.format(if (photos) "{0}장은 취소했고, {1}장은 Mac이 이미 받았고, {2}장은 취소하지 못했어요"
                else "{0}개는 취소했고, {1}개는 Mac이 이미 받았고, {2}개는 취소하지 못했어요", cancelled, taken, failed)
        }
    }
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
        "screen" -> "폰 화면"
        else -> feature
    })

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
}

internal object V4SettingsLayout {
    data class Group(val title: String?, val rows: List<String>)

    const val ACCESS = "access"
    const val DEBUGGING = "debugging"

    val groups = listOf(
        Group(null, listOf("connection")),
        Group(null, listOf("features", "rules", "helper")),
        Group("화면", listOf("mode", "accent", "language", "homeedit")),
        Group("이 폰", listOf("phone", "storage", "monitor", ACCESS, "guard", "about", "diagnostics")),
    )

    val titles = mapOf(
        "connection" to "연결", "features" to "Mac에서 쓰는 기능", "rules" to "알림 규칙", "helper" to "Dopp",
        "mode" to "화면 모드", "accent" to "강조 색", "language" to "앱 언어", "homeedit" to "홈 편집",
        "phone" to "폰 이름", "storage" to "저장 공간", "monitor" to "앱 부하", ACCESS to "앱 권한", "guard" to "화면 보호",
        "about" to "업데이트", "diagnostics" to "진단", DEBUGGING to "앱을 쓰는 동안 디버깅 끄기",
    )
}
