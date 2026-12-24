package local.androidrelay.companion.adb

internal object WirelessAdbRestorePresentation {
    const val TITLE = "폰 재시작 후 무선 디버깅 자동 복원"
    const val EXPLANATION = "폰을 다시 켜면 무선 디버깅도 자동으로 켜요. 그 뒤에 직접 끄면 꺼진 채로 둬요."
    const val NO_PAIRING = "연결된 Mac이 없어 쓸 수 없어요."
    const val CHANGED = "Mac 연결이 바뀌었거나 허용되지 않았어요. 연결 상태를 확인해 주세요."
    const val SAVE_FAILED = "저장하지 못했어요. 다시 시도해 주세요."
    const val UNAVAILABLE = "지금은 무선 디버깅을 다시 켤 수 없어요. Mac 연결과 개발자 옵션, 설정 권한을 확인해 주세요."

    fun allowed(state: Map<String, Any?>?): Boolean? = state?.get("allowed") as? Boolean

    fun line(state: Map<String, Any?>?, failure: String? = null): String = when {
        failure == "pairing_missing" -> NO_PAIRING
        failure == "permission" -> CHANGED
        failure == "unavailable" -> UNAVAILABLE
        failure != null -> SAVE_FAILED
        state == null -> NO_PAIRING
        else -> when (state["status"]) {
            "disabled" -> ""
            "nextBoot", "wirelessEnabled" -> "다음 재시작부터 복원해요."
            "pending" -> "재시작 뒤 복원 조건을 기다리고 있어요."
            "blockedThisBoot" -> "폰을 다시 켜기 전까지는 자동으로 켜지지 않아요. 지금 연결하려면 Mac에서 켜기를 눌러 주세요."
            else -> UNAVAILABLE
        }
    }

    fun current(requestedFor: String, primaryNow: String?): Boolean = requestedFor == primaryNow

    fun failure(error: Throwable): String = when (val message = error.message) {
        "pairing_missing", "permission", "unavailable" -> message
        else -> "save"
    }
}
