package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import local.androidrelay.companion.permissions.PermissionCategory
import local.androidrelay.companion.permissions.PermissionRequestOwner
import local.androidrelay.companion.permissions.PermissionRequestRecord
import local.androidrelay.companion.permissions.PermissionRequestStatus

internal enum class PermissionRequestDirection { INCOMING, OUTGOING }

internal enum class PermissionRequestChoice(val primary: Boolean) {
    DENY(false), CANCEL(false), APPROVE(true), FINISHED(true), CONTINUE(true)
}

internal object PermissionRequestPresentation {
    val phoneCategories = PermissionCategory.entries.filter { it.phone }
    val macCategories = PermissionCategory.entries.filterNot {
        it.phone || it == PermissionCategory.MAC_SCREEN_RECORDING && !local.androidrelay.companion.relay.ReverseScreenStatus.OFFERED
    }
    const val VISIBLE_RECORDS = 5

    fun title(category: PermissionCategory): String = UiText.text(when (category) {
        PermissionCategory.PHONE_CALLS -> "전화"
        PermissionCategory.PHONE_CONTACTS -> "연락처"
        PermissionCategory.PHONE_MESSAGES -> "문자"
        PermissionCategory.PHONE_NOTIFICATIONS -> "알림"
        PermissionCategory.PHONE_PHOTOS -> "사진"
        PermissionCategory.PHONE_BLUETOOTH -> "주변 기기"
        PermissionCategory.PHONE_DND -> "방해 금지 접근"
        PermissionCategory.PHONE_FILES -> "파일"
        PermissionCategory.PHONE_ACCESSIBILITY -> "접근성(화면 가리기)"
        PermissionCategory.MAC_ACCESSIBILITY -> "손쉬운 사용"
        PermissionCategory.MAC_SCREEN_RECORDING -> "화면 기록"
    })

    fun requestNote(supported: Boolean, connected: Boolean): String? = when {
        supported -> null
        connected -> UiText.format("Mac의 {0}을 업데이트해 주세요.", ProductName.app)
        else -> UiText.text("Mac에 연결되면 요청할 수 있어요.")
    }

    fun status(status: PermissionRequestStatus, direction: PermissionRequestDirection): String {
        val incoming = direction == PermissionRequestDirection.INCOMING
        return UiText.text(when (status) {
            PermissionRequestStatus.PENDING -> if (incoming) "이 폰에서 허용 대기 중" else "Mac에서 허용 대기 중"
            PermissionRequestStatus.AWAITING_OS -> if (incoming) "Android 설정에서 허용 대기 중" else "Mac 시스템 설정에서 허용 대기 중"
            PermissionRequestStatus.GRANTED -> "요청에서 허용 확인됨"
            PermissionRequestStatus.DENIED -> "요청 거절됨"
            PermissionRequestStatus.CANCELLED -> "요청 취소됨"
            PermissionRequestStatus.EXPIRED -> "요청 시간 만료"
            PermissionRequestStatus.UNSUPPORTED -> "권한 요청 지원 안 됨"
        })
    }

    fun detail(status: PermissionRequestStatus, direction: PermissionRequestDirection): String {
        val key = detailKey(status, direction) ?: return ""
        return UiText.format(key, ProductName.app)
    }

    fun detailKey(status: PermissionRequestStatus, direction: PermissionRequestDirection): String? {
        val incoming = direction == PermissionRequestDirection.INCOMING
        return when (status) {
            PermissionRequestStatus.PENDING -> if (incoming) "허용을 누르면 Android 권한 화면이나 설정이 열려요." else null
            PermissionRequestStatus.AWAITING_OS -> if (incoming)
                "Android에서 {0} 권한을 허용해 주세요. 설정을 열기만 해서는 허용되지 않아요. 허용하지 않고 돌아왔다면 ‘설정을 마쳤어요’를 눌러 주세요."
                else "Mac에서 설정을 마칠 때까지 기다려 주세요. 설정을 열기만 해서는 허용되지 않아요."
            PermissionRequestStatus.GRANTED -> "이 요청 당시에는 권한이 허용됐어요. 지금 상태는 현재 권한에서 확인해 주세요."
            PermissionRequestStatus.DENIED -> null
            PermissionRequestStatus.CANCELLED -> "연결이나 기기가 바뀌거나 요청을 취소해 이 요청이 끝났어요. 운영체제에서 허용한 권한을 취소했다는 뜻은 아니에요."
            PermissionRequestStatus.EXPIRED -> "응답 시간이 지나 이 요청이 끝났어요. 운영체제에서 허용한 권한의 유효 기간이 만료됐다는 뜻은 아니에요."
            PermissionRequestStatus.UNSUPPORTED -> "이 연결이나 상대 기기는 이 권한 요청을 지원하지 않아요."
        }
    }

    fun choices(status: PermissionRequestStatus, direction: PermissionRequestDirection): List<PermissionRequestChoice> = when {
        direction == PermissionRequestDirection.INCOMING && status == PermissionRequestStatus.PENDING ->
            listOf(PermissionRequestChoice.DENY, PermissionRequestChoice.APPROVE)
        direction == PermissionRequestDirection.INCOMING && status == PermissionRequestStatus.AWAITING_OS ->
            listOf(PermissionRequestChoice.CANCEL, PermissionRequestChoice.FINISHED)
        direction == PermissionRequestDirection.OUTGOING && status.pending -> listOf(PermissionRequestChoice.CANCEL)
        else -> emptyList()
    }

    fun choiceTitle(choice: PermissionRequestChoice): String = UiText.text(when (choice) {
        PermissionRequestChoice.APPROVE -> "허용"
        PermissionRequestChoice.DENY -> "거절"
        PermissionRequestChoice.FINISHED -> "설정을 마쳤어요"
        PermissionRequestChoice.CANCEL -> "요청 취소"
        PermissionRequestChoice.CONTINUE -> "이어서 진행"
    })

    fun peerName(owner: PermissionRequestOwner, currentPairingID: String?): String? =
        if (owner.pairingID.isNotEmpty() && owner.pairingID == currentPairingID) UiText.text("페어링된 Mac") else null

    fun peerName(owner: PermissionRequestOwner, profiles: Collection<local.androidrelay.companion.relay.RelayPairingProfile>): String? =
        profiles.firstOrNull { owner.pairingID.isNotEmpty() && it.pairingID == owner.pairingID }
            ?.displayName?.ifBlank { UiText.text("페어링된 Mac") }

    fun feature(category: PermissionCategory): String? = when (category) {
        PermissionCategory.PHONE_CALLS -> "calls"
        PermissionCategory.PHONE_MESSAGES -> "messages"
        PermissionCategory.PHONE_NOTIFICATIONS -> "notifications"
        PermissionCategory.PHONE_PHOTOS -> "photos"
        PermissionCategory.PHONE_FILES -> "files"
        else -> null
    }

    fun waiting(records: List<PermissionRequestRecord>) = records.filter { it.snapshot.status.pending }

    fun listed(records: List<PermissionRequestRecord>): List<PermissionRequestRecord> {
        val finished = records.filterNot { it.snapshot.status.pending }.takeLast(VISIBLE_RECORDS)
        return records.filter { it.snapshot.status.pending || it in finished }.asReversed()
    }

    fun homeNotice(records: List<PermissionRequestRecord>, profiles: () -> Collection<local.androidrelay.companion.relay.RelayPairingProfile>) =
        notice(records) { peerName(it.owner, profiles()) ?: UiText.text("확인되지 않은 Mac") }

    fun notice(records: List<PermissionRequestRecord>, requester: (PermissionRequestRecord) -> String): Pair<String, String>? {
        val waiting = waiting(records)
        if (waiting.isEmpty()) return null
        val detail = if (waiting.size == 1) UiText.format("{0}에서 {1} 권한을 요청했어요", requester(waiting[0]), title(waiting[0].request.category))
            else UiText.format("권한 요청 {0}개가 기다리고 있어요", waiting.size)
        return UiText.text("Mac의 권한 요청") to detail
    }
}

internal class PermissionRequestArrivals {
    private var seen: Set<String>? = null

    fun restart() { seen = null }

    fun next(records: List<PermissionRequestRecord>): String? {
        val waiting = records.filter { it.snapshot.status == PermissionRequestStatus.PENDING }.map { it.ticket }.toSet()
        val known = seen
        if (known == null) { seen = waiting; return null }
        val arrived = waiting.firstOrNull { it !in known }
        seen = known.intersect(waiting) + setOfNotNull(arrived)
        return arrived
    }

    fun returned(continuing: Boolean, records: List<PermissionRequestRecord>) {
        if (continuing) return
        restart()
        next(records)
    }

    fun pick(asked: String?, records: List<PermissionRequestRecord>): String? =
        asked?.takeIf { ticket -> records.any { it.ticket == ticket && it.snapshot.status == PermissionRequestStatus.PENDING } }
            ?: next(records)
}

internal data class PermissionRequestRowModel(
    val ticket: String,
    val direction: PermissionRequestDirection,
    val category: PermissionCategory,
    val status: PermissionRequestStatus,
    val requester: String,
    val target: String,
) {
    val permission get() = PermissionRequestPresentation.title(category)
    val statusText get() = PermissionRequestPresentation.status(status, direction)
    val detail get() = PermissionRequestPresentation.detail(status, direction)
    val summary get() = listOf(UiText.format("요청한 기기: {0}", requester), UiText.format("대상 기기: {0}", target),
        UiText.format("요청 상태: {0}", statusText))
        .joinToString("\n")

    companion object {
        fun of(record: PermissionRequestRecord, direction: PermissionRequestDirection, peerName: String?): PermissionRequestRowModel {
            val mac = peerName ?: UiText.text("확인되지 않은 Mac")
            val phone = UiText.text("이 폰")
            val incoming = direction == PermissionRequestDirection.INCOMING
            return PermissionRequestRowModel(record.ticket, direction, record.request.category, record.snapshot.status,
                if (incoming) mac else phone, if (incoming) phone else mac)
        }
    }
}

internal object CurrentPermissionPresentation {
    fun macGrant(category: PermissionCategory, state: local.androidrelay.companion.maccontrol.MacControlUiState,
        currentPairingID: String?): Boolean? {
        if (currentPairingID.isNullOrEmpty() || state.pairingID != currentPairingID ||
            !state.connected || !state.supported || !state.permissionStateSupported || state.connectionToken.isEmpty()) return null
        return when (category) {
            PermissionCategory.MAC_ACCESSIBILITY -> state.accessibilityGranted
            PermissionCategory.MAC_SCREEN_RECORDING -> state.screenRecordingGranted
            else -> null
        }
    }
}

internal class IncomingPermissionDecisions(
    private val currentFlow: () -> Any,
    private val approve: (String) -> Unit,
    private val continueAttempt: (String) -> Unit,
    private val deny: (String) -> Unit,
    private val cancel: (String) -> Unit,
    private val complete: (String) -> Unit,
) {
    private class Attempt(val ticket: String, val flow: Any?)
    private var records: List<PermissionRequestRecord> = emptyList()
    private var current: Attempt? = null
    private var starting = false
    private var endedWhileStarting: Any? = null

    val attempt: String? get() = current?.ticket

    private var opened = false
    val opening: Boolean get() = opened && current != null
    fun resumed() { opened = false }

    var settingsTicket: String? = null
        private set

    fun settingsOpened(ticket: String) { settingsTicket = ticket }

    fun settingsClosed() {
        val ticket = settingsTicket ?: return
        settingsTicket = null
        perform(ticket, PermissionRequestChoice.FINISHED)
    }

    fun update(rows: List<PermissionRequestRecord>) {
        records = rows
        current?.let { attempt ->
            if (rows.none { it.ticket == attempt.ticket && it.snapshot.status == PermissionRequestStatus.AWAITING_OS }) current = null
        }
    }

    fun choices(record: PermissionRequestRecord, continuation: PermissionRequestContinuation? = null,
                currentPairingID: String? = null): List<PermissionRequestChoice> {
        val base = PermissionRequestPresentation.choices(record.snapshot.status, PermissionRequestDirection.INCOMING)
            .filter { it != PermissionRequestChoice.APPROVE || current?.flow == null }
        return if (continuation != null && continuation.ticket == record.ticket && canContinue(continuation, currentPairingID))
            base + PermissionRequestChoice.CONTINUE else base
    }

    fun perform(ticket: String, choice: PermissionRequestChoice): Boolean {
        val record = records.firstOrNull { it.ticket == ticket } ?: return false
        if (choice !in choices(record)) return false
        when (choice) {
            PermissionRequestChoice.APPROVE -> start(ticket, approve)
            PermissionRequestChoice.DENY -> { forget(ticket); deny(ticket) }
            PermissionRequestChoice.CANCEL -> { forget(ticket); cancel(ticket) }
            PermissionRequestChoice.FINISHED -> { forget(ticket); complete(ticket) }
            PermissionRequestChoice.CONTINUE -> return false
        }
        return true
    }

    fun continueRequest(continuation: PermissionRequestContinuation, currentPairingID: String?): Boolean {
        if (!canContinue(continuation, currentPairingID)) return false
        start(continuation.ticket, continueAttempt)
        return true
    }

    private fun canContinue(continuation: PermissionRequestContinuation, currentPairingID: String?): Boolean {
        return continuation.state(records, currentPairingID) == PermissionRequestContinuation.State.CURRENT && current?.flow == null
    }

    private fun start(ticket: String, launch: (String) -> Unit) {
        starting = true; endedWhileStarting = null
        val flow = try {
            val before = currentFlow()
            launch(ticket)
            currentFlow().takeIf { it !== before }
        } finally { starting = false }
        val ended = endedWhileStarting
        endedWhileStarting = null
        if (flow != null && flow === ended) { current = null; complete(ticket) } else current = Attempt(ticket, flow)
        opened = current != null
    }

    fun localFlowFinished(flow: Any) {
        if (starting) { endedWhileStarting = flow; return }
        val attempt = current ?: return
        if (attempt.flow == null || attempt.flow !== flow) return
        current = null
        complete(attempt.ticket)
    }

    fun detachFlows() { current = current?.let { Attempt(it.ticket, null) } }

    private fun forget(ticket: String) { if (current?.ticket == ticket) current = null }
}

internal data class PermissionRequestContinuation(val ticket: String, val pairingID: String, val feature: String) {
    enum class State { CURRENT, FINISHED, INVALID }

    @Suppress("UNUSED_PARAMETER")
    fun state(rows: List<PermissionRequestRecord>, currentPairingID: String?): State {
        val record = rows.firstOrNull { it.ticket == ticket }
        return when {
            record == null || pairingID.isEmpty() || record.owner.pairingID != pairingID ||
                PermissionRequestPresentation.feature(record.request.category) != feature -> State.INVALID
            record.snapshot.status == PermissionRequestStatus.AWAITING_OS -> State.CURRENT
            else -> State.FINISHED
        }
    }

    fun write(put: (String, String) -> Unit) { put(TICKET, ticket); put(PAIRING, pairingID); put(FEATURE, feature) }

    companion object {
        private const val TICKET = "permissionRequestTicket"
        private const val PAIRING = "permissionRequestPairing"
        private const val FEATURE = "permissionRequestFeature"

        fun from(record: PermissionRequestRecord, feature: String): PermissionRequestContinuation? =
            if (record.owner.pairingID.isNotEmpty() && PermissionRequestPresentation.feature(record.request.category) == feature)
                PermissionRequestContinuation(record.ticket, record.owner.pairingID, feature) else null

        fun read(get: (String) -> String?): PermissionRequestContinuation? {
            val ticket = get(TICKET) ?: return null
            val pairing = get(PAIRING) ?: return null
            val feature = get(FEATURE) ?: return null
            if (ticket.isEmpty() || pairing.isEmpty() || feature !in ProductSettings.FEATURES) return null
            return PermissionRequestContinuation(ticket, pairing, feature)
        }
    }
}

internal object OutgoingPermissionDecisions {
    fun canRequest(supported: Boolean, current: PermissionRequestRecord?) = supported && current?.snapshot?.status?.pending != true

    fun cancel(current: PermissionRequestRecord?, ticket: String, cancel: () -> Unit): Boolean {
        if (current == null || current.ticket != ticket ||
            PermissionRequestChoice.CANCEL !in PermissionRequestPresentation.choices(current.snapshot.status, PermissionRequestDirection.OUTGOING)) return false
        cancel()
        return true
    }
}
