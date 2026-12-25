import AndroidRelayCore
import Foundation

enum HelperWords {
    static func device(_ device: HelperDevice) -> String {
        device == .mac ? L10n.render("Mac") : L10n.render("폰")
    }

    static func applyMode(_ mode: HelperApplyChoice) -> String {
        switch mode {
        case .proposeOnly: L10n.render("제안만")
        case .autoApply: L10n.render("자동 적용")
        case .fullAuthority: L10n.render("전권")
        }
    }

    static func effort(_ effort: HelperEffort) -> String {
        switch effort {
        case .low: return L10n.render("낮음")
        case .medium: return L10n.render("보통")
        case .high: return L10n.render("높음")
        case .xhigh: return L10n.render("매우 높음")
        case .max: return L10n.render("최대")
        }
    }

    static func quickTitle(_ purpose: HelperPurpose) -> String {
        switch purpose {
        case .whyNot: return L10n.render("왜 안 돼요?")
        case .tidyLogs: return L10n.render("기록 정리해 줘")
        case .checkSettings: return L10n.render("설정 점검해 줘")
        case .free: return ""
        }
    }

    static func quickDetail(_ purpose: HelperPurpose) -> String {
        switch purpose {
        case .whyNot: return L10n.render("지금 화면과 최근 기록으로 원인을 찾아요")
        case .tidyLogs: return L10n.render("최근 기록을 시간 순서로 묶어 보여 줘요")
        case .checkSettings: return L10n.render("바꾸면 좋은 설정을 찾아요")
        case .free: return ""
        }
    }

    static func quickSymbol(_ purpose: HelperPurpose) -> String {
        switch purpose {
        case .whyNot: return "exclamationmark.bubble"
        case .tidyLogs: return "list.bullet.rectangle"
        case .checkSettings: return "slider.horizontal.3"
        case .free: return "text.bubble"
        }
    }

    static func step(_ step: HelperStep) -> String {
        let done = step.state == .done
        switch step.kind {
        case .collecting:
            return done ? L10n.render("상황을 모았어요") : L10n.render("상황 모으는 중")
        case .readingMore:
            return done ? L10n.render("기록을 더 읽었어요") : L10n.render("기록 더 읽는 중")
        case .waitingRetry:
            if step.state == .failed { return L10n.render("다시 보내지 못했어요") }
            return done ? L10n.render("다시 보냈어요") : L10n.render("잠시 뒤 다시 보낼게요")
        case .repairing:
            if step.state == .failed { return L10n.render("답을 다시 받지 못했어요") }
            return done ? L10n.render("답을 다시 받았어요") : L10n.render("답 다시 받는 중")
        case .readLogs(let device, let range):
            let place = logs(device, range)
            if step.state == .failed { return L10n.render("\(place)을 읽지 못했어요") }
            return done ? L10n.render("\(place)을 읽었어요") : L10n.render("\(place)을 읽는 중")
        case .peerState(let device):
            let place = device == .mac ? L10n.render("Mac 상태") : L10n.render("폰 상태")
            if step.state == .failed { return L10n.render("\(place)를 받지 못했어요") }
            return done ? L10n.render("\(place)를 받았어요") : L10n.render("\(place)를 받는 중")
        case .settings:
            if step.state == .failed { return L10n.render("설정 값을 보지 못했어요") }
            return done ? L10n.render("설정 값을 봤어요") : L10n.render("설정 값을 보는 중")
        case .check(let name):
            if step.state == .failed { return L10n.render("\(name) 확인하지 못했어요") }
            return done ? L10n.render("\(name) 확인했어요") : L10n.render("\(name) 확인하는 중")
        case .writing:
            return done ? L10n.render("답을 정리했어요") : L10n.render("답 정리하는 중")
        case .switching(let route):
            if route == .apiKey { return done ? L10n.render("API 키로 다시 물었어요") : L10n.render("API 키로 다시 묻는 중") }
            return done ? L10n.render("ChatGPT 플랜으로 다시 물었어요") : L10n.render("ChatGPT 플랜으로 다시 묻는 중")
        }
    }

    static func verdict(_ verdict: HelperVerdict) -> String {
        switch verdict {
        case .found: return L10n.render("원인 찾음")
        case .likely: return L10n.render("가능성 높음")
        case .unclear: return L10n.render("아직 모름")
        case .notAProblem: return L10n.render("문제 아님")
        }
    }

    static func verdictSymbol(_ verdict: HelperVerdict) -> String {
        switch verdict {
        case .found: return "checkmark.circle.fill"
        case .likely: return "circle.lefthalf.filled"
        case .unclear: return "questionmark.circle"
        case .notAProblem: return "checkmark.circle"
        }
    }

    static func likelihood(_ value: HelperLikelihood) -> String {
        switch value {
        case .high: return L10n.render("가능성 높음")
        case .medium: return L10n.render("가능성 중간")
        case .low: return L10n.render("가능성 낮음")
        }
    }

    static func systemPage(_ page: HelperSystemPage) -> String {
        switch page {
        case .battery: return L10n.render("배터리 설정 열기")
        case .appPermissions: return L10n.render("앱 권한 열기")
        case .appSettings: return L10n.render("앱 설정 열기")
        }
    }

    static func logRange(_ range: HelperLogRange) -> String {
        switch range {
        case .thirtyMinutes: return L10n.render("최근 30분")
        case .twoHours: return L10n.render("최근 2시간")
        case .today: return L10n.render("오늘")
        }
    }

    static func logs(_ device: HelperDevice, _ range: HelperLogRange) -> String {
        switch (device, range) {
        case (.mac, .thirtyMinutes): return L10n.render("맥 기록 30분")
        case (.mac, .twoHours): return L10n.render("맥 기록 2시간")
        case (.mac, .today): return L10n.render("오늘 맥 기록")
        case (.phone, .thirtyMinutes): return L10n.render("폰 기록 30분")
        case (.phone, .twoHours): return L10n.render("폰 기록 2시간")
        case (.phone, .today): return L10n.render("오늘 폰 기록")
        }
    }

    static func account(_ route: HelperRoute) -> String {
        switch route {
        case .chatgptPlan: return L10n.render("ChatGPT 플랜")
        case .apiKey: return L10n.render("API 키")
        }
    }

    static func accountProblem(_ error: HelperError) -> String {
        switch error {
        case .credentialRequired, .noKey: return L10n.render("키가 없어요")
        case .keyUnavailable: return L10n.render("키를 읽지 못했어요")
        case .unauthorized: return L10n.render("키가 맞지 않아요")
        case .planSignInRequired, .planAuthorizationInvalid: return L10n.render("로그인이 필요해요")
        case .planScopeMissing: return L10n.render("다시 로그인해야 해요")
        case .planNotEligible: return L10n.render("이 플랜으로는 쓸 수 없어요")
        case .planUsageLimit: return L10n.render("사용 한도에 닿았어요")
        default: return L10n.render("지금 쓸 수 없어요")
        }
    }

    static func failure(_ failure: HelperFailure) -> (text: String, action: String?) {
        switch failure {
        case .offline: return (L10n.render("인터넷에 연결되지 않아 보내지 못했어요"), L10n.render("다시 보내기"))
        case .keyRejected: return (L10n.render("키가 맞지 않아요"), L10n.render("키 바꾸기"))
        case .keyUnreadable: return (L10n.render("키를 읽지 못했어요. 다시 넣어 주세요"), L10n.render("API 키 넣기"))
        case .forbidden: return (L10n.render("이 키로는 이 요청을 쓸 수 없어요. 키나 모델을 바꿔 주세요"), L10n.render("키 바꾸기"))
        case .creditExhausted: return (L10n.render("OpenAI 크레딧이 떨어졌어요"), L10n.render("결제 열기"))
        case .providerLimit: return (L10n.render("OpenAI 쪽 지출 한도에 닿았어요"), L10n.render("한도 열기"))
        case .rateLimited(let retryAt):
            if let retryAt {
                return (L10n.render("OpenAI가 요청을 잠시 막았어요. \(time(retryAt))부터 다시 보낼 수 있어요"), L10n.render("다시 보내기"))
            }
            return (L10n.render("OpenAI가 요청을 잠시 막았어요"), L10n.render("다시 보내기"))
        case .providerError: return (L10n.render("OpenAI가 응답하지 않아요"), L10n.render("다시 보내기"))
        case .redirected: return (L10n.render("OpenAI가 다른 주소로 보내서 멈췄어요"), nil)
        case .requestInvalid: return (L10n.render("요청을 만들지 못했어요"), nil)
        case .inputTooLarge: return (L10n.render("보낼 내용이 너무 커서 보내지 않았어요"), L10n.render("보낼 기록 바꾸기"))
        case .priceUnknown: return (L10n.render("가격을 몰라서 보내지 않았어요"), L10n.render("가격 보기"))
        case .modelUnavailable: return (L10n.render("이 모델을 아직 못 써요"), L10n.render("모델 바꾸기"))
        case .unsupportedEffort: return (L10n.render("이 모델은 고른 추론 단계를 받지 않아요"), L10n.render("추론 바꾸기"))
        case .deadline: return (L10n.render("시간이 너무 걸려 멈췄어요"), L10n.render("다시 보내기"))
        case .busy: return (L10n.render("다른 질문에 답하는 중이에요"), nil)
        case .storeProblem: return (L10n.render("사용량 기록을 읽지 못해 보내지 않았어요"), nil)
        case .perQuestionCap(let cap):
            return (L10n.render("질문당 한도(\(money(cap)))로는 이 질문을 보낼 수 없어요"), L10n.render("질문당 한도 바꾸기"))
        case .perQuestionCapReached(let cap, let left):
            return (
                L10n.render("질문당 한도(\(money(cap)))에서 남은 금액(\(money(left)))으로는 다음 요청을 보낼 수 없어 멈췄어요"),
                L10n.render("질문당 한도 바꾸기")
            )
        case .monthRemaining(let left):
            return (L10n.render("이번 달 한도가 \(money(left))만 남아 보내지 않았어요"), L10n.render("한도 바꾸기"))
        case .invalidAnswer: return (L10n.render("답의 형식이 맞지 않아 보여 주지 않았어요"), L10n.render("다시 보내기"))
        case .replyUnreadable: return (L10n.render("OpenAI의 응답을 읽지 못했어요"), L10n.render("다시 보내기"))
        case .appProblem: return (L10n.render("앱에서 문제가 생겨 질문을 마치지 못했어요"), L10n.render("다시 보내기"))
        case .answerTooLarge: return (L10n.render("받은 답이 너무 커서 보여 주지 않았어요"), L10n.render("다시 보내기"))
        case .stopped: return (L10n.render("멈췄어요"), nil)
        case .credentialRequired: return (L10n.render("API 키나 ChatGPT 로그인이 필요해요"), L10n.render("도우미 설정"))
        case .planUsageLimit: return (L10n.render("사용 한도에 닿았어요"), L10n.render("사용량 관리"))
        case .planNotEligible: return (L10n.render("이 ChatGPT 계정은 플랜으로 쓸 수 없어요"), L10n.render("API 키 넣기"))
        case .planSignInRequired: return (L10n.render("ChatGPT에 다시 로그인해 주세요"), L10n.render("ChatGPT로 계속하기"))
        case .planScopeMissing: return (L10n.render("ChatGPT 플랜 쓰기를 허락하지 않았어요"), L10n.render("다시 허락하기"))
        case .planAuthorizationInvalid:
            return (L10n.render("로그인 권한이 맞지 않아요. 다시 로그인해 주세요"), L10n.render("ChatGPT로 계속하기"))
        case .other(let text): return (text, L10n.render("다시 보내기"))
        }
    }

    static var planLimitDetail: String { L10n.render("ChatGPT 설정에서 플랜이나 이 앱의 한도를 확인해요.") }

    static func route(_ route: HelperRoute) -> String {
        route == .chatgptPlan ? L10n.render("ChatGPT 플랜") : L10n.render("API 키")
    }

    static func fallback(_ fallback: HelperFallback) -> String {
        if fallback.to == .apiKey {
            switch fallback.reason {
            case "planUsageLimit": return L10n.render("플랜 한도에 닿아 API 키로 보냈어요")
            case "planNotEligible": return L10n.render("이 계정은 플랜으로 쓸 수 없어 API 키로 보냈어요")
            case "planSignInRequired", "planScopeMissing", "planAuthorizationInvalid":
                return L10n.render("ChatGPT 로그인을 쓸 수 없어 API 키로 보냈어요")
            case "modelUnavailable": return L10n.render("이 모델은 플랜으로 쓸 수 없어 API 키로 보냈어요")
            default: return L10n.render("ChatGPT 플랜을 쓸 수 없어 API 키로 보냈어요")
            }
        }
        switch fallback.reason {
        case "monthlyLimit": return L10n.render("API 키 월 한도에 닿아 ChatGPT 플랜으로 보냈어요")
        case "questionLimit": return L10n.render("질문당 한도를 넘어 ChatGPT 플랜으로 보냈어요")
        case "creditExhausted": return L10n.render("OpenAI 크레딧이 떨어져 ChatGPT 플랜으로 보냈어요")
        case "unauthorized", "rejected": return L10n.render("키가 맞지 않아 ChatGPT 플랜으로 보냈어요")
        case "modelUnavailable", "priceUnknown": return L10n.render("이 모델은 API 키로 쓸 수 없어 ChatGPT 플랜으로 보냈어요")
        default: return L10n.render("API 키를 쓸 수 없어 ChatGPT 플랜으로 보냈어요")
        }
    }

    static func planTitle(_ settings: HelperSettingsState) -> String {
        switch settings.plan.sign {
        case .signedOut: return L10n.render("ChatGPT 플랜 쓰기")
        case .signingIn: return L10n.render("브라우저에서 로그인을 마쳐 주세요")
        case .signedIn:
            return settings.nextRoute == .chatgptPlan ? L10n.render("ChatGPT 플랜 쓰는 중") : L10n.render("ChatGPT 플랜")
        case .signInRequired: return L10n.render("ChatGPT에 다시 로그인해 주세요")
        case .scopeMissing: return L10n.render("ChatGPT 플랜 쓰기를 허락하지 않았어요")
        }
    }

    static func planDetail(_ plan: HelperScreenPlan) -> String {
        switch plan.sign {
        case .signedOut:
            return L10n.render("도우미 질문을 ChatGPT 플랜이나 크레딧에 든 사용량으로 처리해요. API 키 요금과는 따로예요.")
        case .signingIn: return L10n.render("5분 안에 마치지 않으면 그만둬요")
        case .signedIn:
            if plan.notEligible { return L10n.render("이 계정은 플랜으로 쓸 수 없어요") }
            if plan.paused { return L10n.render("사용 한도에 닿아 플랜으로 묻지 않고 있어요") }
            return plan.email ?? L10n.render("로그인했어요")
        case .signInRequired: return plan.email ?? L10n.render("로그인이 풀렸어요")
        case .scopeMissing: return L10n.render("로그인할 때 플랜 쓰기도 허락하면 물어볼 수 있어요")
        }
    }

    static func signInProblem(_ problem: HelperSignInProblem) -> String {
        switch problem {
        case .cancelled: return L10n.render("로그인을 그만뒀어요")
        case .denied: return L10n.render("OpenAI 화면에서 허용하지 않아 로그인하지 못했어요. 다시 로그인해 주세요.")
        case .timedOut: return L10n.render("5분 안에 마치지 않아 그만뒀어요")
        case .failed: return L10n.render("로그인을 마치지 못했어요. 다시 해 주세요")
        case .offline: return L10n.render("인터넷에 연결되지 않아 로그인하지 못했어요")
        }
    }

    static var signOutUnconfirmed: String {
        L10n.render("OpenAI 쪽 연결 해제는 확인하지 못했어요. ChatGPT 설정에서 Doppel 연결을 끊을 수 있어요.")
    }

    static func failureSymbol(_ failure: HelperFailure) -> String {
        switch failure {
        case .offline: return "wifi.slash"
        case .stopped: return "stop.circle"
        case .keyRejected, .keyUnreadable, .forbidden: return "key"
        case .credentialRequired, .planSignInRequired, .planScopeMissing, .planAuthorizationInvalid, .planNotEligible:
            return "person.crop.circle.badge.exclamationmark"
        case .planUsageLimit: return "gauge.with.dots.needle.100percent"
        default: return "exclamationmark.triangle"
        }
    }

    static func keyStatus(_ status: HelperKeyStatus) -> String {
        switch status {
        case .none: return L10n.render("없음")
        case .checking: return L10n.render("확인하는 중")
        case .saved(let suffix, _): return L10n.render("저장됨, 끝 \(suffix)")
        case .rejected: return L10n.render("OpenAI가 받지 않은 키")
        case .unreadable: return L10n.render("키를 읽지 못했어요")
        }
    }

    static func keyNote(_ note: HelperKeyNote) -> String {
        switch note {
        case .offerAsked: return L10n.render("폰에서 받을지 물었어요")
        case .offerNotSent: return L10n.render("폰에 보내지 못했어요. 폰 연결을 확인해 주세요.")
        case .deleteFailed: return L10n.render("키를 지우지 못했어요. 다시 해 주세요.")
        }
    }

    static func applyProblem(_ problem: HelperApplyProblem, device: HelperDevice, action: String = "") -> String {
        switch problem {
        case .notNow: return HelperActionWords.notNow(action)
        case .unavailable where device == .mac: return HelperActionWords.notNow(action)
        case .conflict: return L10n.render("지금 값이 바뀌어서 적용하지 않았어요")
        case .unavailable: return L10n.render("폰과 연결되지 않아 적용하지 못했어요")
        case .wrongPeer: return L10n.render("다른 기기로 연결이 바뀌어서 적용하지 않았어요")
        case .unsupported:
            return device == .mac ? L10n.render("Mac 앱을 업데이트하면 바꿀 수 있어요") : L10n.render("폰 앱을 업데이트하면 바꿀 수 있어요")
        case .cooldown: return L10n.render("30분 안에 같은 설정을 다시 바꾸지 않아요")
        case .userUndone: return L10n.render("되돌린 설정이라 다시 바꾸지 않았어요")
        case .autoSlotsExhausted: return L10n.render("자동으로는 한 답에 세 개까지만 바꿔요")
        case .notFound: return L10n.render("이 제안을 찾지 못했어요")
        case .failed: return L10n.render("적용하지 못했어요")
        case .unknown: return L10n.render("적용됐는지 확인하지 못했어요")
        }
    }

    static func budgetNote(_ mode: HelperBudgetMode) -> String {
        switch mode {
        case .shared: return L10n.render("Mac과 폰이 한도를 같이 써요")
        case .offline: return L10n.render("폰과 사용량을 맞추지 못해 남은 한도의 절반까지만 써요")
        case .peerOutdated: return L10n.render("폰 앱을 업데이트하면 사용량이 합쳐져요. 그때까지는 남은 한도의 절반까지만 써요")
        }
    }

    static func interruption(_ interruption: HelperInterruption) -> String? {
        switch interruption {
        case .outputLimit: return L10n.render("답이 길어 중간에 끊겼어요.")
        case .refused: return L10n.render("모델이 답을 거절했어요.")
        case .webSearchRejected: return nil
        case .cutOff: return L10n.render("답이 끝까지 오지 않았어요.")
        }
    }

    static func effortFallback(_ fallback: HelperEffortFallback) -> String {
        let asked = effort(fallback.asked)
        guard let sent = fallback.sent else { return L10n.render("이 모델은 ‘\(asked)’ 추론 단계를 지원하지 않아 모델 기본값으로 보냈어요.") }
        return L10n.render("이 모델은 ‘\(asked)’ 추론 단계를 지원하지 않아 ‘\(effort(sent))’ 단계로 보냈어요.")
    }

    static func effortSource(_ source: HelperEffortSource) -> String {
        switch source {
        case .page: return ""
        case .guide: return L10n.render("모델이 지원하지 않는 단계를 고르면 모델 기본값으로 보내고 알려 드려요.")
        case .none: return L10n.render("문서에 이 모델의 추론 단계가 없어 모델 기본값으로 물어요.")
        }
    }

    static func unofferedReason(_ model: HelperUnofferedModel) -> String {
        switch model.reason {
        case .notOpenForKey: return L10n.render("이 키에는 아직 열리지 않았어요")
        case .priceUnknown: return L10n.render("가격을 몰라 키로는 물을 수 없어요")
        case .docsUnreadable:
            guard !model.unknownLimits.isEmpty else { return L10n.render("OpenAI 문서를 읽지 못했어요") }
            let names = model.unknownLimits.map { limit in
                switch limit {
                case .context: return L10n.render("문맥 길이")
                case .maxInput: return L10n.render("최대 입력")
                case .maxOutput: return L10n.render("최대 출력")
                }
            }.joined(separator: ", ")
            return L10n.render("문서에서 한도(\(names))를 읽지 못했어요")
        }
    }

    static func priceLines(_ change: HelperPriceChange) -> String {
        if change.lines.isEmpty { return L10n.render("긴 입력 요금") }
        return change.lines.map { line in
            let old = money(line.old)
            let new = money(line.new)
            switch line.kind {
            case .input: return L10n.render("입력 \(old) → \(new)")
            case .cachedInput: return L10n.render("캐시 입력 \(old) → \(new)")
            case .output: return L10n.render("출력 \(old) → \(new)")
            }
        }.joined(separator: ", ")
    }

    static func shutdown(_ date: Date, successor: String?) -> String {
        let day = date.formatted(Date.FormatStyle().month(.abbreviated).day().locale(L10n.language.locale))
        guard let successor else { return L10n.render("\(day)에 종료돼요") }
        return L10n.render("\(day)에 종료돼요. 다음 모델: \(successor)")
    }

    static func pending(_ amount: Decimal) -> String { L10n.render("미확정 금액 \(money(amount))") }

    static func monthReset(_ date: Date) -> String { L10n.render("한도는 \(dayAndTime(date))에 새로 시작해요") }

    static func monthLeft(_ amount: Decimal) -> String { L10n.render("이번 달 한도가 \(money(amount)) 남았어요") }

    static func journalSource(_ row: HelperJournalRow, now: Date = Date()) -> String {
        let device = row.device == .mac ? L10n.render("맥") : L10n.render("폰")
        let origin = row.origin == .asked ? L10n.render("내가 적용") : L10n.render("도우미가 자동으로")
        return [device, origin, relativeWhen(row.at, now: now)].joined(separator: ", ")
    }

    static func relativeWhen(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return L10n.render("오늘 \(time(date))") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.render("어제 \(time(date))")
        }
        return dayAndTime(date, now: now)
    }

    static func price(input: Decimal, output: Decimal) -> String {
        L10n.render("100만 토큰에 입력 \(money(input)), 출력 \(money(output))")
    }

    static func badge(_ badge: HelperModelOption.Badge) -> String {
        badge == .recommended ? L10n.render("기본") : L10n.render("새 모델")
    }

    static func masked(_ counts: [HelperMaskedCount]) -> String? {
        let items = counts.filter { $0.count > 0 }.map { L10n.render("\($0.kind) \($0.count)개") }
        guard !items.isEmpty else { return nil }
        return L10n.render("가린 것: \(items.joined(separator: ", "))")
    }

    static func money(_ value: Decimal) -> String {
        let number = NSDecimalNumber(decimal: value).doubleValue
        if number > 0 && number < 0.001 { return L10n.render("\("$0.001") 미만") }
        let digits = number > 0 && number < 0.01 ? 3 : number.rounded() == number && number >= 1 ? 0 : 2
        return "$" + String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), number)
    }

    static func approxMoney(_ value: Decimal) -> String {
        value > 0 && value < Decimal(string: "0.001")! ? money(value) : L10n.render("약 \(money(value))")
    }

    static func tokens(_ count: Int) -> String {
        L10n.render("약 \(count.formatted(.number.locale(L10n.language.locale)))토큰")
    }

    static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(L10n.language.locale))
    }

    static func dayAndTime(_ date: Date, now: Date = Date()) -> String {
        let style = Date.FormatStyle().month(.abbreviated).day().hour().minute().locale(L10n.language.locale)
        return date.formatted(Calendar.current.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }

    static func when(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? time(date) : dayAndTime(date, now: now)
    }

    static func answerFooter(_ answer: HelperAnswer) -> String {
        let cost =
            answer.route == .chatgptPlan
            ? route(.chatgptPlan)
            : answer.costSettled ? money(answer.cost) : approxMoney(answer.cost)
        return [answer.modelName, answer.effort.map(effort), cost].compactMap { $0 }.joined(separator: ", ")
    }

    static func chosenModel(_ name: String, effort: HelperEffort, offered: [HelperEffortOption]) -> String {
        offered.isEmpty ? name : "\(name), \(Self.effort(effort))"
    }

    static func month(_ date: Date) -> String {
        var style = Date.FormatStyle().month(.wide).locale(L10n.language.locale)
        style.timeZone = .gmt
        return date.formatted(style)
    }
}
