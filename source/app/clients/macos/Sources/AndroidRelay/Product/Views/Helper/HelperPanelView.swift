import AndroidRelayCore
import SwiftUI

struct HelperPanelView: View {
    @ObservedObject var model: HelperScreenModel
    @ObservedObject var prefs: ProductPreferences
    let close: () -> Void
    let openSettings: (HelperSettingsRoute) -> Void

    @State private var atBottom = true
    @State private var confirming: String?
    @State private var modelMenu = false
    @State private var keySheet = false
    @State private var dropTargeted = false
    @FocusState private var inputFocused: Bool

    private var fill: Color { V4MacColors.fill(prefs.policy.accentColor) }
    private var ink: Color { prefs.policy.accentColor.color }
    private var covered: Bool { model.previewPresented }

    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.block == nil && model.settings.nextRoute != .chatgptPlan && model.settings.usedShare >= 0.8 {
                budgetStrip
                Divider()
            }
            VStack(spacing: 0) {
                conversation
                bottom
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
                !covered && model.canAttach && HelperAttachmentIntake.drop(providers)
            }
            .overlay { if dropTargeted && model.canAttach { dropMark } }
        }
        .covered(covered) {
            VStack(spacing: 0) {
                previewHeader(sent: model.preview?.sent == true)
                Divider()
                HelperPreviewView(preview: model.preview, loading: model.previewLoading, ink: ink)
            }
        }
        .frame(
            minWidth: 360, idealWidth: HelperLook.width, maxWidth: .infinity, minHeight: 420,
            idealHeight: HelperLook.height,
            maxHeight: .infinity
        )
        .environment(\.helperInk, ink)
        .v4Tint(prefs)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $keySheet) {
            HelperKeySheet(model: model, prefs: prefs, isPresented: $keySheet)
        }
        .helperPlanNotice(model: model, place: .panel)
        .onAppear { inputFocused = model.block == nil }
    }

    private var header: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(L10n.render("도우미")).font(HelperLook.title).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            RelayViewChoice(
                title: L10n.render("적용 방식"), choices: HelperApplyChoice.allCases,
                selection: applyMode, label: HelperWords.applyMode
            )
            .controlSize(.small)
            .help(HelperAuthorityWords.modeDetail(model.settings.applyMode))
            HelperIconButton(systemImage: "square.and.pencil", label: L10n.render("새 대화")) {
                confirming = nil
                model.actions?.newConversation()
            }
            .disabled(!model.canStartConversation)
            HelperIconButton(systemImage: "xmark", label: L10n.render("도우미 닫기"), action: close)
        }
        .padding(.horizontal, RelayMetrics.Spacing.xl)
        .frame(height: 52)
    }

    private var applyMode: Binding<HelperApplyChoice> {
        Binding(get: { model.settings.applyMode }, set: { model.actions?.setApplyMode($0, from: .panel) })
    }

    private var budgetStrip: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(RelayStatusColor.warning).accessibilityHidden(
                true)
            Text(HelperWords.monthLeft(model.settings.monthLeft)).font(HelperLook.caption).monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
            HelperLinkButton(title: L10n.render("한도 바꾸기"), ink: ink) {
                HelperPanelPresenter.openSettings(item: "helper-monthly-limit")
            }
        }
        .padding(.horizontal, RelayMetrics.Spacing.xl)
        .frame(minHeight: 36)
        .accessibilityElement(children: .contain)
    }

    private func previewHeader(sent: Bool) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            HelperIconButton(systemImage: "chevron.left", label: L10n.render("대화로 돌아가기")) {
                model.actions?.clearPreview()
            }
            .keyboardShortcut(.cancelAction)
            Text(sent ? L10n.render("보낸 내용") : L10n.render("보낼 내용"))
                .font(HelperLook.title).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let preview = model.preview {
                Text(
                    model.settings.nextRoute == .chatgptPlan
                        ? HelperWords.tokens(preview.estimatedTokens)
                        : L10n.render(
                            "\(HelperWords.tokens(preview.estimatedTokens)), 최대 \(HelperWords.money(preview.maxCost))")
                )
                .font(HelperLook.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, RelayMetrics.Spacing.xl)
        .frame(height: 52)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                    if model.turns.isEmpty { quickQuestions }
                    ForEach(model.turns) { turn in
                        HelperTurnView(
                            turn: turn, ink: ink, fill: fill, confirming: $confirming, actions: model.actions,
                            showSent: { model.actions?.showSentPreview(turnID: $0) },
                            openKey: { keySheet = true }, openSettings: openSettings, signIn: signIn,
                            limitBelow: model.turnAtPlanLimit?.id == turn.id,
                            longerHeld: !model.attachments.isEmpty || model.attachmentsAdding > 0,
                            asksHeld: model.isWorking || model.attachmentsHoldSending
                        )
                        .id(turn.id)
                    }
                }
                .padding(RelayMetrics.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: Bool.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView) else { return true }
                    return viewport.maxY >= geometry.size.height - 1
                } action: {
                    atBottom = $0
                }
            }
            .onChange(of: model.turns) { previous, turns in
                guard let last = turns.last, atBottom || previous.last?.id != last.id else { return }
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private var quickQuestions: some View {
        VStack(spacing: 0) {
            ForEach(HelperPurpose.quick, id: \.self) { purpose in
                Button {
                    model.actions?.ask(HelperWords.quickTitle(purpose), purpose: purpose)
                } label: {
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        Image(systemName: HelperWords.quickSymbol(purpose)).foregroundStyle(.secondary).frame(width: 20)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(HelperWords.quickTitle(purpose))
                            Text(HelperWords.quickDetail(purpose)).font(HelperLook.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, RelayMetrics.Spacing.l)
                    .frame(height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HelperRowButtonStyle())
                .disabled(model.block != nil || model.attachmentsHoldSending)
            }
        }
        .padding(.horizontal, -RelayMetrics.Spacing.l)
    }

    @ViewBuilder private var bottom: some View {
        if model.settings.plan.sign == .signingIn, let block = model.block, Self.waitsForSignIn(block) {
            note(
                symbol: "safari", title: L10n.render("브라우저에서 로그인을 마쳐 주세요"),
                detail: L10n.render("5분 안에 마치지 않으면 그만둬요."), primary: nil,
                secondary: (L10n.render("그만두기"), { model.actions?.cancelSignIn() }))
        } else {
            blockedOrComposer
        }
    }

    private static func waitsForSignIn(_ block: HelperBlock) -> Bool {
        switch block {
        case .credentialRequired, .planSignInRequired, .planScopeMissing: return true
        default: return false
        }
    }

    @ViewBuilder private var blockedOrComposer: some View {
        switch model.block {
        case .startFailed:
            note(
                symbol: "exclamationmark.triangle", title: L10n.render("Dopp을 열지 못했어요"),
                detail: L10n.render("저장된 Dopp 기록을 읽지 못했어요."),
                primary: (L10n.render("다시 시도"), { model.restart() }), secondary: nil)
        case .credentialRequired:
            note(
                symbol: "person.crop.circle.badge.questionmark", title: L10n.render("API 키나 ChatGPT 로그인이 필요해요"),
                detail: nil,
                primary: (L10n.render("ChatGPT로 계속하기"), signIn),
                secondary: (L10n.render("API 키 넣기"), { keySheet = true }))
        case .planSignInRequired:
            note(
                symbol: "person.crop.circle.badge.exclamationmark", title: L10n.render("ChatGPT에 다시 로그인해 주세요"),
                detail: L10n.render("로그인이 풀려 플랜으로 묻지 못해요."),
                primary: (L10n.render("ChatGPT로 계속하기"), signIn),
                secondary: (L10n.render("API 키 넣기"), { keySheet = true }))
        case .planScopeMissing:
            note(
                symbol: "person.crop.circle.badge.exclamationmark", title: L10n.render("ChatGPT 플랜 쓰기를 허락하지 않았어요"),
                detail: L10n.render("로그인할 때 플랜 쓰기도 허락하면 물어볼 수 있어요."),
                primary: (L10n.render("다시 허락하기"), signIn), secondary: (L10n.render("API 키 넣기"), { keySheet = true }))
        case .planNotEligible:
            note(
                symbol: "person.crop.circle.badge.xmark", title: L10n.render("이 ChatGPT 계정은 플랜으로 쓸 수 없어요"),
                detail: L10n.render("OpenAI API 키를 넣으면 물어볼 수 있어요."),
                primary: (L10n.render("API 키 넣기"), { keySheet = true }), secondary: nil)
        case .planUsageLimit:
            VStack(alignment: .leading, spacing: 0) {
                Divider().padding(.horizontal, -RelayMetrics.Spacing.xl)
                HelperPlanLimitMessage(
                    ink: ink, manage: { model.actions?.openProvider(.chatgptUsage) },
                    addKey: model.settings.keySaved ? nil : { keySheet = true }, retry: retryPlan
                )
                .padding(.top, RelayMetrics.Spacing.l)
            }
            .padding([.horizontal, .bottom], RelayMetrics.Spacing.xl)
        case .keyUnreadable:
            note(
                symbol: "key", title: L10n.render("키를 읽지 못했어요"),
                detail: L10n.render("키를 다시 넣으면 물어볼 수 있어요."), primary: (L10n.render("API 키 넣기"), { keySheet = true }),
                secondary: nil)
        case .monthlyLimit(let limit, let reopensAt):
            note(
                symbol: "calendar.badge.clock", title: L10n.render("이번 달 한도를 다 썼어요(\(HelperWords.money(limit)))"),
                detail: L10n.render("\(HelperWords.dayAndTime(reopensAt))부터 다시 물어볼 수 있어요."), primary: nil,
                secondary: (L10n.render("한도 바꾸기"), { HelperPanelPresenter.openSettings(item: "helper-monthly-limit") }))
        case nil:
            composer.disabled(model.actions == nil || model.changingConversation)
        }
    }

    private func retryPlan() {
        let limited = model.turnAtPlanLimit
        model.actions?.retryPlan()
        if let limited { model.actions?.retry(turnID: limited.id) }
    }

    private func signIn() {
        model.signInStartedFrom = .panel
        model.actions?.signInWithChatGPT()
    }

    private func note(
        symbol: String, title: String, detail: String?, primary: (String, () -> Void)?,
        secondary: (String, () -> Void)?
    ) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Divider().padding(.horizontal, -RelayMetrics.Spacing.xl)
            Image(systemName: symbol).font(.system(size: RelayMetrics.Size.symbolMedium)).foregroundStyle(.secondary)
                .padding(.top, RelayMetrics.Spacing.m)
                .accessibilityHidden(true)
            Text(title).fontWeight(.semibold)
            if let detail {
                Text(detail).font(HelperLook.caption).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
            HStack(spacing: RelayMetrics.Spacing.m) {
                if let primary {
                    Button(primary.0, action: primary.1).buttonStyle(RelayActionButtonStyle(prominent: true))
                }
                if let secondary { Button(secondary.0, action: secondary.1).buttonStyle(RelayActionButtonStyle()) }
            }
            .padding(.top, RelayMetrics.Spacing.xs)
        }
        .padding([.horizontal, .bottom], RelayMetrics.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dropMark: some View {
        RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel, style: .continuous)
            .strokeBorder(ink, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            .background(
                ink.opacity(0.06), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel, style: .continuous)
            )
            .overlay {
                Label(L10n.render("놓으면 질문에 붙여요"), systemImage: "paperclip").font(HelperLook.captionStrong)
                    .foregroundStyle(ink)
            }
            .padding(RelayMetrics.Spacing.m)
            .allowsHitTesting(false)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if let receipt = model.reminderReceipt {
                DoppReminderReceipt(
                    text: receipt.text, undo: receipt.id.map { id in { undoReminder(id, device: receipt.device) } }
                )
                .disabled(model.reminderRequest != nil)
            }
            if !model.chips.isEmpty {
                HelperFlowLayout {
                    ForEach(model.chips) { chip in chipView(chip) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L10n.render("함께 보낼 것"))
            }
            HelperAttachmentStrip(model: model)
            if model.settingsFailed { HelperSettingsFailure() }
            if model.authorityProblem == .panel { HelperSettingsFailure(text: HelperAuthorityWords.changeFailed) }
            HStack(spacing: RelayMetrics.Spacing.xs) {
                HelperAttachButton(actions: model.actions)
                    .disabled(model.isWorking)
                TextField(
                    model.turns.isEmpty ? L10n.render("무엇이 안 되나요?") : L10n.render("이어서 묻기"), text: $model.draft,
                    axis: .vertical
                )
                .textFieldStyle(.plain).lineLimit(1...4).focused($inputFocused)
                .onSubmit(send)
                .accessibilityLabel(L10n.render("도우미에게 물을 내용"))
                if model.isWorking {
                    circleButton("stop.fill", label: L10n.render("멈추기"), filled: false) { model.actions?.stop() }
                } else {
                    circleButton("arrow.up", label: L10n.render("보내기"), filled: true, action: send)
                        .disabled(
                            model.reminderRequest != nil
                                || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || model.attachmentsHoldSending)
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xs)
            .padding(.vertical, RelayMetrics.Spacing.xs)
            .frame(minHeight: 36)
            .background(
                HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel, style: .continuous))
            HStack(spacing: RelayMetrics.Spacing.m) {
                modelButton
                if model.settings.nextRoute != .chatgptPlan, let maxCost = model.maxCost {
                    Text(L10n.render("최대 \(HelperWords.money(maxCost))")).font(HelperLook.caption).foregroundStyle(
                        .secondary
                    ).monospacedDigit()
                }
                Spacer(minLength: 0)
                HelperLinkButton(title: L10n.render("보낼 내용 보기"), ink: ink) {
                    model.actions?.preparePreview(for: model.draft)
                }
                .disabled(model.isWorking || model.attachmentsHoldSending)
            }
            if model.settings.nextRoute == .chatgptPlan {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(L10n.render("ChatGPT 플랜 사용 중")).font(HelperLook.caption).foregroundStyle(.secondary)
                    HelperLinkButton(title: L10n.render("사용량 관리"), ink: ink) {
                        model.actions?.openProvider(.chatgptUsage)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(
            EdgeInsets(
                top: RelayMetrics.Spacing.l, leading: RelayMetrics.Spacing.xl, bottom: RelayMetrics.Spacing.xl,
                trailing: RelayMetrics.Spacing.xl)
        )
        .overlay(alignment: .top) { Divider() }
        .onAppear { model.composerShown = !covered }
        .onDisappear { model.composerShown = false }
        .onChange(of: covered) { _, covered in
            model.composerShown = !covered
            if !covered { inputFocused = true }
        }
    }

    private func undoReminder(_ id: UUID, device: String?) {
        let operation = UUID()
        model.reminderRequest = operation
        Task {
            let result = await DoppChatShortcut.undo(id, agent: APIManagerWindow.shared.root?.doppAgent, for: device)
            model.finishReminder(operation, receipt: result)
        }
    }

    private func send() {
        let text = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let actions = model.actions, !text.isEmpty, model.reminderRequest == nil, !model.isWorking,
            !model.attachmentsHoldSending
        else { return }
        if let agent = APIManagerWindow.shared.root?.doppAgent, model.submitReminder(text, agent: agent) { return }
        model.reminderReceipt = nil
        model.draft = ""
        actions.ask(text, purpose: .free)
    }

    private func chipView(_ chip: HelperContextChip) -> some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Image(systemName: chipSymbol(chip.kind)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(chip.text).lineLimit(1).truncationMode(.middle)
            Button {
                model.actions?.removeChip(chip.id)
            } label: {
                Image(systemName: "xmark").font(.system(size: RelayMetrics.Size.symbolTiny, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.render("빼기"))
            .accessibilityLabel(L10n.render("\(chip.text) 빼기"))
            .disabled(model.isWorking)
        }
        .font(HelperLook.caption)
        .padding(.leading, RelayMetrics.Spacing.m).padding(.trailing, RelayMetrics.Spacing.xs)
        .frame(height: 24)
        .background(HelperLook.fill2, in: Capsule())
    }

    private func chipSymbol(_ kind: HelperContextChip.Kind) -> String {
        switch kind {
        case .screen: return "macwindow"
        case .logs: return "doc.text"
        case .error: return "exclamationmark.triangle"
        }
    }

    private func circleButton(_ symbol: String, label: String, filled: Bool, action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: RelayMetrics.Size.symbolSmall, weight: .bold))
                .foregroundStyle(filled ? Color.white : Color.primary)
                .frame(width: 28, height: 28)
                .background(filled ? fill : HelperLook.fill2, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private var modelButton: some View {
        let name = model.selectedModelShortName ?? L10n.render("모델")
        let title = HelperWords.chosenModel(name, effort: model.effort, offered: model.efforts)
        return Button {
            modelMenu.toggle()
        } label: {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption)
            }
            .font(HelperLook.caption)
            .padding(.leading, RelayMetrics.Spacing.m).padding(.trailing, RelayMetrics.Spacing.xs)
            .frame(height: 24)
            .background(HelperLook.fill2, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isWorking)
        .accessibilityLabel(L10n.render("모델과 추론, \(title)"))
        .popover(isPresented: $modelMenu, arrowEdge: .top) { modelMenuContent }
    }

    private var modelMenuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            menuHeader(L10n.render("모델"), trailing: L10n.render("질문 한 번에"))
            if model.selectedModelUnavailable, let name = model.selectedModelName {
                HelperMenuRow(title: name, detail: L10n.render("지금 쓸 수 없어요"), checked: true, fill: fill) {}
                    .disabled(true)
            }
            ScrollsWhenTall(maximum: HelperLook.modelRoom) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.accounts.filter { !model.menuModels($0).isEmpty }) { account in
                        accountHeader(account)
                        ForEach(model.menuModels(account)) { option in
                            HelperMenuRow(
                                title: option.name,
                                detail: account.route == .apiKey
                                    ? option.costPerQuestion.map(HelperWords.approxMoney) : nil,
                                checked: option.id == model.selectedModelID && account.route == model.checkedAccount,
                                fill: fill
                            ) {
                                model.actions?.chooseModel(option.id, account: account.route)
                            }
                            .disabled(account.problem != nil)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !model.efforts.isEmpty {
                Divider().padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                menuHeader(L10n.render("추론"), trailing: nil)
                let paid = !model.asksOnPlan
                ForEach(model.efforts) { option in
                    HelperMenuRow(
                        title: HelperWords.effort(option.effort),
                        detail: paid ? option.costPerQuestion.map(HelperWords.approxMoney) : nil,
                        checked: option.effort == model.effort, fill: fill
                    ) {
                        model.actions?.chooseEffort(option.effort)
                    }
                }
            }
            Divider().padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
            HelperMenuRow(title: L10n.render("목록 고르기"), detail: nil, checked: false, fill: fill) {
                modelMenu = false
                openSettings(.models)
            }
            HelperMenuRow(title: L10n.render("도우미 설정"), detail: nil, checked: false, fill: fill) {
                modelMenu = false
                openSettings(.main)
            }
        }
        .padding(RelayMetrics.Spacing.xs)
        .frame(width: 248)
    }

    private func accountHeader(_ account: HelperAccountModels) -> some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Text(HelperWords.account(account.route)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let problem = account.problem { Text(problem).foregroundStyle(RelayStatusColor.warning) }
        }
        .font(HelperLook.captionStrong)
        .padding(.horizontal, RelayMetrics.Spacing.m).padding(.top, RelayMetrics.Spacing.xs).frame(minHeight: 24)
        .accessibilityElement(children: .combine)
    }

    private func menuHeader(_ title: String, trailing: String?) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 0)
            if let trailing { Text(trailing) }
        }
        .font(HelperLook.captionStrong).foregroundStyle(.secondary)
        .padding(.horizontal, RelayMetrics.Spacing.m).frame(height: 24)
    }
}

struct HelperMenuRow: View {
    let title: String
    let detail: String?
    let checked: Bool
    let fill: Color
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let highlighted = enabled && hovered
        Button(action: action) {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Image(systemName: "checkmark").font(.system(size: RelayMetrics.Size.symbolTiny, weight: .bold)).opacity(
                    checked ? 1 : 0
                ).frame(width: 14)
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                if let detail {
                    Text(detail).font(HelperLook.caption).monospacedDigit().foregroundStyle(
                        highlighted ? Color.white : Color.secondary)
                }
            }
            .foregroundStyle(highlighted ? Color.white : Color.primary)
            .padding(.horizontal, RelayMetrics.Spacing.m)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(highlighted ? fill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

struct HelperPreviewView: View {
    let preview: HelperPreview?
    let loading: Bool
    let ink: Color

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                if let preview, !loading {
                    if let masked = HelperWords.masked(preview.masked) {
                        Text(masked).font(HelperLook.caption).foregroundStyle(.secondary)
                    }
                    ForEach(preview.sections) { HelperPreviewSectionView(section: $0, ink: ink) }
                } else if loading {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        ProgressView().controlSize(.small)
                        Text(L10n.render("보낼 내용을 모으는 중")).foregroundStyle(.secondary)
                    }
                } else {
                    Text(L10n.render("미리보기를 불러오지 못했어요")).foregroundStyle(.secondary)
                }
            }
            .padding(RelayMetrics.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct HelperPreviewSectionView: View {
    let section: HelperPreviewSection
    let ink: Color
    @State private var open = false
    private let foldedLines = 4
    private let foldedValues = 3

    var body: some View {
        HelperLabeledGroup(label: section.title) {
            switch section.body {
            case .text(let text):
                HelperMaskedTextView(text: text).fixedSize(horizontal: false, vertical: true)
            case .lines(let lines):
                HelperEvidenceBox(lines: open ? lines : Array(lines.prefix(foldedLines)))
                if lines.count > foldedLines {
                    HelperDisclosureButton(
                        title: open ? L10n.render("접기") : L10n.render("\(lines.count - foldedLines)줄 더 보기"),
                        open: $open, ink: ink)
                }
            case .values(let values):
                Grid(
                    alignment: .leadingFirstTextBaseline, horizontalSpacing: RelayMetrics.Spacing.m,
                    verticalSpacing: RelayMetrics.Spacing.xs
                ) {
                    ForEach(open ? values : Array(values.prefix(foldedValues))) { value in
                        GridRow {
                            Text(value.name).font(HelperLook.caption).foregroundStyle(.secondary).frame(
                                width: 120, alignment: .leading)
                            HelperMaskedTextView(text: value.value).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                if values.count > foldedValues {
                    HelperDisclosureButton(
                        title: open ? L10n.render("접기") : L10n.render("\(values.count - foldedValues)개 더 보기"),
                        open: $open, ink: ink)
                }
            case .attachments(let items):
                HelperAttachmentList(items: items)
            }
        }
    }
}

enum HelperSettingsRoute: Sendable { case main, models, usage, journal, allowlist, key, grants }
