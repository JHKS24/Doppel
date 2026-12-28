package local.androidrelay.companion.adb

internal object AdbSetupGuide {
    enum class Step { UNSUPPORTED, WIFI, DEVELOPER, WIRELESS, CODE, WORKING, RECOVER, DONE }
    data class Input(val supported: Boolean = true, val wifi: Boolean = true,
        val developer: Boolean = true, val wireless: Boolean = true,
        val paired: Boolean = false, val active: Boolean = false, val configured: Boolean = false,
        val portReady: Boolean = false, val phase: String = "idle", val failure: String = "",
        val canStartWireless: Boolean = false, val macApproved: Boolean = true)
    data class View(val step: Step, val number: Int, val title: String, val detail: String, val action: String)
    const val STEP_COUNT = 4
    const val CLIPBOARD_FAILURE = "clipboard"
    const val UNTRUSTED_FAILURE = "untrusted"
    private const val PURPOSE = "화면 제어와 자동 감지에 필요해요"
    private const val REACHED = "지금 연결로 폰 화면을 쓸 수 있어요"
    fun completed(input: Input, ownsOperation: Boolean): Boolean = !ownsOperation && ready(input)
    fun ready(input: Input): Boolean = view(input).step == Step.DONE
    fun pairingHeld(input: Input): Boolean = input.paired && input.macApproved &&
        input.failure != UNTRUSTED_FAILURE && input.failure != "pairing"
    fun wantsPairingCode(input: Input): Boolean = view(input).step == Step.CODE
    fun stepLabel(view: View): String = "${view.number}/$STEP_COUNT"
    fun view(input: Input): View {
        val untrusted = input.failure == UNTRUSTED_FAILURE
        return when {
            !input.supported -> View(Step.UNSUPPORTED, 1, "Android 12 이상이 필요해요", "이 폰에서는 Mac 연결로 사용할 수 있어요.", "닫기")
            input.phase == "pairing" -> View(Step.WORKING, 3, "페어링 확인 중", "설정 화면을 그대로 둬 주세요. 인증이 끝나면 자동으로 시작해요.", "연결 중")
            input.paired && input.active && input.configured && input.failure.isEmpty() -> View(Step.DONE, 4, "ADB 페어링 완료", "연결된 Mac의 화면 제어와 자동 감지가 이 권한을 함께 사용해요. 사용할 기능은 각각 켜고 끌 수 있어요.", "완료")
            input.paired && input.active && input.configured && input.failure == CLIPBOARD_FAILURE -> View(Step.DONE, 4, "ADB 페어링 완료", "ADB 연결은 됐어요. 클립보드 자동 감지만 시작하지 못했어요. 화면 제어는 그대로 쓸 수 있어요.", "완료")
            input.phase == "connecting" && pairingHeld(input) -> View(Step.WORKING, 4, "ADB 연결 확인 중", "인증은 완료됐어요. 연결된 Mac의 화면 제어와 자동 감지에 쓸 연결을 확인하고 있어요.", "연결 중")
            !input.wifi -> View(Step.WIFI, 1, "Wi-Fi에 연결해 주세요", "폰 설정에서 Wi-Fi에 연결한 뒤 돌아와 주세요.", "Wi-Fi 설정 열기")
            !input.developer -> View(Step.DEVELOPER, 1, "개발자 옵션을 켜 주세요", "휴대전화 정보 > 소프트웨어 정보에서 빌드번호를 7번 눌러 주세요. 잠금 확인은 폰에서 직접 진행해 주세요. 켜지면 다음 단계로 넘어가요.", "휴대전화 정보 바로가기")
            input.paired && !untrusted && input.canStartWireless && !input.wireless && input.failure.isEmpty() -> recover(input.failure)
            !input.wireless -> View(Step.WIRELESS, 2, "무선 디버깅을 켜 주세요", "‘무선 디버깅’을 켜고, 허용 창이 뜨면 ‘이 네트워크에서 항상 허용’을 체크하고 허용해 주세요. 켜지면 페어링 단계로 넘어가요.", "무선 디버깅 바로가기")
            input.failure == "pairing" -> View(Step.CODE, 3, "새 코드를 입력해 주세요", "‘페어링 코드로 기기 페어링’을 다시 눌러 새 6자리 코드를 입력해 주세요. 설정 화면은 닫지 말아 주세요.", "무선 디버깅 바로가기")
            untrusted && !input.portReady -> View(Step.CODE, 3, "다시 페어링해 주세요", "폰 무선 디버깅에서 이 앱의 페어링이 풀렸어요. ‘무선 디버깅 바로가기’를 누른 뒤 ‘페어링 코드로 기기 페어링’을 눌러 주세요. 입력 창이 자동으로 준비돼요.", "무선 디버깅 바로가기")
            input.paired && !untrusted && input.macApproved -> recover(input.failure)
            input.portReady -> View(Step.CODE, 3, "6자리 코드를 입력해 주세요", "설정 화면에 보이는 코드를 아래에 입력해 주세요. 알림의 ‘코드 입력’도 쓸 수 있어요.", "코드 입력")
            input.paired -> View(Step.CODE, 3, "이 Mac은 따로 승인해야 해요", "폰의 ADB 인증은 저장돼 있지만 Mac마다 한 번씩 승인해야 해요. ‘무선 디버깅 바로가기’를 누른 뒤 ‘페어링 코드로 기기 페어링’을 눌러 주세요.", "무선 디버깅 바로가기")
            else -> View(Step.CODE, 3, "페어링 코드 화면을 열어 주세요", "‘무선 디버깅 바로가기’를 누른 뒤 ‘페어링 코드로 기기 페어링’을 눌러 주세요. 입력 창이 자동으로 준비돼요.", "무선 디버깅 바로가기")
        }
    }
    private fun recover(failure: String) = View(Step.RECOVER, 4, "ADB 연결 확인", when (failure) {
        "" -> "무선 디버깅 인증이 저장돼 있어요. 다시 연결해도 실패하면 앱의 연결 진단을 확인해 주세요."
        "discovery" -> "무선 디버깅을 찾지 못했어요. 무선 디버깅을 껐다 켠 뒤 다시 연결해 주세요."
        "disabled" -> "Mac 연결이 꺼져 있어 확인하지 못했어요. 연결을 켠 뒤 다시 연결해 주세요."
        "permission" -> "저장된 Mac이 바뀌어 확인하지 못했어요. 다시 연결해 주세요."
        else -> "무선 디버깅에 연결하지 못했어요. Wi-Fi를 확인하고 다시 연결해 주세요."
    }, "ADB 다시 연결")
    fun summary(input: Input, reached: Boolean = false): String {
        val step = view(input).step
        return when {
            step == Step.UNSUPPORTED -> "Android 12 이상이 필요해요"
            step == Step.WORKING -> "ADB 권한 설정 중"
            step == Step.DONE -> PURPOSE
            input.failure == UNTRUSTED_FAILURE -> "페어링이 풀렸어요. 다시 페어링해 주세요"
            input.paired && !input.macApproved -> "이 Mac은 따로 승인해야 해요"
            input.paired -> "ADB 연결 확인 전"
            reached -> REACHED
            else -> PURPOSE
        }
    }
    fun pairFailedHint(paired: Boolean, failure: String): String =
        if (paired && failure != "pairing" && failure != UNTRUSTED_FAILURE) "페어링이 저장돼 있어요. 무선 디버깅을 켠 상태에서 다시 연결해 주세요."
        else "연결하지 못했어요. ‘페어링 코드로 기기 페어링’을 다시 눌러 새 6자리 코드를 입력해 주세요."

    fun small(input: Input, expired: Boolean): Pair<String, String> {
        val view = view(input)
        if (expired) return "시간이 지났어요" to "이 창을 크게 연 뒤 ‘다시 열기’를 눌러 주세요"
        return when (view.step) {
            Step.UNSUPPORTED -> view.title to view.detail
            Step.WIFI -> "Wi-Fi 연결" to "연결한 뒤 이 창을 크게 열어 주세요"
            Step.DEVELOPER -> "개발자 옵션" to "소프트웨어 정보에서 빌드번호를 7번 눌러 주세요"
            Step.WIRELESS -> "무선 디버깅" to "켜고 ‘이 네트워크에서 항상 허용’을 체크해 주세요"
            Step.CODE -> if (input.portReady) "알림에 코드 입력" to "알림을 내려 6자리 코드를 넣어 주세요"
                else (if (input.failure == "pairing") "새 페어링 코드" else "페어링 코드") to "‘페어링 코드로 기기 페어링’을 눌러 주세요"
            Step.WORKING -> if (input.phase == "pairing") "페어링 확인 중" to "설정 화면을 그대로 둬 주세요"
                else "연결 확인 중" to "잠시 기다려 주세요"
            Step.RECOVER -> "ADB 다시 연결" to "이 창을 크게 연 뒤 다시 연결해 주세요"
            Step.DONE -> "페어링 완료" to
                if (input.failure == CLIPBOARD_FAILURE) "클립보드 자동 감지만 시작하지 못했어요" else "이 창을 닫아도 돼요"
        }
    }
}
