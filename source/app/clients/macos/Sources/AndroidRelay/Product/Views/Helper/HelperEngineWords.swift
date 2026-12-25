import AndroidRelayCore
import Foundation

extension HelperWords {
    static func previewSection(_ key: String) -> String {
        switch key {
        case "invocation": return L10n.render("지금 화면")
        case "header": return L10n.render("앱과 기기")
        case "state": return L10n.render("연결 상태")
        case "settings": return L10n.render("설정")
        case "recentActions": return L10n.render("최근에 누른 것")
        case "recentChanges": return L10n.render("도우미가 바꾼 것")
        case "events": return L10n.render("기록")
        case "aggregate": return L10n.render("기록 요약")
        case "coverage": return L10n.render("기록 범위")
        case "guard": return L10n.render("화면 가리기 기록")
        case "peer": return L10n.render("폰 상태")
        case "peerEvents": return L10n.render("폰 기록")
        case "question": return L10n.render("질문")
        case "attachments": return L10n.render("함께 보내는 사진과 파일")
        case "turns": return L10n.render("앞선 대화")
        default: return key
        }
    }

    static func maskKind(_ kind: String) -> String {
        switch kind {
        case "전화": return L10n.render("전화번호")
        case "이메일": return L10n.render("이메일")
        case "공인IP", "IP": return L10n.render("IP 주소")
        case "BT": return L10n.render("블루투스 주소")
        case "~/", "경로": return L10n.render("폴더 경로")
        case "앱": return L10n.render("앱 이름")
        case "기기": return L10n.render("기기 ID")
        case "폰": return L10n.render("폰 이름")
        case "Wi-Fi": return L10n.render("Wi-Fi 이름")
        case "창": return L10n.render("창 이름")
        case "비밀값 지움": return L10n.render("비밀값")
        default: return kind
        }
    }

    static func usagePurpose(_ purpose: String?) -> String {
        switch purpose {
        case "digest": return L10n.render("기록 요약")
        case "settings": return L10n.render("설정 점검")
        case "followup": return L10n.render("이어 묻기")
        default: return L10n.render("원인 찾기")
        }
    }

    static func checkName(_ id: String?) -> String {
        switch id {
        case "adb_state": return L10n.render("ADB 상태")
        case "bonjour": return L10n.render("같은 Wi-Fi의 폰")
        case "relay_reachability": return L10n.render("중계 서버 연결")
        case "phone_status": return L10n.render("폰 상태")
        case "shell_readiness": return L10n.render("폰 셸 준비")
        case "debugging_state": return L10n.render("디버깅 상태")
        case "relay_state": return L10n.render("중계 상태")
        case "mac_controls": return L10n.render("Mac 제어 연결")
        default: return L10n.render("기기 상태")
        }
    }

    static func originChip(_ origin: HelperOrigin) -> String {
        switch origin {
        case .mainWindow, .problem: return L10n.render("지금 화면: 기본 창")
        case .settings: return L10n.render("지금 화면: 설정")
        case .menuBar: return L10n.render("지금 화면: 메뉴 막대")
        case .mirror: return L10n.render("지금 화면: 폰 화면")
        case .shortcut: return L10n.render("지금 화면: 단축키로 열기")
        }
    }

    static func journalNote(_ row: HelperJSON) -> String? {
        if row["undoneBy"] != .null {
            return row["rollback"]["state"].string == "undone" ? L10n.render("연결이 끊겨서 되돌림") : L10n.render("되돌림")
        }
        if ["applied", "reverted"].contains(row["state"].string) {
            switch row["mode"].string {
            case "autoUndo": return L10n.render("연결이 끊겨서 되돌림")
            case "undo": return L10n.render("되돌림")
            default: break
            }
        }
        switch row["state"].string {
        case "conflict": return L10n.render("값이 바뀌어 적용하지 않음")
        case "failed": return L10n.render("적용하지 못함")
        case "unknown": return L10n.render("적용됐는지 확인하지 못함")
        case "noOp": return row["completion"].string == "partial" ? L10n.render("적용하지 못함") : L10n.render("이미 그 값이었음")
        case "accepted", "prepared", "applying": return L10n.render("적용하는 중")
        default: break
        }
        return row["before"] == .null ? L10n.render("되돌릴 것 없음") : nil
    }

    static func toward(_ value: String) -> String {
        batchim(value, exceptRieul: true) ? L10n.render("\(value)으로") : L10n.render("\(value)로")
    }

    static func object(_ name: String) -> String {
        batchim(name, exceptRieul: false) ? L10n.render("\(name)을") : L10n.render("\(name)를")
    }

    private static func batchim(_ text: String, exceptRieul: Bool) -> Bool {
        let scalars = text.unicodeScalars.reversed().drop { [")", "]", " "].contains(Character($0)) }
        guard let last = scalars.first else { return false }
        let code = Int(last.value)
        guard (0xAC00...0xD7A3).contains(code) else { return false }
        let final = (code - 0xAC00) % 28
        return final != 0 && !(exceptRieul && final == 8)
    }
}
