import AndroidRelayCore
import Foundation

enum DiagnosticTopic: String, CaseIterable, Identifiable {
    case usb, link, local, ended, internet, stale, expiry, command, timeout, busy
    case auth, clock, update, format, permission, phone, screen, capture, audio, control
    case cover, clipboard, messages, calls, bluetooth, notifications, hiddenContent, folder, file, storage, app, unknown

    static let hiddenContentTexts: Set<String> = ["민감한 알림 콘텐츠 숨김", "숨긴 콘텐츠입니다"]

    static func explainsHidden(_ text: String) -> Bool {
        hiddenContentTexts.contains(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static let dateSettings = URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!

    var id: String { rawValue }

    struct Advice {
        private let heading, description, step, followUp: LocalizedContent
        var title: String { L10n.render(heading) }
        var detail: String { L10n.render(description) }
        var first: String { L10n.render(step) }
        var next: String { L10n.render(followUp) }

        var reference: String {
            [heading, description, step, followUp].map { L10n.render($0, language: .english) }.joined(separator: "\n")
        }

        var korean: String {
            [heading, description, step, followUp].map { L10n.render($0, language: .korean) }.joined(separator: "\n")
        }

        let destination: SettingsDestination

        init(
            _ title: LocalizedContent, _ detail: LocalizedContent, _ first: LocalizedContent,
            _ next: LocalizedContent, _ destination: SettingsDestination
        ) {
            heading = title
            description = detail
            step = first
            followUp = next
            self.destination = destination
        }
    }

    var advice: Advice {
        switch self {
        case .usb:
            Advice(
                "USB 연결 복구", "Mac이 USB로 연결한 폰을 다시 확인하지 못했습니다.",
                "폰 잠금을 풀고 USB 연결 요청이 떠 있는지 확인하세요.",
                "데이터 전송용 케이블을 Mac에 직접 연결한 뒤 다시 연결하세요.", .connection)
        case .link:
            Advice(
                "기기 연결", "Mac과 폰이 연결을 유지하지 못했습니다.",
                "폰에서 Doppel을 열고 연결하려는 Mac을 확인하세요.",
                "같은 Wi-Fi나 USB로 연결해 보세요. 외부에서만 끊기면 인터넷 연결 설정을 확인하세요.", .connection)
        case .local:
            Advice(
                "같은 네트워크에서 연결", "두 기기 사이의 직접 연결에서 데이터를 주고받지 못했습니다.",
                "Mac과 폰의 Wi-Fi 이름이 같은지 확인하세요. 게스트 네트워크는 기기 간 연결을 막을 수 있습니다.",
                "USB로 다시 연결해 보세요. USB에서 잘 되면 Wi-Fi의 기기 간 통신 설정을 확인하세요.", .connection)
        case .ended:
            Advice(
                "폰과의 직접 연결 종료", "상대가 연결을 닫았거나 폰에서 연결 처리를 종료했습니다. 다시 연결하는 중에도 기록됩니다.",
                "지금 연결되어 있고 작업이 끝났다면 조치할 필요가 없습니다.",
                "작업 중에 반복해서 끊기면 폰에서 Doppel을 열고 같은 Wi-Fi나 USB로 다시 연결하세요.", .connection)
        case .internet:
            Advice(
                "인터넷으로 연결", "폰과 Mac이 서로 다른 네트워크에 있을 때 쓰는 연결 경로입니다.",
                "기기와 연결에서 사용 중인 인터넷 연결 방식을 확인하세요. 두 방식을 모두 켤 필요는 없습니다.",
                "Tailscale은 양쪽에서 연결하고 Mac의 공유 주소를 확인하세요. Cloudflare를 쓰면 터널 상태를 확인하세요.", .connection)
        case .stale:
            Advice(
                "기기 상태 갱신", "요청에 사용한 기기 정보가 오래되어 최신 상태를 확인하지 못했습니다.",
                "현재 선택한 폰과 연결 상태를 확인하고 목록을 새로고침하세요.",
                "보내기나 전화였다면 폰의 처리 결과를 먼저 확인하세요. 완료되지 않은 작업만 다시 시도하세요.", .connection)
        case .expiry:
            Advice(
                "요청 기한 만료", "작업을 처리하기 전에 요청의 유효 시간이 지났습니다.",
                "보내던 항목이 폰에 도착했는지 먼저 확인하세요.",
                "양쪽의 날짜와 시간이 맞는지 확인한 뒤 끝나지 않은 작업만 다시 시도하세요.", .connection)
        case .command:
            Advice(
                "Mac 명령 시간 초과", "Mac에서 실행한 명령이 제한 시간 안에 끝나지 않았습니다.",
                "폰의 잠금 화면이나 연결 허용 창에서 응답을 기다리고 있는지 확인하세요.",
                "연결된 폰과 경로를 확인하세요. 작업 결과를 확인한 뒤 필요한 경우에만 다시 시도하세요.", .connection)
        case .timeout:
            Advice(
                "응답 시간 초과", "요청한 작업의 응답이 제때 도착하지 않았습니다.",
                "폰에서 요청이 이미 처리됐는지 확인하세요.",
                "연결이 안정되면 목록을 새로고침하고 누락된 작업만 다시 시도하세요.", .connection)
        case .busy:
            Advice(
                "다른 작업 처리 중", "앞선 요청을 처리하는 동안 새 작업이 대기하거나 거절됐습니다.",
                "전송이나 화면 연결이 진행 중인지 확인하세요.",
                "앞선 작업이 끝난 뒤 한 번만 다시 시도하세요.", .connection)
        case .auth:
            Advice(
                "기기 인증", "두 기기의 연결 정보를 확인하지 못했습니다.",
                "서로 같은 연결을 선택했는지 Mac과 폰에서 확인하세요.",
                "두 앱의 버전과 자동 날짜 설정을 확인한 뒤 다시 연결하세요.", .connection)
        case .clock:
            Advice(
                "날짜와 시간", "두 기기의 시각이 맞지 않아 요청을 확인하지 못했습니다.",
                "폰과 Mac의 날짜, 시간, 시간대를 비교하세요.",
                "시각을 맞춘 뒤 두 기기를 다시 연결하세요.", .general)
        case .update:
            Advice(
                "폰 앱 버전과 업데이트", "앱 버전이나 지원 기능이 달라 요청을 처리하지 못했습니다.",
                "일반에서 Mac과 폰의 앱 버전을 확인하세요.",
                "업데이트가 필요하면 폰에서 설치 요청을 확인한 뒤 다시 연결하세요.", .updates)
        case .format:
            Advice(
                "데이터 형식", "받은 데이터의 일부를 읽거나 확인하지 못했습니다.",
                "두 기기에서 같은 기능을 지원하는 버전인지 확인하세요.",
                "새로고침한 뒤에도 반복되면 해당 작업의 시간과 진단 코드를 기록하세요.", .updates)
        case .permission:
            Advice(
                "접근 권한", "기능이 꺼져 있거나 필요한 권한이 없습니다.",
                "설정 홈에서 해당 기능의 Mac 상태와 폰 권한을 확인하세요.",
                "필요한 권한만 해당 기기에서 허용한 뒤 상태를 다시 확인하세요.", .features)
        case .phone:
            Advice(
                "폰 앱 응답", "폰에서 작업을 완료하지 못했습니다. 이 기록만으로 원인은 알 수 없습니다.",
                "폰에서 Doppel을 열고 대기 중인 확인 창을 살펴보세요.",
                "같은 작업이 계속 멈추면 기술 정보에서 코드와 연결 경로를 확인하세요.", .connection)
        case .screen:
            Advice(
                "폰 화면 열기", "화면을 열거나 영상 연결을 준비하는 과정에서 문제가 생겼습니다.",
                "폰 잠금을 풀고 화면 공유 요청이 있는지 확인하세요.",
                "열려 있는 화면 세션을 확인한 뒤 폰 화면 열기를 다시 누르세요.", .screen)
        case .capture:
            Advice(
                "화면 영상 수신", "폰의 화면 영상이 중단됐거나 영상을 전송하지 못했습니다.",
                "폰 화면이 켜져 있는지, 화면 공유가 중단됐는지 확인하세요.",
                "기존 화면 창을 닫고 다시 여세요. 특정 앱에서만 보이지 않는다면 그 앱의 화면 보호 설정을 확인하세요.", .screen)
        case .audio:
            Advice(
                "화면 소리", "폰 화면의 소리 전송이 중단됐습니다.",
                "먼저 폰에서 해당 앱의 소리가 재생되는지 확인하세요.",
                "Mac의 출력 장치와 음소거 상태를 확인한 뒤 화면을 다시 여세요.", .screen)
        case .control:
            Advice(
                "폰 화면 조작", "화면을 조작하는 명령을 주고받지 못했습니다.",
                "폰 잠금을 풀고 화면 조작 권한과 확인 창을 살펴보세요.",
                "화면 창을 닫고 다시 연 뒤 한 번만 조작해 보세요.", .screen)
        case .cover:
            Advice(
                "화면 가리기", "폰 화면을 가리거나 가린 상태를 확인하지 못했습니다.",
                "폰이 잠겨 있거나 통화 중이면 잠금을 풀거나 통화가 끝난 뒤 다시 시도하세요.",
                "폰에서 화면 제어 권한과 접근성 설정을 확인하세요. 확인 전에는 폰 화면이 보일 수 있습니다.", .screen)
        case .clipboard:
            Advice(
                "클립보드 적용", "폰에 복사한 내용을 적용하거나 결과를 확인하지 못했습니다.",
                "폰 잠금을 풀고 최신 항목이 이미 붙여넣어지는지 확인하세요.",
                "클립보드 설정에서 전송 방향과 폰 복사 감지 상태를 확인하세요.", .clipboard)
        case .messages:
            Advice(
                "문자와 연락처", "폰이 문자나 대화 목록, 연락처 일부를 읽지 못했습니다.",
                "폰에서 문자가 열리는지 확인하고 Doppel의 문자 권한을 살펴보세요.",
                "연락처 이름만 보이지 않으면 연락처 권한을 확인한 뒤 목록을 새로고침하세요.", .calls)
        case .calls:
            Advice(
                "전화와 통화 상태", "통화 상태가 바뀌었거나 폰에서 요청을 처리하지 못했습니다.",
                "폰에서 현재 통화 상태를 확인하세요. 통화가 끝난 경우 다시 응답할 수 없습니다.",
                "전화 설정에서 폰 권한과 통화 오디오를 확인하세요.", .calls)
        case .bluetooth:
            Advice(
                "통화 오디오", "Mac과 폰 사이의 Bluetooth 오디오 연결을 확인해야 합니다.",
                "폰의 통화 오디오가 이어폰 등 다른 기기로 연결됐는지 확인하세요.",
                "전화 설정에서 선택한 출력과 Bluetooth 연결을 확인하세요.", .calls)
        case .notifications:
            Advice(
                "알림 수신과 정리", "알림을 가져오거나 선택한 작업을 완료하지 못했습니다.",
                "폰에서 알림 접근 권한을 확인하고 해당 알림이 아직 남아 있는지 보세요.",
                "알림을 지워도 문자 대화는 읽음으로 바뀌지 않습니다. 문자에서 대화를 열어 확인하세요.", .notifications)
        case .hiddenContent:
            Advice(
                "알림 내용이 가려져 보임", "폰이 알림 내용을 숨기면 Mac에도 숨긴 채로 와요. 알림에 보이는 문구로 어느 경우인지 알 수 있어요.",
                "'민감한 알림 콘텐츠 숨김'이면 Android가 인증번호를 숨긴 거예요. Mac의 Doppel 설정 > 알림 > 인증번호 알림 받기에서 허용하세요.",
                "'숨긴 콘텐츠입니다'이면 폰의 보안 폴더가 숨긴 거예요. 폰에서 보안 폴더 > 설정 > 알림 > 알림 내용 > 내용 표시를 고르면 폴더가 잠겨 있을 때 폰의 알림 창에도 내용이 보여요. Doppel에서는 바꿀 수 없어요. 한 앱의 알림만 내용 없이 오면 그 앱의 미리보기 설정이 꺼져 있는 거예요.",
                .notifications)
        case .folder:
            Advice(
                "폰 폴더 접근", "폰에서 선택한 폴더가 없어졌거나 접근 권한이 바뀌었습니다.",
                "폰에서 폴더가 열리는지 확인하세요. 외장 저장소라면 연결 상태도 살펴보세요.",
                "폰에서 해당 폴더를 다시 선택하세요. 파일을 보낼 때는 쓰기 권한이 필요합니다.", .files)
        case .file:
            Advice(
                "사진과 파일 전송", "원본이 바뀌었거나 전송 결과를 확인하지 못했습니다.",
                "원본과 대상 폴더에 같은 이름의 파일이 있는지 확인하세요.",
                "목록을 새로고침한 뒤 누락된 파일만 다시 보내세요.", .files)
        case .storage:
            Advice(
                "저장 공간", "기기에 파일이나 기록을 저장하지 못했습니다.",
                "받는 기기의 여유 공간을 확인하세요.",
                "저장할 폴더가 열리고 파일을 쓸 수 있는지 확인한 뒤 다시 시도하세요.", .storage)
        case .app:
            Advice(
                "앱 실행", "앱 실행이나 백그라운드 동작이 중단됐습니다.",
                "두 기기에서 Doppel이 실행 중인지 확인하세요.",
                "앱을 다시 연 뒤 연결 상태를 확인하세요.", .general)
        case .unknown:
            Advice(
                "원인 미확인", "이 코드만으로는 문제가 발생한 위치를 확인할 수 없습니다.",
                "현재 연결 상태와 문제가 생긴 화면을 확인하세요.",
                "다시 발생하면 해당 작업의 시각과 코드를 함께 확인하세요.", .help)
        }
    }
}
