package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import java.math.BigDecimal

internal enum class HelperApproval { ASK_EACH_TIME, JUDGE }

internal data class HelperAuthorityState(
    val loaded: Boolean = false,
    val fullAuthority: Boolean = false,
    val shellEnabled: Boolean = false,
    val approval: HelperApproval = HelperApproval.ASK_EACH_TIME,
    val judgeModelId: String? = null,
    val judgeEffort: HelperEffort? = null,
    val resetNoticePending: Boolean = false,
) {
    val shellOn: Boolean get() = fullAuthority && shellEnabled
}

internal data class HelperJudgeChoice(val id: String, val name: String, val efforts: List<HelperEffort>, val defaultEffort: HelperEffort?)

internal data class HelperGrantRow(
    val id: String,
    val label: String,
    val device: String,
    val target: String?,
    val createdAtMillis: Long?,
    val usable: Boolean,
)

internal data class HelperJudgeNote(
    val what: String,
    val reads: String,
    val changes: String,
    val undo: String,
    val connects: String,
    val risk: Risk,
    val why: String,
) {
    enum class Risk { LOW, MEDIUM, HIGH, CRITICAL }
}

internal enum class HelperJudgeDecision { ALLOW, ASK, REFUSE }

internal data class HelperPauseCard(
    val id: String,
    val kind: Kind,
    val used: Long,
    val reserved: Long,
    val allowance: Long,
    val nextAllowance: Long,
    val spent: BigDecimal,
    val held: BigDecimal,
) {
    enum class Kind { REQUEST, CHANGE, COMMAND }
}

internal data class HelperRunStepRow(
    val id: String,
    val kind: Kind,
    val state: State,
    val title: String,
    val commandKind: HelperShellKind?,
    val approver: Approver?,
    val judge: HelperJudgeNote?,
    val undoAvailable: Boolean,
) {
    enum class Kind { CHANGE, COMMAND, RESTORE }
    enum class State { REFUSED, EXPIRED, PREPARED, CANCELLED_BEFORE_START, RUNNING, TIMED_OUT, CLEANING, FINISHED, UNKNOWN, FAILED }
    enum class Approver { OWNER, STANDING_GRANT, JUDGE }
}

internal sealed class HelperUndoState {
    object Working : HelperUndoState()
    data class Done(val reverted: Int, val failed: Int) : HelperUndoState()
    object Failed : HelperUndoState()
}

internal data class HelperRunView(
    val state: State,
    val endReason: String?,
    val steps: List<HelperRunStepRow>,
    val judgeReviewing: Boolean = false,
    val commandWaiting: Boolean = false,
    val pause: HelperPauseCard? = null,
    val undoHere: Boolean = false,
    val undo: HelperUndoState? = null,
) {
    enum class State { RUNNING, WAITING_APPROVAL, WAITING_ALLOWANCE, WAITING_LONGER, CLOSING, CLOSED }

    val canUndo: Boolean get() = steps.any { it.kind == HelperRunStepRow.Kind.CHANGE && it.undoAvailable }
    val ranCommands: Boolean get() = steps.any { it.kind == HelperRunStepRow.Kind.COMMAND }
    val waits: Boolean get() = judgeReviewing || commandWaiting || pause != null
    val isEmpty: Boolean get() = steps.isEmpty() && !waits && HelperAuthorityWords.endNote(endReason) == null

    fun settled() = copy(judgeReviewing = false, commandWaiting = false, pause = null, undoHere = false)
}

internal data class HelperUsagePart(
    val purpose: Purpose,
    val attempts: Int,
    val cost: BigDecimal,
    val settled: Boolean,
    val inputTokens: Int,
    val cachedTokens: Int,
    val outputTokens: Int,
) {
    enum class Purpose { HELPER, JUDGE }
}

internal object HelperAuthorityWords {
    fun modeDetail(mode: HelperApplyChoice): String = UiText.text(when (mode) {
        HelperApplyChoice.PROPOSE_ONLY -> "Dopp은 바꿀 것을 제안만 하고, 적용은 내가 해요."
        HelperApplyChoice.AUTO_APPLY -> "허용 목록에 있는 것만 바로 바꿔요."
        HelperApplyChoice.FULL_AUTHORITY -> "전권을 켜면 Dopp이 이 폰을 진단하고 허용된 설정을 바꾸는 일을 여러 단계로 이어서 할 수 있어요. 중단하거나 전권을 끄면 새 작업은 시작하지 않아요."
    })

    fun scopeNote(): String = UiText.text("‘제안만’과 ‘자동 적용’은 Mac과 함께 바뀌어요. ‘전권’과 ‘셸’은 이 폰에만 적용돼요.")
    fun resetTitle(): String = UiText.text("권한 설정을 처음 상태로 돌렸어요")
    fun resetDetail(): String = UiText.text("저장된 권한 설정을 읽지 못해 전권과 셸을 끄고 다시 묻지 않는 명령도 지웠어요. 필요하면 다시 켜 주세요.")
    fun shellTitle(): String = UiText.text("셸로 명령 실행")
    fun shellDetail(): String = UiText.text("셸을 켜면 승인한 명령을 폰에서 실행해요. 앱이 알아본 문자, 알림, 사진 내용은 막고 AI 모델에도 보내지 않아요. 직접 첨부한 것은 예외예요. 폰은 명령을 따로 가둘 수 없어 모든 접근을 막는다고 보장할 수는 없어요.")
    fun shellNeedsAuthority(): String = UiText.text("전권을 고르면 켤 수 있어요.")
    fun approvalDetail(): String = UiText.text("매번 묻기는 명령마다 내가 실행을 결정해요. 판정 모델은 내가 고른 별도 모델이 허용, 직접 묻기, 거절 중 하나를 결정해요. 판정 요청이 실패하면 자동 실행하지 않고 나에게 물어요.")
    fun judgeFirst(): String = UiText.text("판정 모델을 먼저 고르면 판정 모델 방식을 쓸 수 있어요.")
    fun judgeUnavailable(): String = UiText.text("고른 판정 모델을 지금 쓸 수 없어요. 다른 모델을 골라 주세요.")
    fun grantsRule(): String = UiText.text("이 폰에서 같은 명령으로 상태를 읽거나 연결을 확인할 때만 적용돼요.")
    fun changeFailed(): String = UiText.text("설정을 바꾸지 못했어요. 다시 시도해 주세요.")

    fun approval(value: HelperApproval): String = UiText.text(if (value == HelperApproval.ASK_EACH_TIME) "매번 묻기" else "판정 모델")

    fun judgeDetail(value: HelperApproval): String = UiText.text(if (value == HelperApproval.ASK_EACH_TIME)
        "고르면 명령을 묻는 카드에 판정 모델의 의견이 함께 나와요." else "이 모델이 명령마다 허용, 직접 묻기, 거절을 정해요.")

    fun kind(kind: HelperShellKind): String = UiText.text(when (kind) {
        HelperShellKind.READ -> "읽기만"
        HelperShellKind.CONNECTIVITY -> "연결 확인"
        HelperShellKind.MUTATION -> "바꿈"
        HelperShellKind.UNVERIFIED -> "확인 안 된 명령"
    })

    fun risk(risk: HelperJudgeNote.Risk): String = UiText.text(when (risk) {
        HelperJudgeNote.Risk.LOW -> "위험 낮음"
        HelperJudgeNote.Risk.MEDIUM -> "위험 보통"
        HelperJudgeNote.Risk.HIGH -> "위험 높음"
        HelperJudgeNote.Risk.CRITICAL -> "위험 매우 높음"
    })

    fun decision(decision: HelperJudgeDecision): String = UiText.text(when (decision) {
        HelperJudgeDecision.ALLOW -> "판정 모델은 실행해도 된다고 했어요"
        HelperJudgeDecision.ASK -> "판정 모델이 나에게 물어보라고 했어요"
        HelperJudgeDecision.REFUSE -> "판정 모델은 실행하지 말라고 했어요"
    })

    fun state(state: HelperRunStepRow.State): String = UiText.text(when (state) {
        HelperRunStepRow.State.REFUSED -> "거절됨"
        HelperRunStepRow.State.EXPIRED -> "실행하지 않음"
        HelperRunStepRow.State.PREPARED -> "준비됨"
        HelperRunStepRow.State.CANCELLED_BEFORE_START -> "시작 전에 멈춤"
        HelperRunStepRow.State.RUNNING -> "실행 중"
        HelperRunStepRow.State.TIMED_OUT -> "시간 초과로 멈춤"
        HelperRunStepRow.State.CLEANING -> "멈춘 뒤 마무리하는 중"
        HelperRunStepRow.State.FINISHED -> "끝남"
        HelperRunStepRow.State.UNKNOWN -> "결과를 알 수 없음"
        HelperRunStepRow.State.FAILED -> "실패"
    })

    fun approver(approver: HelperRunStepRow.Approver): String = UiText.text(when (approver) {
        HelperRunStepRow.Approver.OWNER -> "내가 허용함"
        HelperRunStepRow.Approver.STANDING_GRANT -> "다시 묻지 않기로 허용됨"
        HelperRunStepRow.Approver.JUDGE -> "판정 모델이 허용함"
    })

    fun timedOut(): String = UiText.text("이 명령은 제한 시간 안에 끝나지 않아 중단했어요. 지금까지 나온 결과를 Dopp에게 전달하고 대화를 이어갔어요.")

    fun endNote(reason: String?): String? = when (reason) {
        "appRestart" -> UiText.text("앱이 다시 시작돼 기다리던 명령은 실행하지 않았어요. 이 대화에서 다시 요청할 수 있어요.")
        "authorityChanged" -> UiText.text("권한 설정이 바뀌어 기다리던 작업을 멈췄어요.")
        "signedOut" -> UiText.text("로그아웃해서 기다리던 작업을 멈췄어요.")
        "keyRemoved" -> UiText.text("API 키를 삭제해서 기다리던 작업을 멈췄어요.")
        "pairingChanged" -> UiText.text("연결된 기기가 바뀌어 기다리던 작업을 멈췄어요.")
        "questionLimit" -> UiText.text("남은 질문당 한도로는 다음 요청을 보낼 수 없어 멈췄어요")
        "monthlyLimit" -> UiText.text("이번 달 한도에 도달해 멈췄어요")
        "inputLimit" -> UiText.text("보낼 내용이 너무 많아 보내지 않았어요")
        "responseTooLarge" -> UiText.text("받은 답이 너무 커서 보여 주지 않았어요")
        "peerOffline" -> UiText.text("Mac이 인터넷에 연결되지 않아 마치지 못했어요")
        "peerRouteLost" -> UiText.text("Mac과 끊겨서 마치지 못했어요")
        "versionMismatch" -> UiText.text("Mac과 폰의 앱 버전이 달라 답하지 못했어요. 두 앱을 업데이트해 주세요.")
        else -> null
    }

    fun pauseUsed(card: HelperPauseCard): String = UiText.format(when (card.kind) {
        HelperPauseCard.Kind.REQUEST -> "모델 요청 {0}번"
        HelperPauseCard.Kind.CHANGE -> "설정 {0}번 바꿈"
        HelperPauseCard.Kind.COMMAND -> "명령 실행 {0}번"
    }, card.used)

    fun pauseNext(card: HelperPauseCard): String = UiText.format("계속하면 {0}번까지 해요", card.nextAllowance)

    fun pauseSpend(card: HelperPauseCard): String? {
        if ((card.spent + card.held).signum() <= 0) return null
        val spent = UiText.format("지금까지 {0}", HelperWords.money(card.spent))
        val pending = card.held.takeIf { it.signum() > 0 }?.let(HelperWords::pending)
        return listOfNotNull(spent, pending).joinToString(", ")
    }

    fun undoResult(state: HelperUndoState): String? = when (state) {
        HelperUndoState.Working -> null
        is HelperUndoState.Done -> when {
            state.reverted + state.failed == 0 -> UiText.text("되돌릴 것이 없어요")
            state.failed == 0 -> UiText.format("{0}개를 되돌렸어요", state.reverted)
            state.reverted == 0 -> UiText.format("{0}개를 되돌리지 못했어요", state.failed)
            else -> UiText.format("{0}개를 되돌리고 {1}개는 되돌리지 못했어요", state.reverted, state.failed)
        }
        HelperUndoState.Failed -> UiText.text("되돌리지 못했어요. 바꾼 기록에서 하나씩 되돌릴 수 있어요.")
    }

    fun undoFailed(state: HelperUndoState): Boolean = when (state) {
        is HelperUndoState.Done -> state.failed > 0
        HelperUndoState.Failed -> true
        HelperUndoState.Working -> false
    }

    fun usagePurpose(purpose: HelperUsagePart.Purpose): String = UiText.text(if (purpose == HelperUsagePart.Purpose.HELPER) "Dopp" else "명령 판정")

    fun grantsCount(count: Int): String = if (count == 0) UiText.text("없음") else UiText.format("{0}개", count)

    fun grantLine(row: HelperGrantRow, now: Long = System.currentTimeMillis(), twentyFour: Boolean = false): String = listOfNotNull(
        row.device,
        row.target?.takeIf { it.isNotBlank() },
        row.createdAtMillis?.let { HelperWords.inSentence(UiText.format("{0}에 만듦", HelperWords.relativeWhen(it, now, midSentence = true, twentyFour = twentyFour))) },
    ).joinToString(", ")
}
