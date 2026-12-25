package local.androidrelay.companion.product

object PhoneFilePickerPrompt {
    const val TITLE = "Mac에서 파일 요청"
    const val MESSAGE = "연결된 Mac이 이 폰에서 파일을 골라 보내 달라고 요청했어요. 직접 고른 파일만 보내요."
    const val NOTICE = "눌러서 Mac에 보낼 파일을 골라 주세요."
    const val CHOOSE = "파일 선택"
    const val DENY = "거절"
    const val EXPIRED = "요청 시간이 지났어요. Mac에서 다시 요청해 주세요."
    const val CHANGED = "요청한 Mac의 연결이 바뀌어 보내지 않았어요."

    fun next(pending: List<PhoneFilePickerInbox.Request>, shown: String?): PhoneFilePickerInbox.Request? =
        if (shown != null) null else pending.firstOrNull()

    fun stillPending(pending: List<PhoneFilePickerInbox.Request>, shown: String?): Boolean =
        shown != null && pending.any { it.ticket == shown }

    fun mayStage(requestedBy: String?, paired: (String) -> Boolean, filesAllowed: Boolean): Boolean =
        requestedBy == null || (filesAllowed && paired(requestedBy))
}
