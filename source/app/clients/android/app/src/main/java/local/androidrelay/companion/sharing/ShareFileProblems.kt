package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.TransferFailure
import local.androidrelay.companion.product.isStorageFull

internal enum class ShareFileProblem { NAME_TOO_LONG, NAME_CHARACTERS, SPACE, BUSY, PREPARING, EXPIRED, DISABLED, UNREADABLE }

internal class ShareFileInputException(val problem: ShareFileProblem) : IllegalArgumentException()

internal object ShareFileProblems {
    const val MAXIMUM_NAME_BYTES = 240

    fun name(value: String): ShareFileProblem? = when {
        runCatching { SharingValidation.name(value) }.isSuccess -> null
        value.toByteArray(Charsets.UTF_8).size > MAXIMUM_NAME_BYTES -> ShareFileProblem.NAME_TOO_LONG
        else -> ShareFileProblem.NAME_CHARACTERS
    }

    fun classify(error: Throwable, displayName: String?): ShareFileProblem =
        displayName?.let(::name) ?: when {
            error is ShareFileInputException -> error.problem
            error is SharingDisabledException -> ShareFileProblem.DISABLED
            error.isStorageFull() -> ShareFileProblem.SPACE
            error is TransferFailure && error.reason == "busy" -> ShareFileProblem.BUSY
            error is IllegalStateException && error.message == "share_busy" -> ShareFileProblem.PREPARING
            error is java.util.concurrent.TimeoutException && error.message == "share_expired" -> ShareFileProblem.EXPIRED
            error is TransferFailure && error.reason == "name" -> ShareFileProblem.NAME_CHARACTERS
            else -> ShareFileProblem.UNREADABLE
        }

    fun message(problem: ShareFileProblem): String = when (problem) {
        ShareFileProblem.NAME_TOO_LONG -> UiText.text("파일 이름을 줄여 주세요. 이름은 240바이트까지 쓸 수 있고, 한글은 한 글자가 3바이트예요.")
        ShareFileProblem.NAME_CHARACTERS -> UiText.text("파일 이름에 쓸 수 없는 문자가 있어요. 이름을 바꾼 뒤 다시 보내 주세요.")
        ShareFileProblem.SPACE -> UiText.text("전송에 쓸 임시 공간이 부족해요. 다른 전송을 마친 뒤 다시 시도해 주세요.")
        ShareFileProblem.BUSY -> UiText.text("대기 중인 파일이 너무 많아요. Mac에서 먼저 받은 뒤 다시 보내 주세요.")
        ShareFileProblem.PREPARING -> UiText.text("다른 파일을 보낼 준비를 하고 있어요. 끝난 뒤 다시 보내 주세요.")
        ShareFileProblem.EXPIRED -> UiText.text("파일을 보내는 앱이 제때 응답하지 않아 준비를 멈췄어요. 다시 공유해 주세요.")
        ShareFileProblem.DISABLED -> UiText.text("파일 공유가 꺼져 있거나 연결을 잠시 멈췄어요. 앱에서 확인한 뒤 다시 보내 주세요.")
        ShareFileProblem.UNREADABLE -> UiText.text("파일을 읽지 못했어요. 파일 접근 권한을 확인한 뒤 다시 보내 주세요.")
    }
}
