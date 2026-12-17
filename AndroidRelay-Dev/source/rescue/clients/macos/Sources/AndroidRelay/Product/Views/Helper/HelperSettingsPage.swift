import AndroidRelayCore
import SwiftUI

struct HelperSettingsPage: View {
    @ObservedObject var model: HelperScreenModel
    @ObservedObject var prefs: ProductPreferences
    @ObservedObject private var selection = SettingsSelectionState.shared
    @State private var keySheet = false

    var body: some View {
        Group {
            switch model.settingsRoute {
            case .main, .key: HelperSettingsMain(model: model, prefs: prefs, keySheet: $keySheet)
            case .models: HelperModelsPage(model: model, prefs: prefs)
            case .usage: HelperUsagePage(model: model, prefs: prefs)
            case .journal: HelperJournalPage(model: model)
            case .allowlist: HelperAllowlistPage(model: model)
            case .grants: HelperGrantsPage(model: model)
            }
        }
        .v4Tint(prefs)
        .disabled(!prefs.isAuthority)
        .sheet(isPresented: $keySheet) { HelperKeySheet(model: model, prefs: prefs, isPresented: $keySheet) }
        .helperPlanNotice(model: model, place: .settings)
        .onAppear {
            openRequestedSheet()
            showSearchedRow()
        }
        .onChange(of: model.settingsRoute) { _, _ in openRequestedSheet() }
        .onChange(of: selection.selectionID) { _, _ in showSearchedRow() }
        .onDisappear { model.keyNote = nil }
    }

    private func showSearchedRow() {
        guard selection.location.itemID?.hasPrefix("helper-") == true, model.settingsRoute != .main else { return }
        model.settingsRoute = .main
    }

    private func openRequestedSheet() {
        guard model.settingsRoute == .key else { return }
        model.settingsRoute = .main
        keySheet = true
    }
}

private struct HelperSettingsMain: View {
    @ObservedObject var model: HelperScreenModel
    @ObservedObject var prefs: ProductPreferences
    @Binding var keySheet: Bool

    private var settings: HelperSettingsState { model.settings }
    private var ink: Color { prefs.policy.accentColor.color }

    var body: some View {
        Form {
            Section {
                planRow.settingsSearchTarget("helper-chatgpt")
                keyRow.settingsSearchTarget("helper-key")
                if settings.plan.signedIn && settings.keySaved {
                    LabeledContent(L10n.render("먼저 쓸 것")) {
                        Picker(
                            L10n.render("먼저 쓸 것"),
                            selection: Binding(
                                get: { settings.credentialOrder },
                                set: { model.actions?.setCredentialOrder($0) })
                        ) {
                            ForEach(HelperRoute.allCases, id: \.self) { Text(HelperWords.route($0)).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    .settingsSearchTarget("helper-credential-order")
                }
            } header: {
                Text(L10n.render("OpenAI 연결"))
            } footer: {
                if settings.plan.signedIn && settings.keySaved {
                    Text(L10n.render("먼저 고른 것을 쓸 수 없으면 다른 것으로 물어요. 그때는 답 아래에 알려 드려요."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(L10n.render("물을 때")) {
                Button {
                    model.settingsRoute = .models
                } label: {
                    HStack {
                        SettingsExplanation(title: L10n.render("모델과 추론"), detail: modelSummary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .settingsSearchTarget("helper-model")
                Toggle(isOn: Binding(get: { settings.webSearch }, set: { model.actions?.setWebSearch($0) })) {
                    SettingsExplanation(
                        title: L10n.render("웹 검색"),
                        detail: L10n.render("필요할 때 웹에서 찾아봐요. 검색할 때마다 비용이 조금 더 들어요."))
                }
                .settingsSearchTarget("helper-web-search")
                Picker(
                    L10n.render("보낼 기록"),
                    selection: Binding(get: { settings.logRange }, set: { model.actions?.setLogRange($0) })
                ) {
                    ForEach(HelperLogRange.allCases, id: \.self) { Text(HelperWords.logRange($0)).tag($0) }
                }
                .settingsSearchTarget("helper-log-window")
            }
            Section {
                HelperAuthorityResetRow(model: model)
                LabeledContent(L10n.render("바꿀 때")) {
                    Picker(
                        L10n.render("바꿀 때"),
                        selection: Binding(get: { settings.applyMode }, set: { model.actions?.setApplyMode($0) })
                    ) {
                        ForEach(HelperApplyChoice.allCases, id: \.self) { Text(HelperWords.applyMode($0)).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                .settingsSearchTarget("helper-apply-mode")
                SettingsExplanation(title: HelperAuthorityWords.modeDetail(settings.applyMode), detail: "")
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                    Text(L10n.render("페어링, 키, 보안 설정은 도우미가 바꾸지 않아요.")).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    HelperLinkButton(title: L10n.render("허용 목록 보기"), ink: ink) { model.settingsRoute = .allowlist }
                }
            } header: {
                Text(L10n.render("바꿀 때"))
            } footer: {
                Text(HelperAuthorityWords.scopeNote).font(.caption).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
            HelperShellSettingsSection(model: model, ink: ink)
            Section(L10n.render("API 키 사용 한도")) {
                LabeledContent(L10n.render("매달")) {
                    HelperDollarField(label: L10n.render("월 한도, 달러"), value: settings.monthlyLimit) {
                        model.actions?.setMonthlyLimit($0)
                    }
                }
                .settingsSearchTarget("helper-monthly-limit")
                LabeledContent(L10n.render("한 번에 최대")) {
                    HelperDollarField(label: L10n.render("한 번에 최대, 달러"), value: settings.perQuestionCap) {
                        model.actions?.setPerQuestionCap($0)
                    }
                }
                LabeledContent(L10n.render("이번 달")) {
                    VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.xxs) {
                        HelperSpendBar(
                            spent: settings.monthSpent, limit: settings.monthlyLimit,
                            fill: V4MacColors.fill(prefs.policy.accentColor))
                        if settings.monthPending > 0 {
                            Text(HelperWords.pending(settings.monthPending)).font(.caption).foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                Text(HelperWords.budgetNote(settings.budgetMode)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                    Text(
                        L10n.render(
                            "크레딧 \(HelperWords.money(settings.credit)) 중 이 앱에서 쓴 돈은 \(HelperWords.money(settings.appTotalSpent))이에요. OpenAI 프로젝트에도 월 지출 상한을 걸어 주세요."
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    HelperLinkButton(title: L10n.render("방법 보기"), ink: ink) {
                        model.actions?.openProvider(.limitsGuide)
                    }
                }
            }
            Section {
                HelperSettingsLinkRow(title: L10n.render("사용 내역")) { model.settingsRoute = .usage }
                HelperSettingsLinkRow(title: L10n.render("바꾼 기록")) { model.settingsRoute = .journal }
            }
        }
        .formStyle(.grouped)
    }

    private var modelSummary: String {
        let name = model.selectedModelName ?? L10n.render("모델 목록을 받기 전이에요")
        let cost = model.efforts.first { $0.effort == model.effort }?.costPerQuestion
        var parts = [name]
        if model.selectedModelUnavailable { parts.append(L10n.render("지금 쓸 수 없어요")) }
        if !model.efforts.isEmpty { parts.append(HelperWords.effort(model.effort)) }
        if model.asksOnPlan {
            parts.append(L10n.render("ChatGPT 플랜"))
        } else if let cost {
            parts.append(L10n.render("질문 한 번에 \(HelperWords.approxMoney(cost))"))
        }
        if !model.priceChanges.isEmpty { parts.append(L10n.render("가격이 바뀌었어요")) }
        return parts.joined(separator: ", ")
    }

    private var planRow: some View {
        let plan = settings.plan
        return HStack(spacing: RelayMetrics.Spacing.l) {
            Image(systemName: "person.crop.circle")
                .foregroundStyle(V4MacColors.onFill(prefs.policy.accentColor))
                .frame(width: RelayMetrics.Size.control - 4, height: RelayMetrics.Size.control - 4)
                .background(
                    V4MacColors.fill(prefs.policy.accentColor),
                    in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(HelperWords.planTitle(plan))
                Text(HelperWords.planDetail(plan)).font(.caption)
                    .foregroundStyle(
                        plan.signedIn && (plan.paused || plan.notEligible) ? RelayStatusColor.warning : Color.secondary
                    )
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = plan.problem, plan.sign != .signingIn {
                    Text(HelperWords.signInProblem(problem)).font(.caption).foregroundStyle(RelayStatusColor.warning)
                }
                if plan.signOutUnconfirmed, plan.sign == .signedOut {
                    Text(HelperWords.signOutUnconfirmed).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.signedIn {
                    HelperLinkButton(title: L10n.render("사용량 관리"), ink: ink) {
                        model.actions?.openProvider(.chatgptUsage)
                    }
                    .padding(.top, RelayMetrics.Spacing.xxs)
                }
            }
            Spacer(minLength: 0)
            switch plan.sign {
            case .signingIn:
                ProgressView().controlSize(.small)
                Button(L10n.render("그만두기")) { model.actions?.cancelSignIn() }
            case .signedIn:
                if plan.paused { Button(L10n.render("다시 해 보기")) { model.actions?.retryPlan() } }
                Button(L10n.render("로그아웃")) { model.actions?.signOutChatGPT() }
            case .scopeMissing:
                Button(L10n.render("다시 허락하기"), action: signIn).buttonStyle(.borderedProminent)
            case .signedOut, .signInRequired:
                if settings.keySaved {
                    Button(L10n.render("ChatGPT로 계속하기"), action: signIn)
                } else {
                    Button(L10n.render("ChatGPT로 계속하기"), action: signIn).buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func signIn() {
        model.signInStartedFrom = .settings
        model.actions?.signInWithChatGPT()
    }

    private var keyRow: some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            Image(systemName: "key.fill")
                .foregroundStyle(V4MacColors.onFill(prefs.policy.accentColor))
                .frame(width: RelayMetrics.Size.control - 4, height: RelayMetrics.Size.control - 4)
                .background(
                    V4MacColors.fill(prefs.policy.accentColor),
                    in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
                )
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(L10n.render("OpenAI API 키"))
                Text(HelperWords.keyStatus(settings.key)).font(.caption).foregroundStyle(.secondary)
                if case .saved(_, let checkedAt?) = settings.key {
                    Text(L10n.render("\(HelperWords.dayAndTime(checkedAt))에 확인")).font(.caption).foregroundStyle(
                        .secondary)
                } else if settings.key == .unreadable {
                    Text(L10n.render("키를 다시 넣으면 물어볼 수 있어요.")).font(.caption).foregroundStyle(.secondary)
                }
                if let note = model.keyNote {
                    Text(HelperWords.keyNote(note)).font(.caption)
                        .foregroundStyle(note == .offerAsked ? Color.secondary : RelayStatusColor.warning)
                }
            }
            Spacer(minLength: 0)
            if case .saved = settings.key {
                Button(L10n.render("폰으로 보내기")) { model.actions?.sendKeyToPhone() }
                Button(L10n.render("바꾸기")) { keySheet = true }
            } else if settings.plan.signedIn {
                Button(L10n.render("키 넣기")) { keySheet = true }
            } else {
                Button(L10n.render("키 넣기")) { keySheet = true }.buttonStyle(.borderedProminent)
            }
        }
    }
}

extension View {
    func helperPlanNotice(model: HelperScreenModel, place: HelperSignInPlace) -> some View {
        modifier(HelperPlanNotice(model: model, place: place))
    }
}

private struct HelperPlanNotice: ViewModifier {
    @ObservedObject var model: HelperScreenModel
    let place: HelperSignInPlace

    func body(content: Content) -> some View {
        content.alert(
            L10n.render("ChatGPT 플랜을 쓰고 있어요"),
            isPresented: Binding(
                get: { model.planNoticePending && (model.signInStartedFrom ?? .settings) == place },
                set: { if !$0 { model.actions?.acknowledgePlanNotice() } })
        ) {
            Button(L10n.render("확인")) {}
        } message: {
            Text(L10n.render("도우미 질문은 ChatGPT 플랜의 사용량으로 처리해요. 사용량은 ChatGPT 설정에서 관리해요."))
        }
    }
}

private struct HelperSettingsLinkRow: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HelperSubpageHeader<Trailing: View>: View {
    let title: String
    let detail: String?
    let back: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) {
            Button(action: back) {
                Label(L10n.render("도우미"), systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("[", modifiers: .command)
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                trailing
            }
        }
        .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.top, RelayMetrics.Spacing.xl)
    }
}

extension HelperSubpageHeader where Trailing == EmptyView {
    init(title: String, detail: String? = nil, back: @escaping () -> Void) {
        self.init(title: title, detail: detail, back: back) { EmptyView() }
    }
}

private struct HelperDollarField: View {
    let label: String
    let value: Decimal
    let commit: (Decimal) -> Void
    @State private var text = ""

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Text("$").foregroundStyle(.secondary)
            TextField(
                label, value: Binding(get: { value }, set: { if $0 > 0 && $0 != value { commit($0) } }),
                format: .number.precision(.fractionLength(0...2))
            )
            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 64).monospacedDigit()
            .accessibilityLabel(label)
        }
    }
}

private struct HelperSpendBar: View {
    let spent: Decimal
    let limit: Decimal
    let fill: Color

    var body: some View {
        let ratio = limit > 0 ? min(1, NSDecimalNumber(decimal: spent / limit).doubleValue) : 0
        HStack(spacing: RelayMetrics.Spacing.m) {
            ProgressView(value: ratio).progressViewStyle(.linear).tint(fill).frame(width: 120)
                .accessibilityLabel(L10n.render("한도의 \(Int((ratio * 100).rounded()))% 사용"))
            Text("\(HelperWords.money(spent)) / \(HelperWords.money(limit))").monospacedDigit()
        }
    }
}

private struct HelperModelsPage: View {
    @ObservedObject var model: HelperScreenModel
    @ObservedObject var prefs: ProductPreferences
    @State private var showPrevious = false
    @State private var showUnoffered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HelperSubpageHeader(title: L10n.render("모델과 추론")) { model.settingsRoute = .main }
            Form {
                if !model.priceChanges.isEmpty {
                    Section {
                        ForEach(model.priceChanges) { change in
                            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                                    Text(change.modelName).fontWeight(.semibold)
                                    Text(HelperWords.priceLines(change)).font(.caption).foregroundStyle(.secondary)
                                        .monospacedDigit()
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                Button(L10n.render("반영")) { model.actions?.acceptPrices(change.id) }
                                    .accessibilityLabel(L10n.render("\(change.modelName) 새 가격 반영"))
                            }
                        }
                    } header: {
                        Text(L10n.render("가격이 바뀌었어요"))
                    } footer: {
                        Text(L10n.render("오른 가격은 이미 한도 계산에 쓰고 있어요. 내린 가격은 반영을 누른 뒤에 써요."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.selectedModelUnavailable, let name = model.selectedModelName {
                    Section {
                        HStack(spacing: RelayMetrics.Spacing.l) {
                            Image(systemName: "largecircle.fill.circle").foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                            Text(name)
                            Spacer(minLength: 0)
                            Text(L10n.render("지금 쓸 수 없어요")).font(.caption).foregroundStyle(RelayStatusColor.warning)
                        }
                    } footer: {
                        Text(L10n.render("고른 모델을 지금 쓸 수 없어요. 다른 모델을 골라 주세요.")).font(.caption).foregroundStyle(
                            .secondary)
                    }
                }
                ForEach(model.accounts) { account in
                    Section {
                        if account.models.isEmpty {
                            Text(L10n.render("이 계정으로 물을 수 있는 모델이 없어요")).foregroundStyle(.secondary)
                        }
                        let (current, previous) = split(account)
                        ForEach(current) { row($0, account: account) }
                        if !previous.isEmpty {
                            DisclosureGroup(L10n.render("이전 모델 \(previous.count)개"), isExpanded: $showPrevious) {
                                ForEach(previous) { row($0, account: account) }
                            }
                        }
                        if !account.unoffered.isEmpty {
                            DisclosureGroup(
                                L10n.render("물을 수 없는 모델 \(account.unoffered.count)개"), isExpanded: $showUnoffered
                            ) {
                                ForEach(account.unoffered) { unofferedRow($0) }
                            }
                        }
                    } header: {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            Text(HelperWords.account(account.route))
                            if let problem = account.problem {
                                Text(problem).font(.caption).foregroundStyle(RelayStatusColor.warning)
                            }
                            Spacer(minLength: 0)
                            if !account.models.isEmpty {
                                Text(L10n.render("메뉴")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        if let fetched = model.settings.catalogFetchedAt {
                            if model.settings.catalogFailed {
                                Text(L10n.render("가격표를 새로 읽지 못해 \(HelperWords.relativeWhen(fetched))에 받은 표를 써요"))
                                    .font(.caption).foregroundStyle(RelayStatusColor.warning)
                            } else {
                                Text(L10n.render("\(HelperWords.relativeWhen(fetched))에 새로 받음")).font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if model.settings.catalogRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Button(L10n.render("지금 새로 받기")) { model.actions?.refreshModels() }.controlSize(.small)
                        }
                    }
                }
                if model.efforts.isEmpty {
                    if model.effortSource == .none {
                        Section(L10n.render("추론")) {
                            SettingsExplanation(title: "", detail: HelperWords.effortSource(.none))
                        }
                    }
                } else {
                    Section(L10n.render("추론")) {
                        Picker(
                            L10n.render("추론"),
                            selection: Binding(get: { model.effort }, set: { model.actions?.chooseEffort($0) })
                        ) {
                            ForEach(model.efforts) { Text(HelperWords.effort($0.effort)).tag($0.effort) }
                        }
                        .labelsHidden().pickerStyle(.segmented)
                        if !model.asksOnPlan, !effortCosts.isEmpty {
                            SettingsExplanation(title: "", detail: L10n.render("질문 한 번에 \(effortCosts)"))
                        }
                        if model.effortSource == .guide {
                            SettingsExplanation(title: "", detail: HelperWords.effortSource(.guide))
                        }
                    }
                }
                Section {
                    SettingsExplanation(
                        title: "", detail: L10n.render("가격은 OpenAI 가격표에서 하루에 한 번 받아요. 가격이 두 배 넘게 바뀌면 쓰기 전에 물어요."))
                }
            }
            .formStyle(.grouped)
        }
    }

    private func split(_ account: HelperAccountModels) -> (current: [HelperModelOption], previous: [HelperModelOption])
    {
        let inUse = { (option: HelperModelOption) in
            option.id == model.selectedModelID && account.route == model.checkedAccount
        }
        return (
            account.models.filter { !$0.isPrevious || inUse($0) }, account.models.filter { $0.isPrevious && !inUse($0) }
        )
    }

    private func unofferedRow(_ option: HelperUnofferedModel) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
            Text(option.name).foregroundStyle(.secondary)
            Text(HelperWords.unofferedReason(option)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, RelayMetrics.Spacing.xxs)
        .accessibilityElement(children: .combine)
    }

    private var effortCosts: String {
        model.efforts.compactMap { option in
            option.costPerQuestion.map { "\(HelperWords.effort(option.effort)) \(HelperWords.approxMoney($0))" }
        }.joined(separator: ", ")
    }

    private func row(_ option: HelperModelOption, account: HelperAccountModels) -> some View {
        let selected = option.id == model.selectedModelID && account.route == model.checkedAccount
        let shown = selected || !(model.menuHidden[account.route]?.contains(option.id) ?? false)
        let paid = account.route == .apiKey
        return HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
            Button {
                model.actions?.chooseModel(option.id, account: account.route)
            } label: {
                HStack(alignment: .center, spacing: RelayMetrics.Spacing.l) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        HStack(spacing: RelayMetrics.Spacing.s) {
                            Text(option.name)
                            if let badge = option.badge {
                                Text(HelperWords.badge(badge)).font(.caption2.weight(.semibold))
                                    .padding(.horizontal, RelayMetrics.Spacing.s).padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                            }
                        }
                        if paid, let input = option.inputPerMillion, let output = option.outputPerMillion {
                            Text(HelperWords.price(input: input, output: output)).font(.caption).foregroundStyle(
                                .secondary)
                        }
                        if let shutdownAt = option.shutdownAt {
                            Text(HelperWords.shutdown(shutdownAt, successor: option.successorName)).font(.caption)
                                .foregroundStyle(RelayStatusColor.warning)
                        }
                    }
                    Spacer(minLength: 0)
                    if paid, let cost = option.costPerQuestion {
                        Text(L10n.render("질문 한 번에 \(HelperWords.approxMoney(cost))")).font(.caption).foregroundStyle(
                            .secondary
                        ).monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(account.problem != nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Toggle(
                L10n.render("메뉴에 보이기"),
                isOn: Binding(
                    get: { shown },
                    set: {
                        model.actions?.setMenuShown(option.id, account: account.route, shown: $0)
                    })
            )
            .toggleStyle(.checkbox).labelsHidden()
            .disabled(selected)
            .help(selected ? L10n.render("고른 모델은 메뉴에 늘 보여요") : L10n.render("메뉴에 보이기"))
        }
    }
}

private struct HelperUsagePage: View {
    @ObservedObject var model: HelperScreenModel
    @ObservedObject var prefs: ProductPreferences
    @State private var open: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HelperSubpageHeader(title: L10n.render("사용 내역")) { model.settingsRoute = .main }
            Form {
                Section {
                    HStack {
                        Text(HelperWords.month(Date())).fontWeight(.semibold)
                        Text(L10n.render("질문 \(model.settings.monthQuestions)번")).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        HelperSpendBar(
                            spent: model.settings.monthSpent, limit: model.settings.monthlyLimit,
                            fill: V4MacColors.fill(prefs.policy.accentColor))
                    }
                    if let line = monthLine {
                        Text(line).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(HelperWords.budgetNote(model.settings.budgetMode)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.settings.plan.signedIn || model.settings.planQuestions > 0 {
                    Section {
                        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                                Text(L10n.render("ChatGPT 플랜")).fontWeight(.semibold)
                                Text(L10n.render("이번 달 질문 \(model.settings.planQuestions)번. 쓴 양과 한도는 ChatGPT 설정에서 봐요."))
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(
                                        horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            HelperLinkButton(title: L10n.render("사용량 관리"), ink: prefs.policy.accentColor.color) {
                                model.actions?.openProvider(.chatgptUsage)
                            }
                        }
                    }
                }
                Section {
                    if model.usage.isEmpty {
                        Text(L10n.render("아직 물어본 적이 없어요")).foregroundStyle(.secondary)
                    }
                    ForEach(model.usage) { row in
                        Button {
                            open = open == row.id ? nil : row.id
                        } label: {
                            usageRow(row)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(L10n.render("입력, 캐시, 출력 토큰을 나눠 보여 줘요"))
                    }
                } header: {
                    Grid(horizontalSpacing: RelayMetrics.Spacing.l) {
                        GridRow {
                            Text(L10n.render("시각")).frame(width: 128, alignment: .leading)
                            Text(L10n.render("질문")).frame(maxWidth: .infinity, alignment: .leading)
                            Text(L10n.render("모델")).frame(width: 104, alignment: .leading)
                            Text(L10n.render("비용")).frame(width: 56, alignment: .trailing)
                        }
                    }
                } footer: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L10n.render("줄을 누르면 도우미와 명령 판정으로 나눠 입력, 캐시, 출력 토큰을 보여 줘요.")).font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        HelperLinkButton(title: L10n.render("OpenAI 사용량 열기"), ink: prefs.policy.accentColor.color) {
                            model.actions?.openProvider(.usage)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private var monthLine: String? {
        var parts: [String] = []
        if model.settings.monthPending > 0 { parts.append(HelperWords.pending(model.settings.monthPending)) }
        if let reset = model.settings.monthResetsAt { parts.append(HelperWords.monthReset(reset)) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func usagePartLine(_ part: HelperUsagePart, plan: Bool) -> String {
        let name = HelperAuthorityWords.usagePurpose(part.purpose)
        if plan { return L10n.render("\(name): 요청 \(part.attempts)번") }
        let cost = part.settled ? HelperWords.money(part.cost) : HelperWords.approxMoney(part.cost)
        return L10n.render("\(name): 요청 \(part.attempts)번, \(cost)")
    }

    private func usageRow(_ row: HelperUsageRow) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            Grid(horizontalSpacing: RelayMetrics.Spacing.l) {
                GridRow {
                    Text(HelperWords.relativeWhen(row.at)).foregroundStyle(.secondary).frame(
                        width: 128, alignment: .leading)
                    Text(row.question).lineLimit(1).truncationMode(.tail).frame(
                        maxWidth: .infinity, alignment: .leading)
                    Text("\(row.modelName), \(HelperWords.effort(row.effort))").foregroundStyle(.secondary).lineLimit(1)
                        .frame(width: 104, alignment: .leading)
                    Text(
                        row.billing == .chatgptPlan
                            ? L10n.render("플랜")
                            : row.settled ? HelperWords.money(row.cost) : HelperWords.approxMoney(row.cost)
                    ).monospacedDigit()
                        .frame(width: 56, alignment: .trailing)
                }
            }
            if open == row.id {
                if row.parts.isEmpty {
                    Text(
                        L10n.render(
                            "입력 \(row.inputTokens.formatted()), 캐시 \(row.cachedTokens.formatted()), 출력 \(row.outputTokens.formatted()) 토큰"
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    ForEach(row.parts, id: \.purpose) { part in
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                            Text(usagePartLine(part, plan: row.billing == .chatgptPlan)).font(.caption)
                                .monospacedDigit()
                            Text(
                                L10n.render(
                                    "입력 \(part.inputTokens.formatted()), 캐시 \(part.cachedTokens.formatted()), 출력 \(part.outputTokens.formatted()) 토큰"
                                )
                            )
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
    }
}

private struct HelperJournalPage: View {
    @ObservedObject var model: HelperScreenModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HelperSubpageHeader(title: L10n.render("바꾼 기록"), detail: L10n.render("90일 동안 남겨요")) {
                model.settingsRoute = .main
            }
            Form {
                Section {
                    if model.journal.isEmpty {
                        Text(L10n.render("도우미가 바꾼 설정이 없어요")).foregroundStyle(.secondary)
                    }
                    ForEach(model.journal) { row in
                        HStack(spacing: RelayMetrics.Spacing.l) {
                            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                                    Text(row.title).fontWeight(.semibold)
                                    if let change = row.change { Text(change).foregroundStyle(.secondary) }
                                }
                                Text(HelperWords.journalSource(row)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if row.canUndo {
                                Button(L10n.render("되돌리기")) { model.actions?.undo(operationID: row.id) }
                            } else if let note = row.note {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct HelperGrantsPage: View {
    @ObservedObject var model: HelperScreenModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HelperSubpageHeader(title: L10n.render("다시 묻지 않는 명령")) { model.settingsRoute = .main }
            HelperGrantsList(model: model)
        }
    }
}

private struct HelperAllowlistPage: View {
    @ObservedObject var model: HelperScreenModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HelperSubpageHeader(title: L10n.render("허용 목록")) { model.settingsRoute = .main }
            Form {
                ForEach([HelperDevice.mac, .phone], id: \.self) { device in
                    let rows = model.allowlist.filter { $0.device == device }
                    if !rows.isEmpty {
                        Section(HelperWords.device(device)) {
                            ForEach(rows) { row in
                                HStack {
                                    Text(row.title)
                                    Spacer(minLength: 0)
                                    if !row.automatic {
                                        Text(L10n.render("늘 먼저 물어요")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    SettingsExplanation(title: "", detail: L10n.render("페어링, 키, 보안 설정은 들어 있지 않아요."))
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct HelperKeySheet: View {
    @ObservedObject var model: HelperScreenModel
    @ObservedObject var prefs: ProductPreferences
    @Binding var isPresented: Bool
    @State private var key = ""
    @State private var sendToPhone = true
    @State private var saving = false

    private var hasKey: Bool {
        if case .saved = model.settings.key { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            Text(L10n.render("OpenAI API 키")).font(.headline)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) {
                SecureField(L10n.render("sk-로 시작하는 키"), text: $key)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                    .accessibilityLabel(L10n.render("키, 가려져 있음"))
                status
            }
            Text(L10n.render("platform.openai.com의 API keys에서 만들어요. 키는 이 Mac의 키체인에만 저장하고 기록과 대화에는 남기지 않아요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $sendToPhone) {
                SettingsExplanation(title: L10n.render("저장한 뒤 폰에도 보내기"), detail: L10n.render("폰에서 받을지 한 번 더 물어요"))
            }
            .toggleStyle(.checkbox)
            HStack(spacing: RelayMetrics.Spacing.m) {
                if hasKey {
                    Button(L10n.render("키 지우기"), role: .destructive) {
                        model.actions?.deleteKey()
                        close()
                    }
                }
                Spacer(minLength: 0)
                Button(L10n.render("취소"), action: close).keyboardShortcut(.cancelAction)
                Button(L10n.render("저장"), action: save)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
            }
        }
        .padding(RelayMetrics.Spacing.xxl)
        .frame(width: 420)
        .v4Tint(prefs)
        .onChange(of: model.keySave) { _, outcome in
            guard saving else { return }
            switch outcome {
            case .saved:
                saving = false
                close()
            case .rejected, .failed, nil: saving = false
            case .checking: break
            }
        }
        .onDisappear {
            key = ""
            model.keySave = nil
        }
    }

    @ViewBuilder private var status: some View {
        if saving || model.keySave == .checking || model.settings.key == .checking {
            HStack(spacing: RelayMetrics.Spacing.s) {
                ProgressView().controlSize(.small)
                Text(L10n.render("키를 확인하는 중")).font(.caption).foregroundStyle(.secondary)
            }
        } else if model.keySave == .rejected || model.settings.key == .rejected {
            Label(L10n.render("OpenAI가 이 키를 받지 않았어요. 키를 다시 확인해 주세요."), systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(RelayStatusColor.warning)
        } else if model.keySave == .failed {
            Label(L10n.render("키를 저장하지 못했어요. 다시 해 주세요."), systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(RelayStatusColor.warning)
        } else if model.settings.key == .unreadable {
            Label(L10n.render("저장된 키를 읽지 못했어요. 다시 넣어 주세요."), systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(RelayStatusColor.warning)
        } else if case .saved(_, _?) = model.settings.key {
            Label(L10n.render("확인했어요. 이 키로 모델 목록을 받았어요."), systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(HelperLook.success)
        }
    }

    private func save() {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !saving else { return }
        key = ""
        saving = true
        model.actions?.saveKey(value, sendToPhone: sendToPhone)
    }

    private func close() {
        key = ""
        isPresented = false
    }
}
