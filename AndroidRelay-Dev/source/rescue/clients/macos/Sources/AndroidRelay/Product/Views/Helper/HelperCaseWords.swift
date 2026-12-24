import AndroidRelayCore

enum HelperCaseWords {
    static func title(_ id: String) -> String? {
        switch id {
        case "android-restricted-settings": L10n.render("Android의 ‘제한된 설정’이 접근성과 알림 접근 허용을 막을 수 있어요")
        case "cover-needs-android-14": L10n.render("화면 가리기는 Android 14 이상에서 쓸 수 있어요")
        case "cover-could-not-confirm": L10n.render("연결이 불안정하면 폰 화면을 가렸는지 확인하지 못할 수 있어요")
        case "install-unknown-apps": L10n.render("폰에서 앱 설치를 허용해야 Doppel을 업데이트할 수 있어요")
        case "wireless-debugging-needs-wifi": L10n.render("Wi-Fi가 끊기거나 바뀌면 무선 디버깅이 꺼질 수 있어요")
        case "clipboard-detection-after-debugging-off": L10n.render("디버깅을 끄면 폰에서 복사한 글이 Mac으로 자동으로 오지 않을 수 있어요")
        case "mac-local-network-privacy": L10n.render("Mac에서 로컬 네트워크 접근을 막으면 같은 Wi-Fi에서도 바로 연결되지 않을 수 있어요")
        case "mdns-or-client-isolation": L10n.render("기기끼리 통신을 막는 Wi-Fi에서는 폰을 찾지 못할 수 있어요")
        case "mobile-data-relay-latency": L10n.render("폰이 모바일 데이터를 쓰면 조작이 늦고 화면이 가끔 멈출 수 있어요")
        case "network-change-screen-restart": L10n.render("폰이 다른 네트워크로 옮기면 폰 화면이 다시 시작돼요")
        case "battery-optimization": L10n.render("폰의 절전 설정이 연결을 끊거나 알림을 늦출 수 있어요")
        case "samsung-auto-blocker": L10n.render("삼성 ‘보안 위험 자동 차단’이 앱 설치와 업데이트를 막을 수 있어요")
        case "off-timer-blocks-connection": L10n.render("폰에서 Doppel을 꺼 두면 다시 켤 때까지 연결되지 않아요")
        case "auto-reconnect-fixed-in-automatic-mode": L10n.render("연결 방식이 자동이면 자동 다시 연결은 늘 켜져 있어요")
        case "controls-after-mac-update": L10n.render("Mac 앱을 업데이트한 뒤에는 다시 연결해야 새 조작이 폰에 보여요")
        case "bank-app-debugging-off": L10n.render("은행 앱 때문에 디버깅을 끄면 화면 조작과 자동 클립보드가 멈춰요")
        case "android-clipboard-background": L10n.render("Android 10부터는 디버깅 없이 폰의 클립보드를 자동으로 읽을 수 없어요")
        case "mac-call-audio-sco": L10n.render("일부 Mac에서는 통화 소리를 Mac으로 들을 수 없어요")
        case "mediaprojection-consent-per-session": L10n.render("화면 공유는 시작할 때마다 폰에서 허용해야 해요")
        case "mediaprojection-service-and-stop": L10n.render("폰을 잠그면 화면 공유가 끝날 수 있어요")
        case "screen-capture-protected-content": L10n.render("비밀번호 입력처럼 보호된 화면은 Mac에서 비어 보일 수 있어요")
        case "accessibility-overlay-service-connection": L10n.render("폰에서 접근성을 허용해야 화면 가리기를 쓸 수 있어요")
        case "notification-listener-user-access": L10n.render("폰에서 알림 접근을 허용해야 다른 앱의 알림이 Mac에 와요")
        case "notification-otp-redaction-android-15": L10n.render("Android 15부터는 알림의 인증번호가 가려질 수 있어요")
        case "dopp-cannot-read-hidden-previews": L10n.render("알림 미리보기를 숨기면 Dopp이 그 알림을 읽지 못해요")
        case "dopp-phone-reminders-do-not-ring": L10n.render("폰 알림이 꺼져 있으면 Dopp 미리 알림이 폰에서 울리지 않아요")
        case "dopp-own-notifications-on-the-mac": L10n.render("Dopp이 보내는 알림은 폰 알림과 따로 설정해요")
        case "relay-host-python-pin": L10n.render("Mac의 릴레이 파일이 바뀌면 다시 설치해야 해요")
        case "message-journal-recovered": L10n.render("문자 전송 기록을 읽지 못하면 따로 보관하고 새로 시작해요")
        default: nil
        }
    }
}
