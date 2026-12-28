import AndroidRelayCore
import Foundation

enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case connection, features, screen, calls, notifications, clipboard, files, storage, general, privacyHelp
    var id: String { rawValue }
    var titleKey: String {
        switch self {
        case .connection: "기기와 연결"
        case .features: "기능과 권한"
        case .screen: "화면"
        case .calls: "통화"
        case .notifications: "알림"
        case .clipboard: "클립보드"
        case .files: "사진과 파일"
        case .storage: "저장 공간과 성능"
        case .general: "일반"
        case .privacyHelp: "개인정보와 문제 해결"
        }
    }
    static let start = SettingsPage.features
    static func restoring(_ name: String) -> SettingsPage? {
        switch name {
        case "screenAndCalls": .screen
        case "privacy", "help": .privacyHelp
        default: SettingsPage(rawValue: name)
        }
    }
}

struct SettingsSearchItem: Identifiable, Equatable, Sendable {
    let id: String
    let page: SettingsPage
    let label: String
    var keywords: [String] = []
    var isAdvanced = false
    var location: SettingsLocation { SettingsLocation(page: page, itemID: id) }
}

enum SettingsSearchIndex {
    static let items = makeItems(language: .korean)
    private static let englishItems = makeItems(language: .english)
    private static let snapshots = (
        korean: SettingsSearchSnapshot(
            items: items, aliases: englishItems,
            pageTitle: { L10n.render(.init(stringLiteral: $0.titleKey), language: .korean) },
            aliasPageTitle: { L10n.render(.init(stringLiteral: $0.titleKey), language: .english) },
            pageNames: { V4SettingsEntry.searchPageNames($0) }),
        english: SettingsSearchSnapshot(
            items: englishItems, aliases: items,
            pageTitle: { L10n.render(.init(stringLiteral: $0.titleKey), language: .english) },
            pageNames: { V4SettingsEntry.searchPageNames($0) })
    )
    private static let itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

    static func snapshot(for language: AppLanguage) -> SettingsSearchSnapshot {
        switch language {
        case .korean: return snapshots.korean
        case .english: return snapshots.english
        }
    }

    static func search(_ query: String) -> [SettingsSearchItem] {
        snapshot(for: L10n.language).search(query)
    }

    static func search(_ query: String, localize: (String) -> String) -> [SettingsSearchItem] {
        let translated = items.map { item in
            SettingsSearchItem(
                id: item.id, page: item.page, label: localize(item.label),
                keywords: item.keywords.map(localize), isAdvanced: item.isAdvanced)
        }
        return SettingsSearchSnapshot(
            items: translated, aliases: items,
            pageTitle: { localize($0.titleKey) }, pageNames: { V4SettingsEntry.searchPageNames($0) }
        ).search(query)
    }

    static func item(_ id: String?) -> SettingsSearchItem? {
        id.flatMap { itemsByID[$0] }
    }

    private static func makeItems(language: AppLanguage) -> [SettingsSearchItem] {
        [
            .init(id: "language", page: .general, label: L10n.render("앱 언어", language: language)),
            .init(
                id: "login-start", page: .general, label: L10n.render("로그인 시 시작", language: language),
                keywords: [L10n.render("시작", language: language)]),
            .init(
                id: "relaunch", page: .general, label: L10n.render("예기치 않게 종료되면 다시 열기", language: language),
                keywords: [L10n.render("시작", language: language)]),
            .init(
                id: "app-version", page: .general, label: L10n.render("Mac 앱 버전", language: language),
                keywords: [
                    L10n.render("앱 정보", language: language),
                    L10n.render("버전", language: language),
                ]),
            .init(
                id: "update-channel", page: .general, label: L10n.render("업데이트 채널", language: language),
                keywords: [L10n.render("Mac 앱 버전", language: language)]),
            .init(
                id: "update-automatic", page: .general, label: L10n.render("업데이트 방식", language: language),
                keywords: [L10n.render("Mac 앱 버전", language: language)]),
            .init(id: "mac-update", page: .general, label: L10n.render("Mac 앱 업데이트", language: language)),
            .init(
                id: "updates", page: .general, label: L10n.render("폰 앱 업데이트", language: language),
                keywords: [L10n.render("휴대폰 앱 업데이트", language: language), L10n.render("버전", language: language)]),
            .init(
                id: "appearance", page: .general, label: L10n.render("화면 모드", language: language),
                keywords: [
                    L10n.render("테마", language: language),
                    L10n.render("모양", language: language),
                    L10n.render("밝게", language: language),
                    L10n.render("어둡게", language: language),
                    L10n.render("라이트", language: language),
                    L10n.render("다크", language: language),
                ]),
            .init(
                id: "accent", page: .general, label: L10n.render("강조 색", language: language),
                keywords: [L10n.render("강조 색상", language: language)]),
            .init(
                id: "media-card", page: .general, label: L10n.render("미디어 카드", language: language),
                keywords: [
                    L10n.render("작게", language: language), L10n.render("크게", language: language),
                    L10n.render("접기", language: language),
                    L10n.render("사이드바에 표시", language: language), L10n.render("썸네일 배경", language: language),
                ]),
            .init(
                id: "quick-access", page: .calls, label: L10n.render("빠른 실행", language: language),
                keywords: [
                    L10n.render("단축키", language: language),
                    L10n.render("전화 또는 문자", language: language),
                    L10n.render("전화 빠른 걸기", language: language),
                    L10n.render("전화 열기", language: language),
                    L10n.render("전화 수신 창 미리보기", language: language),
                ]),
            .init(
                id: "guides", page: .general, label: L10n.render("단계별 안내", language: language),
                keywords: [
                    L10n.render("단계별 안내 보이기", language: language),
                    L10n.render("다시 알리지 않음", language: language),
                ]),
            .init(id: "v4-permissions", page: .features, label: L10n.render("권한 및 제어", language: language)),
            .init(
                id: "mac-find", page: .features, label: L10n.render("폰에서 찾기 허용", language: language),
                keywords: [
                    L10n.render("Mac 찾기", language: language),
                    L10n.render("다른 소리 넣기", language: language),
                    L10n.render("미리 듣기", language: language),
                    L10n.render("찾기 알림 소리", language: language),
                    L10n.render("폰이 이 Mac에 할 수 있는 일", language: language),
                ]),
            .init(
                id: "mac-screen-sharing", page: .connection, label: L10n.render("Mac 화면을 폰으로 보기", language: language),
                keywords: [
                    L10n.render("공유 디스플레이", language: language),
                    L10n.render("화면 조작도 허용", language: language),
                ]),
            .init(
                id: "mac-permissions", page: .connection, label: L10n.render("이 Mac의 현재 권한", language: language),
                keywords: [L10n.render("손쉬운 사용", language: language)]
                    + (MacScreenViewing.offered ? [L10n.render("화면 기록", language: language)] : [])),
            .init(
                id: "permission-inbox", page: .connection, label: L10n.render("이 Mac이 받은 권한 요청 내역", language: language)),
            .init(
                id: "phone-permission-request", page: .connection, label: L10n.render("폰에 권한 요청", language: language),
                keywords: [L10n.render("접근성(화면 가리기)", language: language)]),
            .init(
                id: "mac-media-control", page: .features, label: L10n.render("Mac에서 재생 중인 것", language: language),
                keywords: [
                    "Music", "Spotify", L10n.render("미디어 자동화", language: language),
                    L10n.render("웹 영상과 다른 앱도 표시", language: language), L10n.render("시스템 설정 열기", language: language),
                ]),
            .init(
                id: "features", page: .features, label: L10n.render("기능", language: language),
                keywords: [
                    L10n.render("설정 홈", language: language), L10n.render("문자", language: language),
                    L10n.render("전화", language: language),
                    L10n.render("사진", language: language),
                    L10n.render("파일", language: language),
                    L10n.render("클립보드", language: language),
                    L10n.render("화면", language: language),
                    L10n.render("알림", language: language),
                ]),
            .init(id: "developer", page: .general, label: L10n.render("개발자 모드", language: language)),
            .init(
                id: "devices", page: .connection, label: L10n.render("저장된 기기", language: language),
                keywords: [
                    L10n.render("주 기기", language: language),
                    L10n.render("기기 이름 바꾸기", language: language),
                    L10n.render("기기 지우기", language: language),
                    L10n.render("이 기기 사용", language: language),
                ]),
            .init(
                id: "add-device", page: .connection, label: L10n.render("기기 추가", language: language),
                keywords: [
                    L10n.render("폰 연결하기", language: language),
                    L10n.render("페어링", language: language),
                ]),
            .init(
                id: "connection-status", page: .connection, label: L10n.render("연결 상태", language: language),
                keywords: [
                    L10n.render("연결하기", language: language),
                    L10n.render("연결 끊기", language: language),
                    L10n.render("다시 시도", language: language),
                    L10n.render("다시 연결", language: language),
                    L10n.render("잠시 멈춤", language: language),
                    L10n.render("연결 상태 새로고침", language: language),
                ]),
            .init(
                id: "internet-tunnel", page: .connection, label: L10n.render("Cloudflare 터널", language: language),
                keywords: [
                    L10n.render("인터넷 연결", language: language),
                    L10n.render("터널", language: language),
                    L10n.render("터널 켜기", language: language),
                    L10n.render("터널 끄기", language: language),
                    L10n.render("설정 안내", language: language),
                    L10n.render("Cloudflare 터널 설정", language: language),
                    L10n.render("Tailscale", language: language),
                    L10n.render("Tailscale 설정", language: language),
                    L10n.render("폰에 보낼 주소", language: language),
                    L10n.render("인터넷 연결 지우기", language: language),
                ]),
            .init(
                id: "offline-content", page: .connection, label: L10n.render("콘텐츠 내려받기", language: language),
                keywords: [
                    L10n.render("오프라인", language: language),
                    L10n.render("자동으로 내려받기", language: language),
                    L10n.render("자동 다운로드", language: language),
                    L10n.render("모바일 데이터에서도 받기", language: language),
                    L10n.render("핫스팟과 데이터 제한 Wi-Fi에서도 받기", language: language),
                    L10n.render("모바일 데이터", language: language),
                    L10n.render("폰 데이터", language: language),
                    L10n.render("셀룰러", language: language),
                    L10n.render("핫스팟", language: language),
                    L10n.render("데이터 제한 Wi-Fi", language: language),
                    L10n.render("썸네일", language: language),
                    L10n.render("지금 업데이트", language: language),
                ]),
            .init(
                id: "route-policy", page: .connection, label: L10n.render("연결 방식", language: language),
                keywords: [
                    L10n.render("경로 선택", language: language),
                    L10n.render("고급", language: language),
                    L10n.render("자동 전환", language: language),
                ],
                isAdvanced: true),
            .init(
                id: "wireless", page: .connection, label: "Wi-Fi",
                keywords: [
                    L10n.render("폰 주소", language: language),
                    L10n.render("이 주소로 연결", language: language),
                ],
                isAdvanced: true),
            .init(
                id: "wireless-switch", page: .connection, label: L10n.render("케이블에서 무선으로 전환", language: language),
                isAdvanced: true),
            .init(
                id: "wireless-auto", page: .connection, label: L10n.render("자동 다시 연결", language: language),
                isAdvanced: true),
            .init(
                id: "legacy-wifi", page: .connection, label: L10n.render("기존 Wi-Fi ADB 허용", language: language),
                keywords: [L10n.render("무선 디버깅", language: language), "tcpip"], isAdvanced: true),
            .init(
                id: "phone-debugging", page: .connection, label: L10n.render("무선 디버깅", language: language),
                keywords: [L10n.render("USB 디버깅", language: language), "ADB"], isAdvanced: true),
            .init(
                id: "wireless-restore", page: .connection,
                label: L10n.render("폰 재시작 후 무선 디버깅 자동 복원", language: language), isAdvanced: true),
            .init(
                id: "pair-existing", page: .connection, label: L10n.render("이미 연결된 기기 등록", language: language),
                keywords: [
                    L10n.render("페어링 대상", language: language),
                    L10n.render("선택한 기기 등록", language: language),
                ], isAdvanced: true),
            .init(
                id: "server", page: .connection, label: L10n.render("서버 주소", language: language),
                keywords: [
                    L10n.render("인터넷", language: language),
                    L10n.render("관리자", language: language),
                ],
                isAdvanced: true),
            .init(
                id: "internet-video", page: .connection, label: L10n.render("영상 경로", language: language),
                keywords: [
                    L10n.render("인터넷 영상 경로", language: language),
                    L10n.render("중계", language: language),
                ],
                isAdvanced: true),
            .init(
                id: "internet-profile", page: .screen, label: L10n.render("인터넷 화질", language: language),
                keywords: [
                    L10n.render("화면 전송", language: language),
                    L10n.render("최대 품질", language: language),
                ]),
            .init(
                id: "internet-size", page: .screen, label: L10n.render("영상 해상도", language: language),
                keywords: [
                    L10n.render("인터넷 화질", language: language),
                    L10n.render("인터넷", language: language),
                ]),
            .init(
                id: "internet-bitrate", page: .screen, label: L10n.render("데이터 상한", language: language),
                keywords: [L10n.render("인터넷 화질", language: language)]),
            .init(
                id: "internet-fps", page: .screen, label: L10n.render("프레임", language: language),
                keywords: [L10n.render("인터넷 화질", language: language)]),
            .init(
                id: "internet-codec", page: .screen, label: L10n.render("코덱", language: language),
                keywords: [L10n.render("인터넷 화질", language: language)]),
            .init(
                id: "screen-cover", page: .screen, label: L10n.render("미러링 중 폰 화면 가리기", language: language),
                keywords: [
                    L10n.render("화면을 여는 동안 폰 화면 가리기", language: language),
                    L10n.render("번인", language: language),
                    L10n.render("보호", language: language),
                ]),
            .init(
                id: "mac-away", page: .screen, label: L10n.render("Mac이 잠기거나 잠들면", language: language),
                keywords: [
                    L10n.render("잠금", language: language),
                    L10n.render("잠자기", language: language),
                    L10n.render("폰 화면 끄기", language: language),
                ]),
            .init(
                id: "screen-recovery", page: .screen, label: L10n.render("화면이 안 올 때", language: language),
                keywords: [
                    L10n.render("자동 다시 연결", language: language),
                    L10n.render("검은 화면", language: language),
                ]),
            .init(
                id: "message-preview", page: .calls, label: L10n.render("미리보기와 인증번호 보기", language: language),
                keywords: [L10n.render("문자", language: language), L10n.render("미리보기 숨기기", language: language)]),
            .init(
                id: "call-audio", page: .calls, label: L10n.render("Mac에서 통화 듣기", language: language),
                keywords: [
                    L10n.render("헤드폰", language: language),
                    L10n.render("마이크", language: language),
                    L10n.render("스피커", language: language),
                ]),
            .init(
                id: "call-pause-playback", page: .calls, label: L10n.render("통화 중 Mac 소리 멈추기", language: language),
                keywords: [
                    L10n.render("이어폰을 Mac과 폰에 함께 연결했을 때 통화가 이어폰으로 들리도록 도와요.", language: language),
                    L10n.render("헤드폰", language: language), L10n.render("일시 정지", language: language),
                    L10n.render("재생", language: language),
                ]),
            .init(
                id: "call-overlay", page: .calls, label: L10n.render("폰에서 처리하는 통화도 작은 창 표시", language: language),
                keywords: [L10n.render("이 전화 숨기기", language: language)]),
            .init(id: "mac-dial", page: .calls, label: L10n.render("Mac에서 전화 걸기", language: language)),
            .init(
                id: "dial-permission", page: .calls, label: L10n.render("전화 걸기", language: language),
                keywords: [L10n.render("폰에서 허용할 권한", language: language)]),
            .init(
                id: "answer-permission", page: .calls, label: L10n.render("전화 받기|permission", language: language),
                keywords: [L10n.render("폰에서 허용할 권한", language: language)]),
            .init(
                id: "history-permission", page: .calls, label: L10n.render("통화 기록", language: language),
                keywords: [L10n.render("폰에서 허용할 권한", language: language)]),
            .init(
                id: "nearby-permission", page: .calls, label: L10n.render("주변 기기", language: language),
                keywords: [
                    L10n.render("블루투스", language: language),
                    L10n.render("권한", language: language),
                ]),
            .init(
                id: "screen-idle", page: .screen, label: L10n.render("조작 없으면 다시 가리기", language: language),
                keywords: [L10n.render("가리기 해제 후", language: language)]),
            .init(
                id: "screen-protection-status", page: .screen, label: L10n.render("폰에서 화면 보호 설정 열기", language: language)
            ),
            .init(
                id: "screen-quality", page: .screen, label: L10n.render("USB 및 Wi-Fi 화질", language: language),
                keywords: [
                    L10n.render("영상 해상도", language: language),
                    L10n.render("데이터 상한", language: language),
                    L10n.render("프레임", language: language),
                    L10n.render("코덱", language: language),
                    L10n.render("화질", language: language),
                    L10n.render("품질", language: language),
                ]),
            .init(
                id: "recorded-unlock", page: .screen, label: L10n.render("화면 열 때 자동 잠금 해제 입력", language: language),
                keywords: [L10n.render("잠금 해제 입력 기록하기", language: language)]),
            .init(
                id: "screen-capture-route", page: .screen, label: L10n.render("화면 공유로 보기", language: language),
                keywords: [L10n.render("화면 캡처 경로", language: language)]),
            .init(
                id: "keyboard-language", page: .screen,
                label: L10n.render("Mac 한/영 전환에 폰 키보드 맞추기", language: language)),
            .init(
                id: "mirror-v4-title", page: .screen, label: L10n.render("제목 줄에 보일 것", language: language),
                keywords: ["FPS"]),
            .init(id: "trackpad", page: .screen, label: L10n.render("트랙패드 스크롤 감도", language: language)),
            .init(id: "mouse-wheel", page: .screen, label: L10n.render("휠 스크롤 감도", language: language)),
            .init(
                id: "mirror-chrome", page: .screen, label: L10n.render("화면 창 모양", language: language),
                keywords: [
                    L10n.render("도구 막대", language: language), L10n.render("가장자리 막대", language: language),
                    L10n.render("폰 모양", language: language), L10n.render("명령 팔레트", language: language),
                    L10n.render("도구 막대 위치", language: language), L10n.render("곁 서랍 위치", language: language),
                    L10n.render("버튼과 패널", language: language), L10n.render("막대", language: language),
                ]),
            .init(
                id: "mirror-toolbar", page: .screen, label: L10n.render("화면 도구 막대", language: language),
                keywords: [L10n.render("버튼 순서", language: language), L10n.render("툴바 설정", language: language)]),
            .init(
                id: "mouse-buttons", page: .screen, label: L10n.render("마우스 버튼", language: language),
                keywords: [L10n.render("옆 버튼, 뒤로", language: language)]),
            .init(
                id: "bulk-enable", page: .features, label: L10n.render("모두 켜고 권한 요청", language: language),
                keywords: [L10n.render("모든 기능 켜기", language: language)]),
            .init(
                id: "notifications-default", page: .notifications, label: L10n.render("기본 알림 방식", language: language),
                keywords: [
                    L10n.render("기본값", language: language), L10n.render("개인정보 보호", language: language),
                    L10n.render("민감한 내용 숨기기", language: language), L10n.render("알림 미리보기", language: language),
                    L10n.render("인증번호 알림 받기", language: language), L10n.render("미리보기 방식", language: language),
                ]),
            .init(
                id: "notifications-codes", page: .notifications, label: L10n.render("인증번호 알림 받기", language: language),
                keywords: [L10n.render("인증번호", language: language), "OTP"]),
            .init(
                id: "notifications-codes-copy", page: .notifications,
                label: L10n.render("인증번호 자동 복사", language: language),
                keywords: [L10n.render("인증번호", language: language), "OTP", L10n.render("자동 복사", language: language)]),
            .init(
                id: "notifications-apps", page: .notifications, label: L10n.render("앱별 알림", language: language),
                keywords: [
                    L10n.render("앱 검색", language: language), L10n.render("알림을 보여 줄 곳", language: language),
                    L10n.render("이 앱 알림 연동 끄기", language: language), L10n.render("알림을 자동으로 읽음 처리", language: language),
                    L10n.render("사용자 설정", language: language), L10n.render("알림 미리보기", language: language),
                ]),
            .init(
                id: "notifications-auto-dismiss", page: .notifications,
                label: L10n.render("자동으로 지우기", language: language),
                keywords: [L10n.render("규칙 추가", language: language)]),
            .init(id: "clipboard-feature", page: .clipboard, label: L10n.render("클립보드", language: language)),
            .init(id: "clipboard-automatic", page: .clipboard, label: L10n.render("클립보드 자동 공유", language: language)),
            .init(id: "clipboard-direction", page: .clipboard, label: L10n.render("공유 방향", language: language)),
            .init(id: "clipboard-history", page: .clipboard, label: L10n.render("보관 개수", language: language)),
            .init(id: "file-features", page: .files, label: L10n.render("사진과 파일", language: language)),
            .init(
                id: "receive-folder", page: .files, label: L10n.render("Mac 저장 폴더", language: language),
                keywords: [
                    L10n.render("파일 저장", language: language),
                    L10n.render("바꾸기", language: language),
                    L10n.render("다운로드", language: language),
                ]),
            .init(
                id: "open-receive-folder", page: .files, label: L10n.render("Mac 저장 폴더 열기", language: language),
                keywords: [L10n.render("받은 파일 폴더 열기", language: language), "Finder"]),
            .init(
                id: "storage-usage", page: .storage, label: L10n.render("전체 사용량", language: language),
                keywords: [
                    L10n.render("저장 공간", language: language),
                    L10n.render("용량", language: language),
                    L10n.render("캐시 상한", language: language),
                    L10n.render("자동 정리", language: language),
                    L10n.render("보관 기간", language: language),
                    L10n.render("캐시 지금 정리", language: language),
                    L10n.render("캐시 폴더", language: language),
                ]),
            .init(
                id: "clipboard-history-storage", page: .clipboard, label: L10n.render("기기별 기록 상한", language: language),
                keywords: [
                    L10n.render("기록 보관", language: language), L10n.render("기록 용량", language: language),
                    L10n.render("클립보드 기록", language: language),
                    L10n.render("저장 공간", language: language), "MB", "MiB",
                ]),
            .init(
                id: "performance", page: .storage, label: L10n.render("앱 부하", language: language),
                keywords: [
                    L10n.render("성능", language: language), "CPU", "RAM", "GPU", L10n.render("전력", language: language),
                    L10n.render("갱신 주기", language: language),
                ]),
            .init(
                id: "performance-history", page: .storage, label: L10n.render("앱 부하 기록", language: language),
                keywords: [
                    L10n.render("백그라운드에서도 기록", language: language),
                    L10n.render("기록 지우기", language: language),
                ]),
            .init(
                id: "application-traffic", page: .storage, label: L10n.render("송수신량과 속도 표시", language: language),
                keywords: ["MB", "Mbps", L10n.render("앱 데이터", language: language)]),
            .init(
                id: "privacy-data", page: .privacyHelp, label: L10n.render("개인정보 처리 안내", language: language),
                keywords: [L10n.render("공유 데이터", language: language)]),
            .init(
                id: "clear-cache", page: .storage, label: L10n.render("연결 멈추고 캐시 비우기", language: language),
                keywords: [L10n.render("개인정보 보호", language: language)]),
            .init(
                id: "help-connection", page: .privacyHelp, label: L10n.render("다시 연결", language: language),
                keywords: [L10n.render("연결 상태 새로고침", language: language)]),
            .init(
                id: "latency", page: .privacyHelp, label: L10n.render("지연 측정", language: language),
                keywords: [
                    L10n.render("움직이는 진단 화면 열기", language: language), L10n.render("정지 진단 화면 열기", language: language),
                ]),
            .init(id: "connection-metrics", page: .privacyHelp, label: L10n.render("최근 1시간", language: language)),
            .init(
                id: "phone-data", page: .connection, label: L10n.render("폰 앱 데이터", language: language),
                keywords: [
                    L10n.render("오늘 쓴 모바일 데이터", language: language),
                    L10n.render("모바일 데이터", language: language),
                    L10n.render("셀룰러", language: language),
                ]),
            .init(
                id: "diagnostics", page: .privacyHelp, label: L10n.render("진단 내보내기", language: language),
                keywords: [
                    L10n.render("진단", language: language), L10n.render("문제 해결 안내", language: language),
                    L10n.render("오류 코드", language: language), L10n.render("기술 정보", language: language),
                ]),
            .init(id: "helper-tools", page: .privacyHelp, label: L10n.render("OpenAI 도구와 권한", language: language)),
            .init(id: "helper-usage", page: .privacyHelp, label: L10n.render("사용 내역", language: language)),
            .init(
                id: "helper-notification-auto", page: .privacyHelp,
                label: L10n.render("알림 알아서 챙기기", language: language),
                keywords: [
                    "Dopp", L10n.render("미리 알림", language: language), L10n.render("오늘 챙길 것", language: language),
                    L10n.render("소리로 읽기", language: language),
                ]),
            .init(
                id: "helper-notification-phone", page: .privacyHelp, label: L10n.render("폰에서도 알리기", language: language),
                keywords: [
                    "Dopp", L10n.render("미리 알림", language: language), L10n.render("챙긴 일", language: language),
                    "Android",
                ]),
            .init(
                id: "helper-dopp-memory", page: .privacyHelp, label: L10n.render("Dopp가 알아둘 것", language: language),
                keywords: [
                    "Dopp", L10n.render("내 이름과 호칭", language: language), L10n.render("사람", language: language),
                    L10n.render("중요", language: language),
                ]),
            .init(
                id: "helper-notification-rules", page: .privacyHelp, label: L10n.render("Dopp 알림", language: language),
                keywords: [
                    "Dopp", L10n.render("모아보기와 알림 규칙", language: language), L10n.render("모아보기", language: language),
                    L10n.render("알림 규칙", language: language), L10n.render("규칙", language: language),
                    L10n.render("규칙 관리", language: language), L10n.render("챙긴 일", language: language),
                    L10n.render("분류", language: language), L10n.render("미리 알림", language: language),
                    L10n.render("일정 추가", language: language),
                    L10n.render("요약", language: language),
                ]),
            .init(
                id: "helper-providers", page: .privacyHelp, label: L10n.render("Dopp API 관리", language: language),
                keywords: [
                    "OAuth", "OpenRouter", "OpenCode Go", "오픈라우터", "오픈코드", "클로드", "제미나이", "Wiro", "DeepSeek", "Grok",
                    "xAI", "Gemini", "Claude", "Anthropic", "OpenAI", L10n.render("API 추가", language: language),
                ]),
            .init(
                id: "helper-chatgpt", page: .privacyHelp, label: L10n.render("ChatGPT 로그인", language: language),
                keywords: [L10n.render("도우미", language: language), L10n.render("ChatGPT 플랜", language: language)]),
            .init(
                id: "helper-key", page: .privacyHelp, label: L10n.render("OpenAI API 키", language: language),
                keywords: [L10n.render("도우미", language: language)]),
            .init(
                id: "helper-model", page: .privacyHelp, label: L10n.render("모델과 추론", language: language),
                keywords: [L10n.render("도우미", language: language)]),
            .init(
                id: "helper-web-search", page: .privacyHelp, label: L10n.render("웹 검색", language: language),
                keywords: [L10n.render("도우미", language: language)]),
            .init(
                id: "helper-log-window", page: .privacyHelp, label: L10n.render("보낼 기록", language: language),
                keywords: [L10n.render("도우미", language: language)]),
            .init(
                id: "helper-apply-mode", page: .privacyHelp, label: L10n.render("적용 방식", language: language),
                keywords: [
                    L10n.render("도우미가 바꿀 때", language: language), L10n.render("허용 목록", language: language),
                    "Dopp이 바꿀 수 있는 것", "What Dopp can change", L10n.render("제안만", language: language),
                    L10n.render("자동 적용", language: language),
                    L10n.render("전권", language: language),
                ]),
            .init(
                id: "helper-shell", page: .privacyHelp, label: L10n.render("셸로 명령 실행", language: language),
                keywords: [
                    L10n.render("셸", language: language), L10n.render("승인 방식", language: language),
                    L10n.render("판정 모델", language: language), L10n.render("판정 모델 추론", language: language),
                    "판정 강도", "Judge effort", L10n.render("매번 묻기", language: language),
                ]),
            .init(
                id: "helper-grants", page: .privacyHelp, label: L10n.render("다시 묻지 않는 명령", language: language),
                keywords: [L10n.render("다시 묻지 않기", language: language)]),
            .init(
                id: "helper-monthly-limit", page: .privacyHelp, label: L10n.render("API 키 사용 한도", language: language),
                keywords: [L10n.render("월 한도", language: language)]),
            .init(
                id: "helper-question-limit", page: .privacyHelp, label: L10n.render("질문당 한도", language: language),
                keywords: [L10n.render("API 키 사용 한도", language: language), "한 번에 최대", "Max per question"]),
            .init(
                id: "feature-notifications", page: .features, label: L10n.render("알림", language: language),
                keywords: [L10n.render("기능", language: language)]),
            .init(
                id: "feature-messages", page: .features, label: L10n.render("문자", language: language),
                keywords: [L10n.render("기능", language: language)]),
            .init(
                id: "feature-calls", page: .features, label: L10n.render("전화", language: language),
                keywords: [L10n.render("기능", language: language)]),
            .init(
                id: "feature-photos", page: .features, label: L10n.render("사진", language: language),
                keywords: [L10n.render("기능", language: language)]),
            .init(
                id: "feature-files", page: .features, label: L10n.render("파일", language: language),
                keywords: [L10n.render("기능", language: language)]),
            .init(
                id: "feature-clipboard", page: .features, label: L10n.render("클립보드", language: language),
                keywords: [L10n.render("기능", language: language)]),
            .init(
                id: "feature-screen", page: .features, label: L10n.render("화면", language: language),
                keywords: [L10n.render("기능", language: language)]),
        ].filter { MacScreenViewing.offered || $0.id != "mac-screen-sharing" }
    }
}

final class SettingsSearchSnapshot: Sendable {
    private struct Entry: Sendable {
        let item: SettingsSearchItem
        let label: String
        let haystack: String
    }
    let items: [SettingsSearchItem]
    private let entries: [Entry]

    init(
        items: [SettingsSearchItem], aliases: [SettingsSearchItem], pageTitle: (SettingsPage) -> String,
        aliasPageTitle: (SettingsPage) -> String = { $0.titleKey },
        pageNames: (SettingsSearchItem) -> [String] = { _ in [] }
    ) {
        self.items = items
        let aliasesByID = Dictionary(uniqueKeysWithValues: aliases.map { ($0.id, $0) })
        entries = items.map { item in
            let alias = aliasesByID[item.id]
            let fields =
                [item.label, pageTitle(item.page), aliasPageTitle(item.page), item.page.titleKey]
                + item.keywords + (alias.map { [$0.label] + $0.keywords } ?? []) + pageNames(item)
            let haystack = Self.normalize(fields.joined(separator: " "))
            let former = Self.formerWords.filter { haystack.contains(Self.normalize($0.now)) }.map(\.before)
            return Entry(
                item: item, label: Self.normalize(item.label),
                haystack: former.isEmpty ? haystack : haystack + " " + Self.normalize(former.joined(separator: " ")))
        }
    }

    static let formerWords: [(now: String, before: String)] = [
        ("폰", "휴대폰 휴대전화 핸드폰"), ("Mac", "맥"), ("Dopp", "도우미 AI 도우미"), ("미리보기", "미리 보기"),
        ("바꾸", "변경 수정"), ("바뀐", "변경"), ("바꾼", "변경 수정"), ("삭제", "제거"), ("지우", "비우기 정리"), ("지운", "정리"),
        ("새로고침", "다시 불러오기 갱신"), ("다시 확인", "새로고침 다시 불러오기 갱신"), ("릴레이", "중계"), ("Bluetooth", "블루투스"),
        ("도구 막대", "툴바 도구 모음"), ("사이드 패널", "곁 서랍"), ("단계별 안내", "가이드"), ("다시 시도", "재시도"), ("켜짐", "켬"), ("꺼짐", "끔"),
        ("허용됨", "허용했어요"),
        ("허용 필요", "확인 필요"), ("스크린샷", "캡처"), ("MB", "MiB"), ("GB", "GiB"),
    ]

    func search(_ query: String) -> [SettingsSearchItem] {
        let normalizedQuery = Self.normalize(query)
        let words = normalizedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var exact: [SettingsSearchItem] = []
        var labels: [SettingsSearchItem] = []
        var related: [SettingsSearchItem] = []
        for entry in entries where words.allSatisfy({ entry.haystack.contains($0) }) {
            if entry.label == normalizedQuery {
                exact.append(entry.item)
            } else if words.allSatisfy({ entry.label.contains($0) }) {
                labels.append(entry.item)
            } else {
                related.append(entry.item)
            }
        }
        return exact + labels + related
    }

    private static func normalize(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
