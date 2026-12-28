import AndroidRelayCore
import Foundation

extension DiagnosticTopic {
    static func protocolError(_ error: V2ErrorCode) -> Self {
        switch error {
        case .invalid, .size, .corrupt: .format
        case .unsupported_version, .capability_required, .update_phone, .downgrade_refused, .unsupported_operation,
            .unsupported:
            .update
        case .authentication, .replay, .handshake_required, .rekey_required, .identity: .auth
        case .handshake_timeout: .timeout
        case .expired: .expiry
        case .cursor_expired: .stale
        case .source_changed, .not_found, .name_taken: .file
        case .busy: .busy
        case .space, .storage, .clipboard_storage_failed: .storage
        case .permission: .permission
        case .stale_call, .emergency_unsupported, .call_in_progress, .invalid_number: .calls
        case .group_reply_unsupported, .sim: .messages
        case .stale_action: .notifications
        case .clipboard_write_unverified: .clipboard
        case .folder_permission_lost, .folder_missing, .folder_provider_error: .folder
        case .shell_bootstrap_required: .usb
        case .unavailable: .phone
        case .cancelled: .unknown
        }
    }

    static func lookup(_ code: Int64, category: V2DiagnosticCategory? = nil) -> Self {
        if category == .bluetooth { return .bluetooth }
        let detail = code % 100
        switch code {
        case -1 where category == .bridge: return .update
        case 9_740_005, 9_740_016: return .permission
        case 9_740_001...9_740_021, 9_740_101...9_740_103, 961_000_001...961_000_006: return .notifications
        case 9_100_901...9_100_905: return .file
        case 9_100_100...9_100_899, 9_101_000...9_101_099:
            switch detail {
            case 1, 2, 11...14, 21, 48, 70: return .format
            case 3, 5...7, 32, 49, 75, 76, 77, 79: return .auth
            case 8, 44, 80: return .expiry
            case 9, 43, 84: return .busy
            case 33, 50, 71...74, 92, 98, 99: return .update
            case 10, 34, 82: return .stale
            case 23...25, 36: return .command
            case 39: return .clipboard
            case 37, 47, 53, 58, 78: return .timeout
            case 41, 42, 89: return .permission
            case 51, 52, 54...57, 83, 86, 87: return .file
            case 85: return .storage
            case 90: return .calls
            case 91: return .messages
            case 94...96: return .folder
            case 97: return .usb
            default: break
            }
            switch code / 100 % 100 {
            case 5: return .usb
            case 7, 8: return .update
            case 10: return .screen
            default: if category == nil { return .link }
            }
        case 9_750_001: return .notifications
        case 9_750_002: return .storage
        case 9_750_003: return .screen
        case 9_201_000...9_206_999, 930_000_000...931_036_099: return .format
        case 9_400_000...9_417_125:
            let kind = (code - 9_400_000) / 1_000
            guard code % 1_000 <= 125, detail <= 25 else { return .unknown }
            switch kind {
            case 3: return .clipboard
            case 4, 5, 8, 14...16: return .messages
            case 6: return .notifications
            case 7, 17: return .calls
            case 9, 10: return .app
            case 11, 12: return .file
            default:
                switch detail {
                case 7, 15, 16, 21...25: return .timeout
                case 11: return .expiry
                case 17...20: return .stale
                case 1...6, 9, 10, 12...14: return .busy
                default: return .link
                }
            }
        case 9_600_101...9_600_971, 9_710_101...9_711_142:
            switch detail {
            case 2, 3, 26: return .update
            case 21: return .permission
            case 23: return .busy
            case 51...71: return .cover
            default: break
            }
            if code / 100 == 96_009 { return .cover }
            switch code / 100 {
            case 97_105: return .capture
            case 97_106: return .audio
            case 97_107, 97_109...97_111: return .control
            default: return .screen
            }
        case 9_700_100...9_701_516: return .local
        case 9_720_001...9_720_018, 9_730_000...9_730_073, 9_731_000...9_731_073: return .cover
        case 940_000_010, 940_000_021: return .auth
        case 940_000_001, 940_000_004, 940_000_015, 940_000_018, 940_000_020, 940_000_028: return .timeout
        case 940_000_007: return .busy
        case 940_000_009, 940_000_017, 940_000_022: return .format
        case 940_000_027: return .calls
        case 940_000_000...940_000_028: return .link
        case 950_000_000...950_000_094: return code % 10 == 2 ? .permission : .screen
        case 953_000_001...953_000_010: return .local
        case 953_000_011...953_000_014: return .ended
        case 954_000_001...954_000_003: return .capture
        case 954_000_004...954_000_006: return .audio
        case 954_000_007...954_000_009, 954_000_011: return .control
        case 954_000_010, 954_000_012, 954_000_013: return .screen
        case 955_000_001...955_000_007: return .update
        case 955_000_020...955_000_029: return .clipboard
        case 955_000_010...955_000_079, 956_000_101...956_000_108: return .usb
        case 957_000_001...957_000_004: return .clipboard
        case 962_000_001...962_000_007: return .phone
        case 970_000_001...970_001_210: return .messages
        default: break
        }
        switch category {
        case .authentication, .replay: return .auth
        case .format: return .format
        case .clock: return .clock
        case .bridge: return .phone
        case .bluetooth: return .bluetooth
        case .storage: return .storage
        case .permission: return .permission
        case .timeout: return .timeout
        case .lifecycle: return .app
        case .transport: return .link
        case nil: return .unknown
        }
    }

    static func signal(_ code: Int64) -> LocalizedContent? {
        switch code {
        case 9_740_001: "알림 판독 실패"
        case 9_740_002: "스팸 확인 실패"
        case 9_740_003: "나를 찾는지 확인 실패"
        case 9_740_004: "미리 알림이 필요한지 확인 실패"
        case 9_740_005: "미리 알림 접근 권한 없음"
        case 9_740_006: "미리 알림 추가 실패"
        case 9_740_007: "미리 알림 시각 변경 실패"
        case 9_740_008: "미리 알림 완료 상태 변경 실패"
        case 9_740_009: "미리 알림 삭제 실패"
        case 9_740_010: "Dopp 기록 저장 실패"
        case 9_740_011: "폰으로 Dopp 목록 전송 실패"
        case 9_740_012: "Dopp 기록 열기 실패"
        case 9_740_013: "알림 요약 실패"
        case 9_740_014: "Mac에서 Dopp 알림 표시 실패"
        case 9_740_015: "폰에서 모은 알림 지우기 실패"
        case 9_740_016: "캘린더 접근 권한 없음"
        case 9_740_017: "캘린더에 일정 추가 실패"
        case 9_740_018: "날짜 확인 준비 실패"
        case 9_740_019: "Dopp을 사용할 폰이 연결되지 않음"
        case 9_740_020: "Mac의 알림 판독 모델을 사용할 수 없음"
        case 9_740_021: "폰이 앱 종류를 보내지 않음"
        case 9_740_101: "폰에서 받은 앱 종류 수"
        case 9_740_102: "Mac에 적용한 앱 종류 수"
        case 9_740_103: "밀려서 읽지 않은 알림 수"
        case 961_000_001: "폰에서 Dopp 목록 저장 실패"
        case 961_000_002: "폰에서 미리 알림 예약 실패"
        case 961_000_003: "폰에서 Dopp 목록 열기 실패"
        case 961_000_004: "폰에서 Dopp 알림 표시 실패"
        case 961_000_005: "폰에서 Dopp 변경을 적용할 수 없음"
        case 961_000_006: "폰에서 미리 알림 예약 취소 실패"
        case 962_000_001: "Dopp 사용 기록을 맞추다 Mac 응답 시간 초과"
        case 962_000_002: "Dopp 사용 기록을 맞추는 동안 Mac이 바뀜"
        case 962_000_003: "Dopp 사용 기록의 형식 오류"
        case 962_000_004: "Dopp 사용 기록이 한 번에 보낼 크기를 초과함"
        case 962_000_005: "Dopp 사용 기록 저장 실패"
        case 962_000_006: "폰과 Mac의 Dopp 사용 기록이 서로 다름"
        case 962_000_007: "Dopp 사용 기록을 맞추지 못함"
        case 9_100_536: "ADB 명령 시간 초과"
        case 9_100_500: "USB 재연결 중 세부 원인이 기록되지 않음"
        case 9_100_634: "요청에 사용한 기기 정보가 오래됨"
        case 9_100_608: "요청 기한이 지남"
        case 9_100_636: "Mac 명령 실행 시간 초과"
        case 940_000_000: "폰에서 연결 문제의 세부 원인을 확인하지 못함"
        case 940_000_001: "상대 기기 응답 시간 초과"
        case 940_000_002: "데이터 연결이 닫힘"
        case 940_000_003: "데이터 연결 오류"
        case 940_000_004: "데이터 연결 시간 초과"
        case 940_000_005: "연결 세션 종료"
        case 940_000_006: "연결을 관리하는 기기 변경"
        case 940_000_007: "다른 세션에서 처리 중"
        case 940_000_008: "세션을 사용할 수 없음"
        case 940_000_009: "전송 형식 오류"
        case 940_000_010: "기기 인증 실패"
        case 940_000_011: "암호화된 데이터 전송 실패"
        case 940_000_012: "응답 전송 실패"
        case 940_000_013: "대용량 전송 경로 끊김"
        case 940_000_014: "상대 기기 사용 불가"
        case 940_000_015: "데이터 전송 시간 초과"
        case 940_000_016: "보낼 데이터가 대기 용량을 초과함"
        case 940_000_017: "데이터 크기 초과"
        case 940_000_018: "중계 연결 대기 시간 초과"
        case 940_000_019: "중계 연결 유지 신호 전송 실패"
        case 940_000_020: "첫 연결 응답 시간 초과"
        case 940_000_021: "연결 키 갱신 필요"
        case 940_000_022: "상대 기기에서 잘못된 이벤트를 받음"
        case 940_000_023: "네트워크 오류"
        case 940_000_024: "중계 경로를 찾지 못함"
        case 940_000_025: "폰의 연결 처리 중 오류"
        case 940_000_026: "받을 데이터가 대기 용량을 초과함"
        case 940_000_027: "통화 이벤트 대기 용량 초과"
        case 940_000_028: "첫 연결 요청에 응답이 없음"
        case 953_000_001: "미디어 전송 공간을 기다리다 시간 초과"
        case 953_000_002: "직접 연결로 데이터 전송 시간 초과"
        case 953_000_003: "직접 연결 통신 지점 오류"
        case 953_000_004: "직접 연결에 새 데이터를 받을 여유가 없음"
        case 953_000_005: "받던 데이터의 나머지 부분이 도착하지 않음"
        case 953_000_006: "직접 연결 시작 응답 시간 초과"
        case 953_000_007: "직접 연결에서 데이터를 주고받지 못함"
        case 953_000_008: "직접 연결로 보내기 시간 초과"
        case 953_000_009: "직접 연결 전송 대기 용량 초과"
        case 953_000_010: "직접 연결로 보낼 데이터를 준비하지 못함"
        case 953_000_011: "상대 기기에서 연결 종료"
        case 953_000_012: "연결을 관리하는 쪽에서 세션 종료"
        case 953_000_013: "폰에서 연결 처리 중지"
        case 953_000_014: "폰에서 새 연결 수신 종료"
        case 954_000_001: "화면 영상 수신 종료"
        case 954_000_002: "화면 영상 읽기 실패"
        case 954_000_003: "화면 영상 전송이 거부됨"
        case 954_000_004: "화면 소리 수신 종료"
        case 954_000_005: "화면 소리 읽기 실패"
        case 954_000_006: "화면 소리 전송이 거부됨"
        case 954_000_007: "폰 조작 연결 종료"
        case 954_000_008: "폰 조작 응답 읽기 실패"
        case 954_000_009: "폰 조작 데이터 전송이 거부됨"
        case 954_000_010: "화면 준비 시간 초과"
        case 954_000_011: "폰 조작 명령 전송 시간 초과"
        case 954_000_012: "화면 중계 출력 종료"
        case 954_000_013: "화면 중계 출력 오류"
        case 957_000_001: "폰의 클립보드에 쓰지 못함"
        case 957_000_002: "폰에서 클립보드 확인 불가"
        case 957_000_003: "폰에서 확인한 복사 내용이 다름"
        case 957_000_004: "클립보드 오류 당시 폰이 잠겨 있었음"
        case 9_750_001: "Mac 알림 표시 실패"
        case 9_750_002: "임시 파일을 지우지 못함"
        case 9_750_003: "화면 연결이 오래 끊겨 종료됨"
        case 9_100_222: "중계 서버와의 연결이 닫힘"
        case 9_100_100...9_100_899, 9_101_000...9_101_099: connectionDetail(code % 100)
        default: nil
        }
    }

    private static func connectionDetail(_ detail: Int64) -> LocalizedContent? {
        switch detail {
        case 8, 44, 80: "요청 기한이 지남"
        case 9, 43, 84: "다른 요청을 처리하는 중이었음"
        case 10: "그 사이 폰의 상태가 바뀌어 적용하지 않음"
        case 22, 35, 38: "폰과 연결되어 있지 않음"
        case 23: "ADB 명령 실패"
        case 24: "ADB 명령을 시작하지 못함"
        case 25: "ADB 명령의 응답이 너무 큼"
        case 26: "작업 중 다른 기기로 바뀜"
        case 27: "기기의 등록 정보를 찾지 못함"
        case 28: "Mac의 네트워크 오류"
        case 34: "요청에 사용한 기기 정보가 오래됨"
        case 36: "ADB 명령 시간 초과"
        case 37, 47, 53, 58, 78: "응답 시간 초과"
        case 39: "폰 클립보드에 적용됐는지 확인하지 못함"
        case 40: "폰이 요청을 처리하지 못함"
        case 41, 89: "폰의 권한이 꺼져 있음"
        case 42: "꺼진 기능을 요청함"
        case 45, 87: "요청한 항목이 폰에 없음"
        case 46, 93: "폰에서 처리할 수 없는 상태였음"
        case 50, 92: "폰에서 지원하지 않는 기능"
        default: nil
        }
    }

    static func code(in value: String) -> Int64? {
        Int64(value.trimmingCharacters(in: .whitespacesAndNewlines).filter { $0 != "_" && $0 != "," })
    }

    static func search(_ input: String, codes: [Int64] = []) -> [Self] {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return allCases }
        if let code = code(in: value) { return [lookup(code)] }
        if let error = V2ErrorCode(rawValue: value.lowercased()) { return [protocolError(error)] }
        let named = codes.filter { signal($0).map { L10n.render($0).localizedCaseInsensitiveContains(value) } == true }
            .map { lookup($0) }
        return allCases.filter {
            let a = $0.advice
            return named.contains($0)
                || [$0.rawValue, a.title, a.detail, a.first, a.next, a.reference, a.korean]
                    .contains { $0.localizedCaseInsensitiveContains(value) }
        }
    }

    static func reference(for question: String) -> String {
        var matches: [Self] = []
        var reasons: [String] = []
        let words = question.replacingOccurrences(of: "(?<=[0-9]),(?=[0-9]{3})", with: "", options: .regularExpression)
        for piece in words.split(whereSeparator: { !$0.isASCII || (!$0.isLetter && !$0.isNumber && $0 != "_") }) {
            let topic: Self
            if let error = V2ErrorCode(rawValue: piece.lowercased()) {
                topic = protocolError(error)
            } else if piece.count >= 7, let code = code(in: String(piece)) {
                topic = lookup(code)
                if reasons.count < 3, let signal = signal(code) {
                    let detail = String(code) + " " + L10n.render(signal, language: .english)
                    if !reasons.contains(detail) { reasons.append(detail) }
                }
            } else {
                continue
            }
            if topic != .unknown && !matches.contains(topic) { matches.append(topic) }
            if matches.count == 3 { break }
        }
        if matches.isEmpty, question.contains("‘") {
            matches = allCases.filter { question.contains("‘\($0.advice.title)’") }
        }
        if matches.isEmpty {
            if question.localizedCaseInsensitiveContains("Tailscale") || question.contains("테일스케일")
                || question.localizedCaseInsensitiveContains("Cloudflare")
            {
                matches = [.internet]
            } else if question.localizedCaseInsensitiveContains("USB") {
                matches = [.usb]
            }
        }
        return (reasons + matches.prefix(3).map(\.advice.reference)).joined(separator: "\n")
    }
}
