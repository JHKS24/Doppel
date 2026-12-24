package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.V2ErrorCode

internal object ReverseScreenStatus {
    const val OFFERED = false
    const val CONNECTING = "Mac 화면 연결 중"
    const val LIVE_VIEW = "Mac 화면 보기 전용"
    const val LIVE_CONTROL = "Mac 화면 조작"
    const val APPROVAL = "Mac에서 화면 공유를 승인해 주세요"
    const val APPROVAL_UNANSWERED = "Mac의 화면 공유 승인을 확인해 주세요"
    const val SHARING_ENDED = "Mac 화면 공유가 종료됐어요"
    const val ROUTE_CHANGED = "Mac 연결이 바뀌었어요"
    val LIVE = setOf(LIVE_VIEW, LIVE_CONTROL)
    val NEEDS_OWNER = setOf(APPROVAL, APPROVAL_UNANSWERED, SHARING_ENDED)

    fun startRefused(code: V2ErrorCode?): String = when (code) {
        V2ErrorCode.PERMISSION -> APPROVAL
        V2ErrorCode.BUSY -> "Mac이 이전 화면 연결을 아직 닫고 있어요"
        V2ErrorCode.UNAVAILABLE -> "Mac에서 화면을 가져오지 못했어요"
        else -> "Mac 화면 연결에 실패했어요"
    }
}
