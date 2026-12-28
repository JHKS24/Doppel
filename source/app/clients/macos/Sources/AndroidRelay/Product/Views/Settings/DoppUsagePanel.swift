import AndroidRelayCore
import SwiftUI

struct DoppUsagePanel: View {
    let account: AIConnection
    let accounts: AIConnections
    @ObservedObject private var billing: DoppBilling
    @Environment(\.dismiss) private var dismiss
    @State private var limit: String
    @State private var balance: String?
    @State private var issue: String?

    init(account: AIConnection, accounts: AIConnections) {
        self.account = account
        self.accounts = accounts
        billing = accounts.billing
        _limit = State(initialValue: accounts.billing.limit(account.id).map { String(describing: $0) } ?? "")
    }

    private func dollars(_ n: Double) -> String {
        n.formatted(.currency(code: "USD").precision(.fractionLength(2...4)).locale(L10n.language.locale))
    }

    private var amount: Decimal? {
        let value = limit.trimmingCharacters(in: .whitespacesAndNewlines)
        return Double(value)?.isFinite == true ? Decimal(string: value) : nil
    }
    private var valid: Bool { limit.isEmpty || amount.map { $0 > 0 } == true }

    var body: some View {
        let month = billing.month(account.id)
        VStack(spacing: 0) {
            HStack {
                Text(L10n.render("\(account.title) 사용량")).font(.title3.bold())
                Spacer()
                Text(Date(), format: .dateTime.year().month(.wide)).foregroundStyle(.secondary)
            }.padding(RelayMetrics.Spacing.xxl)
            Divider()
            Form {
                Section {
                    HStack {
                        Text(
                            month.missing > 0
                                ? L10n.render("계산 가능한 금액")
                                : month.estimated ? L10n.render("이번 달 예상 요금") : L10n.render("이번 달 요금")
                        ).fontWeight(.semibold)
                        Spacer()
                        Text(
                            month.missing > 0 && month.missing == month.requests
                                ? L10n.render("단가 미확인") : dollars(NSDecimalNumber(decimal: month.cost).doubleValue)
                        )
                        .font(.title2.monospacedDigit())
                    }
                    if let amount, valid {
                        ProgressView(value: NSDecimalNumber(decimal: min(1, month.cost / amount)).doubleValue).tint(
                            .accentColor)
                    }
                    LabeledContent(L10n.render("이 연결의 월 한도 (USD)")) {
                        TextField("", text: $limit, prompt: Text(L10n.render("한도 없음")))
                            .labelsHidden().accessibilityLabel(L10n.render("이 연결의 월 한도 (USD)"))
                            .multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder).frame(width: 118)
                    }
                    if !valid { Text(L10n.render("0보다 큰 금액을 입력하거나 비워 두세요.")).foregroundStyle(RelayStatusColor.warning) }
                    if account.provider == .openRouter {
                        LabeledContent(L10n.render("OpenRouter 키 잔여 한도"), value: balance ?? L10n.render("확인 중"))
                    }
                } footer: {
                    Text(L10n.render("확인된 비용이 한도에 도달하면 다음 요청부터 멈춥니다. 이미 보낸 요청으로 한도를 넘을 수 있어요."))
                }
                Section {
                    DoppTokenRows(month: month)
                    if month.missing > 0 {
                        Text(L10n.render("단가를 확인할 수 없는 요청 \(month.missing)건은 한도 계산에서 빠졌어요."))
                            .foregroundStyle(RelayStatusColor.warning)
                    }
                } footer: {
                    Text(L10n.render("적중률은 서비스가 캐시 사용량을 알려 준 요청의 입력 토큰으로 계산합니다. 캐시 쓰기에도 비용이 들 수 있습니다."))
                    Text(L10n.render("이 Mac의 Dopp에서 사용한 양입니다. 실제 청구 금액은 서비스에서 확인해 주세요."))
                }
            }.formStyle(.grouped)
            if let issue {
                Text(issue).font(.callout).foregroundStyle(.secondary).padding(.bottom, RelayMetrics.Spacing.m)
            }
            Divider()
            HStack {
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.relayCancelAction()
                Button(L10n.render("저장")) {
                    billing.setLimit(amount, for: account.id)
                    dismiss()
                }
                .relayDefaultAction().disabled(!valid)
            }.padding(RelayMetrics.Spacing.xl)
        }.frame(width: 500, height: 556)
            .staysWhenChanged(limit)
            .task(id: account.id) {
                guard account.provider == .openRouter else { return }
                do { balance = try await accounts.remaining(account).map(dollars) ?? L10n.render("한도 없음") } catch {
                    balance = L10n.render("확인 불가")
                    issue = AIConnections.message(for: error)
                }
            }
    }
}

private struct DoppTokenRows: View {
    let month: DoppBilling.Month

    var body: some View {
        LabeledContent(L10n.render("입력 토큰"), value: number(month.input))
        LabeledContent(
            L10n.render("입력 중 캐시 적중률"),
            value: month.cacheFraction.map {
                $0.formatted(.percent.precision(.fractionLength(1)).locale(L10n.language.locale))
            } ?? L10n.render("정보 없음"))
        if month.cacheMeasured > 0 {
            LabeledContent(
                L10n.render("캐시에서 읽은 토큰"),
                value: L10n.render("\(number(month.cacheMeasured))개 중 \(number(month.cached))개"))
        }
        if month.writes > 0 { LabeledContent(L10n.render("캐시에 쓴 토큰"), value: number(month.writes)) }
        LabeledContent(L10n.render("출력 토큰"), value: number(month.output))
    }

    private func number(_ value: Int) -> String { value.formatted(.number.locale(L10n.language.locale)) }
}

struct DoppOpenAIUsage: View {
    @ObservedObject var model: HelperScreenModel
    let route: HelperRoute
    @ObservedObject var engine: HelperController
    @State private var saving = false
    @State private var failed = false
    @State private var limit: Decimal
    @State private var cap: Decimal
    @Environment(\.dismiss) private var dismiss

    init(model: HelperScreenModel, route: HelperRoute, engine: HelperController) {
        self.model = model
        self.route = route
        self.engine = engine
        _limit = State(initialValue: model.settings.monthlyLimit)
        _cap = State(initialValue: model.settings.perQuestionCap)
    }

    static func validLimits(monthly: Decimal, question: Decimal) -> Bool {
        [monthly, question].allSatisfy { (HelperJSON.string(HelperEngineMapping.nano($0)).uint ?? 0) > 0 }
    }

    private func dollars(_ label: String, _ value: Binding<Decimal>) -> some View {
        LabeledContent(label) {
            TextField(label, value: value, format: .number.precision(.fractionLength(0...2)))
                .labelsHidden().accessibilityLabel(label).multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder).frame(width: 118)
        }
    }

    var body: some View {
        let plan = route == .chatgptPlan
        let account = plan ? "ChatGPT" : "OpenAI API"
        let settings = model.settings
        let month = DoppBilling.nativeMonth(
            engine.usage, route: route, month: HelperClock.month(Int64(Date().timeIntervalSince1970 * 1000)))
        VStack(spacing: 0) {
            HStack {
                Text(L10n.render("\(account) 사용량")).font(.title3.bold())
                Spacer()
                Button(plan ? L10n.render("플랜 사용량 확인") : L10n.render("OpenAI 사용량 열기")) {
                    model.actions?.openProvider(plan ? .chatgptUsage : .usage)
                }.disabled(model.actions == nil)
            }.padding(RelayMetrics.Spacing.xxl)
            Divider()
            Form {
                if !plan {
                    Section {
                        LabeledContent(L10n.render("이번 달 요금"), value: HelperWords.money(settings.monthSpent))
                        ProgressView(value: min(1, settings.usedShare))
                        if settings.monthPending > 0 {
                            LabeledContent(L10n.render("확인 중"), value: HelperWords.money(settings.monthPending))
                        }
                        dollars(L10n.render("이 연결의 월 한도 (USD)"), $limit)
                        dollars(L10n.render("질문당 한도 (USD)"), $cap)
                        if limit <= 0 || cap <= 0 {
                            Text(L10n.render("한도는 0보다 커야 합니다.")).foregroundStyle(RelayStatusColor.warning)
                        }
                    }
                }
                Section {
                    if month.requests > 0 {
                        DoppTokenRows(month: month)
                    } else {
                        Text(L10n.render("이번 달에 확인된 사용량이 없습니다.")).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(
                        plan
                            ? L10n.render("Dopp에서 이번 달 ChatGPT로 처리한 요청입니다. 플랜 한도는 ChatGPT에서 확인해 주세요.")
                            : L10n.render("Dopp에서 이번 달 OpenAI API로 처리한 요청입니다. ChatGPT 플랜 사용량은 제외합니다."))
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                if failed {
                    Text(L10n.render("설정을 저장하지 못했어요. 다시 시도해 주세요.")).font(.callout).foregroundStyle(
                        RelayStatusColor.warning)
                }
                Button(plan ? L10n.render("닫기") : L10n.render("취소")) { dismiss() }.relayCancelAction()
                if !plan {
                    Button(L10n.render("저장")) {
                        saving = true
                        failed = false
                        Task { [limit, cap] in
                            do {
                                guard Self.validLimits(monthly: limit, question: cap) else { throw HelperError.invalid }
                                guard let actions = model.actions else { throw HelperError.unavailable }
                                if limit != settings.monthlyLimit { try await actions.setMonthlyLimit(limit) }
                                if cap != settings.perQuestionCap { try await actions.setPerQuestionCap(cap) }
                            } catch { failed = true }
                            saving = false
                            if !failed { dismiss() }
                        }
                    }.relayDefaultAction().disabled(limit <= 0 || cap <= 0)
                }
            }.padding(RelayMetrics.Spacing.xl)
        }.disabled(saving).interactiveDismissDisabled(saving)
            .staysWhenChanged([limit, cap], saving: saving)
            .frame(width: 500, height: plan ? (month.requests == 0 ? 250 : 406) : 574)
    }
}
