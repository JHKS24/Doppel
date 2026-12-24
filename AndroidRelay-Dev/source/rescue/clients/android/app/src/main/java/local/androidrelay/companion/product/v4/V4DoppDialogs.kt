package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.graphics.Typeface
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction

internal class V4DoppDialogs(activity: Activity, ui: ProductComponents) : V4DoppParts(activity, ui) {
    fun endChat(fresh: Boolean): Dialog = ui.message(
        UiText.text(if (fresh) "새 대화를 시작할까요?" else "이 폰의 대화를 지울까요?"),
        UiText.text(if (fresh) "지금 대화는 이 폰에서 지워져요. Mac의 대화는 그대로예요." else "Mac의 대화와 바꾼 기록, 사용 내역은 그대로예요."),
        listOf(ProductDialogAction(UiText.text("취소")),
            ProductDialogAction(UiText.text(if (fresh) "새로 시작" else "대화 지우기"),
                if (fresh) ProductDialogAction.Role.PRIMARY else ProductDialogAction.Role.DANGER) { actions?.newConversation() }))

    fun offerKey(offer: HelperKeyOffer): Dialog = ui.sheet(UiText.text("OpenAI 키를 받을까요?"),
        UiText.text("이 폰 안에만 저장하고, 기록과 대화에는 남기지 않아요."),
        ui.sheetRows(ui.valueRow(UiText.text("보낸 곳"), offer.fromName), ui.valueRow(UiText.text("키 끝자리"), offer.suffix)),
        onCancel = { actions?.declineKeyOffer(offer.id) },
        actions = listOf(
            ProductDialogAction(UiText.text("거절")) { actions?.declineKeyOffer(offer.id) },
            ProductDialogAction(UiText.text("저장"), ProductDialogAction.Role.PRIMARY) { actions?.acceptKeyOffer(offer.id) },
        ))

    fun shellApproval(card: HelperShellApproval): Dialog {
        var remember = false
        val content = stack(14) {
            add(part(UiText.text("명령"), code(card.command)))
            card.executionCommand?.let { add(folded(UiText.text("실제로 실행할 명령"), code(it)), top = 4) }
            facts(card).forEach { (name, value) -> add(part(name, small(value, theme.label))) }
            opinion(card)?.let { add(it) }
            add(stack(4) {
                add(ui.caption(UiText.text("명령 결과를 AI 서비스에 보내요.")))
                if (card.kind == HelperShellKind.MUTATION || card.kind == HelperShellKind.UNVERIFIED)
                    add(ui.caption(UiText.text("이 명령으로 바뀐 것은 앱이 되돌릴 수 없어요.")))
            })
            if (card.grantEligible) add(ui.sheetRows(ui.switchRow(UiText.text("이 폰에서 다시 묻지 않기"), false,
                UiText.text("이 폰에서 같은 명령으로 상태를 읽거나 연결을 확인할 때만 적용돼요. 설정에서 언제든 삭제할 수 있어요.")) { remember = it }), side = -24)
        }
        return ui.sheet(UiText.text("이 명령을 실행할까요?"), content = content, onCancel = { actions?.declineShell(card.id) }, actions = listOf(
            ProductDialogAction(UiText.text("거절")) { actions?.declineShell(card.id) },
            ProductDialogAction(UiText.text("실행"), ProductDialogAction.Role.PRIMARY) { actions?.approveShell(card.id, remember) },
        ))
    }

    private fun facts(card: HelperShellApproval) = listOfNotNull(
        UiText.text("종류") to HelperAuthorityWords.kind(card.kind),
        UiText.text("실행 위치") to UiText.text("이 폰, 셸 권한"),
        UiText.text("실행 목적") to card.reason,
        UiText.text("예상 결과") to card.expected,
        card.connectionTarget?.let { UiText.text("연결 대상") to it },
        UiText.text("제한 시간") to UiText.format("최대 {0}초", card.timeoutSeconds),
    )

    private fun part(name: String, value: View) = stack(4) {
        add(ui.caption(name))
        add(value)
    }

    private fun code(value: String) = ui.box(small(value, theme.label).apply { typeface = Typeface.MONOSPACE }.selectable())

    private fun folded(title: String, inner: View) = stack(0) {
        inner.visibility = View.GONE
        lateinit var button: TextView
        fun label(open: Boolean): TextView = disclosure(title, open) {
            inner.visibility = if (open) View.GONE else View.VISIBLE
            val next = label(!open)
            addView(next, 0, button.layoutParams)
            removeView(button)
            button = next
        }
        button = label(false)
        add(button, start = true)
        add(inner)
    }

    private fun opinion(card: HelperShellApproval): View? {
        val note = card.judge ?: return card.judgeName?.let { ui.caption(UiText.text("판정 모델의 의견 없이 물어요.")) }
        return box(2) {
            add(ui.caption(listOfNotNull(UiText.text("판정 모델의 의견"), card.judgeName).joinToString(", ")))
            card.decision?.let { add(words(HelperAuthorityWords.decision(it))) }
            add(small(HelperAuthorityWords.risk(note.risk)))
            judgeNote(note) { view, name -> add(view, top = if (name) 10 else 2) }
        }
    }

    fun pause(card: HelperPauseCard): Dialog = ui.sheet(UiText.text("여기까지 작업한 뒤 잠시 멈췄어요"),
        UiText.text("한 일과 사용량을 확인하고 같은 질문을 계속할 수 있어요."),
        stack(8) {
            listOfNotNull(HelperAuthorityWords.pauseUsed(card), HelperAuthorityWords.pauseNext(card), HelperAuthorityWords.pauseSpend(card))
                .forEach { add(small(it, theme.label).numbers()) }
        }, listOf(
            ProductDialogAction(UiText.text("그만두기")) { actions?.stop() },
            ProductDialogAction(UiText.text("계속하기"), ProductDialogAction.Role.PRIMARY) { actions?.continueRun(card.id) },
        ))

    fun planNotice(closed: () -> Unit): Dialog {
        val read = {
            actions?.acknowledgePlanNotice()
            closed()
        }
        return ui.message(UiText.text("ChatGPT 플랜을 쓰고 있어요"),
            UiText.text("Dopp 질문은 ChatGPT 플랜의 사용량으로 처리해요. 사용량은 ChatGPT 설정에서 관리해요."),
            listOf(ProductDialogAction(UiText.text("닫기")) { read() }), onCancel = read)
    }
}
