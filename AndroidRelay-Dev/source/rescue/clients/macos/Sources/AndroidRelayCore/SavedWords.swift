public enum SavedWords {
    public static let known: [String: Set<String>] = [
        "기존 휴대폰": ["기존 휴대폰", "기존 폰", "Existing Phone"],
        "알림 지움": ["알림 지움", "Notification Cleared"],
        "지우기 요청됨": ["지우기 요청됨", "Clear Requested"],
        "연결 준비 중": ["연결 준비 중", "Preparing Connection"],
        "첫 화면 기다리는 중": ["첫 화면 기다리는 중", "Waiting for First Frame"],
        "복구 대기": ["복구 대기", "다시 연결 대기 중", "Waiting to Reconnect"],
        "연결 끊김, 복구 대기": ["연결 끊김, 복구 대기", "연결 끊김, 다시 연결 대기 중", "Disconnected, waiting to reconnect"],
        "영상 수신 중": ["영상 수신 중", "Receiving Video"],
    ]

    public static func has(_ text: String, for keys: String...) -> Bool {
        keys.contains { known[$0]?.contains(text) == true }
    }
}
