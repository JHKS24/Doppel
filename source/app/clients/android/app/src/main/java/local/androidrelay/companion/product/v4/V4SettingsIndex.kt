package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText

internal object V4SettingsIndex {
    class Entry(val title: String, val place: String, val target: String, val was: List<String>, val minSdk: Int)

    private const val SETTINGS = "설정"
    private const val FEATURES = "Mac에서 쓰는 기능"
    private const val LINK = "연결"

    private fun entry(title: String, place: String, target: String, vararg was: String, minSdk: Int = 0) =
        Entry(title, place, target, was.toList(), minSdk)
    private fun feature(name: String) = V4Destinations.feature(name)
    private fun page(name: String) = V4Destinations.settings(name)

    val entries: List<Entry> = listOf(
        entry(LINK, SETTINGS, V4PageHost.CONNECTION, "Mac 연결 관리", "연결 관리", "기기와 연결", "페어링", "Mac"),
        entry(FEATURES, SETTINGS, V4Tab.FEATURES.id, "기능", "Mac과 나누는 것"),
        entry("알림 규칙", SETTINGS, V4Destinations.RULES, "규칙", "읽을 앱과 사람", "Dopp 알림", "분류"),
        entry("Dopp", SETTINGS, page("helper"), "도우미", "AI", "OpenAI", "ChatGPT"),
        entry("화면 모드", SETTINGS, V4Tab.SETTINGS.id, "다크 모드", "dark mode", "라이트", "다크", "밝게", "어둡게", "시스템 설정 따르기", "테마", "모양"),
        entry("강조 색", SETTINGS, V4Tab.SETTINGS.id, "color", "색상", "테마 색", "파랑", "초록", "청록", "주황", "빨강", "분홍", "보라", "회색"),
        entry("앱 언어", SETTINGS, V4Tab.SETTINGS.id, "한국어", "영어", "English", "Korean"),
        entry("홈 편집", SETTINGS, V4Destinations.HOME_EDIT, "홈 구성", "홈의 Mac 조작 줄에 보일 단추", "단추 편집", "최근 사진"),
        entry("폰 이름", SETTINGS, V4Tab.SETTINGS.id, "device name", "휴대폰 이름", "기기 이름"),
        entry("저장 공간", SETTINGS, page("storage"), "전체 사용량", "용량"),
        entry("앱 부하", SETTINGS, page("monitor"), "battery usage", "앱 부하 기록", "앱 부하 표시", "CPU", "RAM", "메모리", "GPU", "배터리", "전력"),
        entry("앱 권한", SETTINGS, page(V4SettingsLayout.ACCESS), "앱 권한 확인", "Android 설정"),
        entry("연결 알림", "앱 권한", page(V4SettingsLayout.ACCESS), minSdk = V4FeaturePages.CONNECTION_NOTICE_SDK),
        entry("화면 보호", SETTINGS, V4PageHost.GUARD, "cover", "화면 가리기", "화면 보호와 백그라운드"),
        entry("업데이트", SETTINGS, page("about"), "new version", "about", "앱 업데이트", "새 버전", "정보"),
        entry("진단", SETTINGS, page("diagnostics"), "문제 진단", "정보와 도움"),

        entry("알림", FEATURES, feature("notifications"), "Mac으로 알림 보내기", "기본이 아닌 Mac", "기본 Mac"),
        entry("문자", FEATURES, feature("messages"), "Mac에서 문자 읽고 보내기", "메시지"),
        entry("전화와 연락처", FEATURES, feature("calls"), "Mac에서 전화 받고 걸기", "통화"),
        entry("클립보드", FEATURES, feature("clipboard"), "클립보드 주고받기", "복사"),
        entry("사진", FEATURES, feature("photos"), "gallery", "images", "Mac에서 사진 보기", "갤러리"),
        entry("파일", FEATURES, feature("files"), "documents", "Mac에서 파일 보기", "문서"),
        entry("폰 화면", FEATURES, feature("screen"), "화면", "Mac에서 폰 화면 보기", "미러링"),
        entry("모두 켜고 권한 요청", FEATURES, V4Tab.FEATURES.id),
        entry("권한 요청", FEATURES, V4PageHost.REQUESTS, "Mac이 보낸 권한 요청", "최근 권한 요청 이력"),

        entry("알림 접근", "알림", feature("notifications"), "알림 받기"),
        entry("민감한 알림 내용 숨기기", "알림", feature("notifications"), "verification codes", "알림 내용", "민감한 알림 숨기기", "인증번호"),
        entry("Android에서 민감한 알림 허용", "알림", feature("notifications"), "기기 승인", "민감한 알림"),
        entry("모바일 데이터에서는 알림 멈춤", "알림", feature("notifications"), "cellular", "셀룰러"),
        entry("문자 읽기와 보내기", "문자", feature("messages"), "문자 권한 확인", "문자 읽기", "문자 보내기", "SMS"),
        entry("SIM 확인", "문자", feature("messages")),
        entry("수신 전화 확인", "전화와 연락처", feature("calls"), "통화 상태", "전화 상태"),
        entry("최근 통화", "전화와 연락처", feature("calls"), "통화 기록"),
        entry("전화 걸기", "전화와 연락처", feature("calls")),
        entry("전화 받기와 거절", "전화와 연락처", feature("calls"), "전화 받기"),
        entry("헤드셋 확인", "전화와 연락처", feature("calls"), "주변 기기", "블루투스", "Bluetooth"),
        entry("연락처 이름", "전화와 연락처", feature("calls"), "연락처"),
        entry("백그라운드 복사 감지", "클립보드", feature("clipboard"), "자동 공유 설정", "자동 공유"),
        entry("복사한 내용 보내기", "클립보드", feature("clipboard"), "클립보드 보내기"),
        entry("사진 접근", "사진", feature("photos"), "최근 사진"),
        entry("사진 보내기", "사진", feature("photos")),
        entry("미리 받아 둘 것", "사진", V4Destinations.DOWNLOAD, "auto download", "내용 자동 다운로드", "콘텐츠 내려받기", "내용 자동으로 내려받기"),
        entry("보내기 움직임 속도", "사진", feature("photos"), "애니메이션", "animation speed"),
        entry("파일 접근", "파일", feature("files"), "파일 액세스", "모든 파일", "공유 범위"),
        entry("파일 보내기", "파일", feature("files")),
        entry("다른 앱으로 공유하기", "파일", feature("files"), "시스템 공유로 보내기", "다른 앱에서 보내기", "Quick Share"),
        entry("받은 파일 폴더", "파일", feature("files"), "Mac에서 받은 파일", "다운로드"),
        entry("화면 공유 승인", "폰 화면", feature("screen"), "합성 화면 승인", "ADB 없이 합성 화면 보기 승인", minSdk = V4FeaturePages.SCREEN_CONSENT_SDK),
        entry("ADB 페어링", "폰 화면", V4PageHost.ADB, "developer options", "pairing code", "무선 디버깅", "페어링 코드", "포트 직접 입력", "개발자 옵션"),
        entry("시스템 설정 바꾸기", "폰 화면", feature("screen"), "시스템 설정 변경", "회전 가드"),

        entry("처음 연결", LINK, V4PageHost.FIRST, "Mac 연결하기", "USB"),
        entry("다른 Mac 추가", LINK, V4PageHost.ANOTHER, "new Mac", "새 Mac"),
        entry("인터넷으로 연결", LINK, V4PageHost.CONNECTION, "cellular", "인터넷 연결", "모바일 데이터"),
        entry("자동으로 내려받기", LINK, V4Destinations.DOWNLOAD, "내용 자동 다운로드"),
        entry("모바일 데이터에서도 받기", LINK, V4Destinations.DOWNLOAD),
        entry("핫스팟과 데이터 제한 Wi-Fi에서도 받기", LINK, V4Destinations.DOWNLOAD, "핫스팟과 제한된 Wi-Fi에서도 받기"),
        entry("배터리 제한 없이 실행", LINK, V4PageHost.CONNECTION, "battery saver", "백그라운드 실행", "절전"),
        entry("Mac에서 다시 연결 허용", LINK, V4PageHost.CONNECTION),
        entry("앱을 쓰는 동안 디버깅 끄기", LINK, page(V4SettingsLayout.DEBUGGING), "banking app", "은행 앱", "결제 앱", "USB 디버깅", "무선 디버깅"),
        entry("이름 바꾸기", LINK, V4PageHost.CONNECTION, "Mac 이름 바꾸기", "이름 변경"),
        entry("연결 끊기", LINK, V4PageHost.CONNECTION, "pause", "잠시 멈춤", "일시 중지", "1시간 멈춤", "끄기", "앱 끄기"),
        entry("폰 네트워크", LINK, V4PageHost.CONNECTION, "지금 상태", "현재 상태"),
        entry("오늘 쓴 모바일 데이터", LINK, V4PageHost.CONNECTION, "data usage", "cellular", "데이터 사용량"),
        entry("연결 서버", LINK, V4PageHost.CONNECTION, "지금 다시 연결"),

        entry("알림 방식", "알림 규칙", V4Destinations.RULES, "소리", "진동", "무음"),
        entry("방해 금지 중에도 알리기", "알림 규칙", V4Destinations.RULES, "방해 금지"),
        entry("읽을 앱", "알림 규칙", V4Destinations.RULES, "Dopp이 읽을 앱", "앱별 알림 중요도", "중요도", "알림 읽기"),

        entry("OpenAI API 키", "Dopp", page("helper-key"), "키"),
        entry("Mac 계정 함께 쓰기", "Dopp", page("helper"), "Mac 것 같이 쓰기"),
        entry("먼저 쓸 연결", "Dopp", page("helper")),
        entry("모델과 추론", "Dopp", page("helper-models"), "모델", "모델 목록 설정", "모델 고르기"),
        entry("웹 검색", "Dopp", page("helper")),
        entry("보낼 기록", "Dopp", page("helper"), "logs", "로그"),
        entry("적용 방식", "Dopp", page("helper"), "Dopp이 바꿀 때", "제안만", "자동 적용", "전권"),
        entry("허용 목록", "Dopp", page("helper-allow"), "Dopp이 바꿀 수 있는 것", "What Dopp can change"),
        entry("셸로 명령 실행", "Dopp", page("helper"), "셸", "승인 방식", "판정 모델", "판정 모델 추론", "판정 강도"),
        entry("다시 묻지 않는 명령", "Dopp", page("helper-grants"), "명령"),
        entry("바꾼 기록", "Dopp", page("helper-journal"), "되돌리기"),
        entry("월 한도", "Dopp", page("helper"), "limit", "budget", "한도", "요금"),
        entry("질문당 한도", "Dopp", page("helper"), "한 번에 최대", "한 번 최대 금액"),
        entry("사용 내역", "Dopp", page("helper-usage"), "cost", "usage", "비용"),
        entry("대화 지우기", "Dopp", page("helper"), "새 대화"),

        entry("자동으로 지우기", "저장 공간", page("storage"), "자동 정리", "캐시"),
        entry("캐시 상한", "저장 공간", page("storage"), "cache size", "캐시 한도"),
        entry("보관 기간", "저장 공간", page("storage"), "캐시 보관"),
        entry("캐시 지우기", "저장 공간", page("storage"), "지금 캐시 지우기", "캐시 지금 정리"),

        entry("기록 남기기", "앱 부하", page("monitor"), "기록"),
        entry("백그라운드에서도 기록", "앱 부하", page("monitor")),
        entry("갱신 주기", "앱 부하", page("monitor")),
        entry("보관 기간", "앱 부하", page("monitor"), "기록 보관"),
        entry("용량 상한", "앱 부하", page("monitor")),
        entry("항목 고르기", "앱 부하", page("monitor"), "disk", "기록 보기", "디스크 읽기", "디스크 쓰기", "CPU 전력(추정)", "CPU 추정 전력"),
        entry("기록 지우기", "앱 부하", page("monitor")),

        entry("미러링 중 화면 보호", "화면 보호", V4PageHost.GUARD, "검은 화면"),
        entry("접근성", "화면 보호", V4PageHost.GUARD, "제한된 설정"),
        entry("보호 해제 연습", "화면 보호", V4PageHost.GUARD),
        entry("화면 보호 안내", "화면 보호", V4PageHost.GUARD),

        entry("앱 버전", "업데이트", page("about"), "버전"),
        entry("업데이트 확인", "업데이트", page("about")),
        entry("연결된 Mac에서 업데이트 받기", "업데이트", page("about"), "Allow updates from paired Mac"),
        entry("새 버전을 자동으로 받기", "업데이트", page("about"), "디버깅 없이도 업데이트 자동으로 받기", "디버깅 없이도 자동으로 받기"),
        entry("모바일 데이터로 업데이트 허용", "업데이트", page("about")),

        entry("진단 정보 보기", "진단", page("diagnostics"), "logs", "로그"),
        entry("진단 정보 복사", "진단", page("diagnostics")),
    )

    fun find(query: String, sdk: Int, english: (String) -> String? = { UiText.english("$it|page") ?: UiText.english(it) }): List<Entry> {
        val wanted = plain(query)
        if (wanted.isEmpty()) return emptyList()
        val letters = letters(wanted)
        return entries.mapNotNull { entry ->
            if (sdk < entry.minSdk) null else rank(entry, wanted, letters, english)?.let { it to entry }
        }.sortedBy { it.first }.map { it.second }
    }

    fun has(name: String, query: String): Boolean {
        val wanted = plain(query)
        return wanted in plain(name) || letters(wanted) in letters(plain(name))
    }

    private fun rank(entry: Entry, wanted: String, letters: String, english: (String) -> String?): Int? {
        val names = listOfNotNull(entry.title, english(entry.title)).map(::plain)
        val others = entry.was + entry.was.mapNotNull(english)
        return when {
            names.any { it.startsWith(wanted) } -> 0
            names.any { wanted in it } -> 1
            others.any { wanted in plain(it) } -> 2
            names.any { letters in letters(it) } -> 3
            others.any { letters in letters(plain(it)) } -> 4
            else -> null
        }
    }

    private fun plain(words: String) = words.lowercase().filterNot { it.isWhitespace() }

    private const val FIRST = "ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ"
    private const val MIDDLE = "ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ"
    private const val LAST = " ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ"

    private fun letters(words: String) = buildString {
        words.forEach { letter ->
            val at = letter - '가'
            if (at !in 0..('힣' - '가')) append(letter) else {
                append(FIRST[at / 588])
                append(MIDDLE[at % 588 / 28])
                if (at % 28 > 0) append(LAST[at % 28])
            }
        }
    }
}
