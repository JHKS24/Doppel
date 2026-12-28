import AndroidRelayCore
import SwiftUI

enum HelperLook {
    static let width: CGFloat = 400
    static let height: CGFloat = 676
    static let attachmentRoom: CGFloat = 106
    static let modelRoom: CGFloat = 360
    static let fill = Color.primary.opacity(0.05)
    static let fill2 = Color.primary.opacity(0.08)
    static let caption = Font.callout
    static let captionStrong = Font.callout.weight(.semibold)
    static let title = Font.title3.weight(.semibold)
    static let mono = Font.callout.monospaced()
    static let success = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x5D / 255, green: 0xCB / 255, blue: 0x82 / 255, alpha: 1)
                : NSColor(srgbRed: 0x1E / 255, green: 0x8E / 255, blue: 0x3E / 255, alpha: 1)
        })
}

struct HelperTurnView: View {
    let turn: HelperTurn
    let ink: Color
    let fill: Color
    @Binding var confirming: String?
    let actions: HelperScreenActions?
    let showSent: (String) -> Void
    let openKey: () -> Void
    let openSettings: (HelperSettingsRoute) -> Void
    let signIn: () -> Void
    var limitBelow = false
    var longerHeld = false
    var asksHeld = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.xs) {
                HelperQuestionBubble(text: turn.question, fill: fill)
                if !turn.attachments.isEmpty { HelperTurnAttachments(items: turn.attachments) }
            }
            switch turn.body {
            case .working(let progress):
                HelperWorkingView(progress: progress)
                if let run = turn.run, !run.isEmpty {
                    HelperRunSection(turnID: turn.id, run: run, ink: ink, actions: actions, working: true)
                }
            case .answer(let answer):
                if let run = turn.run, !run.isEmpty {
                    HelperRunSection(turnID: turn.id, run: run, ink: ink, actions: actions, working: false)
                }
                HelperAnswerView(
                    turnID: turn.id, answer: answer, ink: ink, fill: fill, confirming: $confirming,
                    actions: actions, showSent: { showSent(turn.id) }, longerHeld: longerHeld)
            case .failed(let failure):
                if let run = turn.run, !run.isEmpty {
                    HelperRunSection(turnID: turn.id, run: run, ink: ink, actions: actions, working: false)
                }
                failed(failure)
            }
        }
    }

    static func namesLimitOnly(_ failure: HelperFailure, below: Bool) -> Bool { below && failure == .planUsageLimit }

    @ViewBuilder private func failed(_ failure: HelperFailure) -> some View {
        if Self.namesLimitOnly(failure, below: limitBelow) {
            Text(HelperWords.failure(failure).text)
        } else if failure == .planUsageLimit {
            HelperPlanLimitMessage(
                ink: ink, manage: { actions?.openProvider(.chatgptUsage) }, addKey: nil,
                retry: {
                    actions?.retryPlan()
                    actions?.retry(turnID: turn.id)
                })
        } else {
            let words = HelperWords.failure(failure)
            HStack(spacing: RelayMetrics.Spacing.m) {
                Image(systemName: HelperWords.failureSymbol(failure)).foregroundStyle(.secondary).accessibilityHidden(
                    true)
                Text(words.text).font(HelperLook.caption).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
                if let action = words.action {
                    HelperLinkButton(title: action, ink: ink) { act(on: failure) }
                        .disabled(asksHeld && action == L10n.render("다시 보내기"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    static func settingsItem(for failure: HelperFailure) -> String? {
        switch failure {
        case .perQuestionCap, .perQuestionCapReached: "helper-question-limit"
        case .monthRemaining: "helper-monthly-limit"
        case .inputTooLarge: "helper-log-window"
        default: nil
        }
    }

    private func act(on failure: HelperFailure) {
        switch failure {
        case .keyRejected, .keyUnreadable, .forbidden, .planNotEligible: openKey()
        case .creditExhausted: actions?.openProvider(.billing)
        case .providerLimit: actions?.openProvider(.limits)
        case .perQuestionCap, .perQuestionCapReached, .monthRemaining, .inputTooLarge:
            if let item = Self.settingsItem(for: failure) { HelperPanelPresenter.openSettings(item: item) }
        case .credentialRequired: openSettings(.main)
        case .priceUnknown, .modelUnavailable, .unsupportedEffort: openSettings(.models)
        case .planSignInRequired, .planScopeMissing, .planAuthorizationInvalid: signIn()
        case .planUsageLimit: actions?.openProvider(.chatgptUsage)
        case .offline, .rateLimited, .providerError, .deadline, .invalidAnswer, .replyUnreadable, .appProblem,
            .answerTooLarge, .other:
            actions?.retry(turnID: turn.id)
        case .redirected, .requestInvalid, .busy, .storeProblem, .stopped: break
        }
    }
}

struct HelperQuestionBubble: View {
    let text: String
    let fill: Color
    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 128)
            Text(text)
                .foregroundStyle(.white)
                .padding(.horizontal, RelayMetrics.Spacing.l).padding(.vertical, RelayMetrics.Spacing.m)
                .background(fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Spacing.xl, style: .continuous))
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.render("물은 것: \(text)"))
    }
}

struct HelperWorkingView: View {
    let progress: HelperProgress
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                ForEach(progress.steps) { step in
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        icon(step.state).frame(width: 16, height: 16)
                        Text(HelperWords.step(step))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Text(
                progress.route == .chatgptPlan
                    ? L10n.render("ChatGPT 플랜으로 묻는 중")
                    : L10n.render("지금까지 \(HelperWords.money(progress.spentSoFar))")
            )
            .font(HelperLook.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    @ViewBuilder private func icon(_ state: HelperStep.State) -> some View {
        switch state {
        case .running: ProgressView().controlSize(.small).scaleEffect(0.7)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(RelayStatusColor.warning)
        }
    }
}

struct HelperAnswerView: View {
    let turnID: String
    let answer: HelperAnswer
    let ink: Color
    let fill: Color
    @Binding var confirming: String?
    let actions: HelperScreenActions?
    let showSent: () -> Void
    var longerHeld = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            if let note = answer.scopeNote {
                Label(note, systemImage: "info.circle").font(HelperLook.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                Label {
                    Text(HelperWords.verdict(answer.verdict)).fontWeight(.semibold)
                } icon: {
                    Image(systemName: HelperWords.verdictSymbol(answer.verdict)).foregroundStyle(ink)
                }
                Text(answer.summary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if !answer.causes.isEmpty {
                HelperLabeledGroup(label: answer.causes.count == 1 ? L10n.render("원인") : L10n.render("원인 후보")) {
                    ForEach(answer.causes) { cause in
                        HelperCauseView(cause: cause, showLikelihood: answer.causes.count > 1, ink: ink)
                    }
                }
            }
            if !answer.userSteps.isEmpty {
                HelperLabeledGroup(label: L10n.render("직접 할 일")) {
                    ForEach(Array(answer.userSteps.enumerated()), id: \.element.id) { index, step in
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                            Text(answer.userSteps.count > 1 ? "\(index + 1). \(step.text)" : step.text)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            if let page = step.systemPage {
                                HelperLinkButton(title: HelperWords.systemPage(page), ink: ink) {
                                    actions?.openSystemPage(page)
                                }
                            }
                        }
                    }
                }
            }
            if let digest = answer.logDigest {
                HelperLabeledGroup(label: L10n.render("정리한 기록")) {
                    Text(digest).font(HelperLook.caption).fixedSize(horizontal: false, vertical: true).textSelection(
                        .enabled
                    )
                    .padding(.vertical, RelayMetrics.Spacing.m).padding(.horizontal, RelayMetrics.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                }
            }
            if let interruption = answer.interruption, let line = HelperWords.interruption(interruption) {
                interrupted(interruption, line)
            }
            proposals
            if let askBack = answer.askBack {
                Text(askBack).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if !answer.similarCases.isEmpty {
                HelperLabeledGroup(label: L10n.render("비슷한 사례")) {
                    ForEach(answer.similarCases) { item in
                        Text(item.title).font(HelperLook.caption).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
            if !answer.webSources.isEmpty {
                HelperLabeledGroup(label: L10n.render("찾아본 곳")) {
                    ForEach(answer.webSources) { source in
                        HelperWebSourceRow(source: source, ink: ink) { actions?.openWebSource(source.url) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                if let fallback = answer.fallback {
                    Text(HelperWords.fallback(fallback)).font(HelperLook.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let fallback = answer.effortFallback {
                    Text(HelperWords.effortFallback(fallback)).font(HelperLook.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(HelperWords.answerFooter(answer)).font(HelperLook.caption).foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if answer.sentKept { HelperLinkButton(title: L10n.render("보낸 내용"), ink: ink, action: showSent) }
                }
            }
        }
    }

    private func interrupted(_ interruption: HelperInterruption, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            Text(line).font(HelperLook.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if case .outputLimit(let longerCost?) = interruption {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    HelperLinkButton(title: L10n.render("더 길게 다시"), ink: ink) { actions?.retryLonger(turnID: turnID) }
                        .disabled(longerHeld).opacity(longerHeld ? 0.45 : 1)
                    Text(HelperWords.approxMoney(longerCost)).font(HelperLook.caption).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if longerHeld {
                    Text(L10n.render("넣어 둔 사진과 파일을 보내거나 빼면 쓸 수 있어요")).font(HelperLook.caption).foregroundStyle(
                        .secondary
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var proposals: some View {
        let changed = answer.proposals.filter {
            if case .autoApplied = $0.state { return true }
            return false
        }
        let waiting = answer.proposals.filter {
            if case .autoApplied = $0.state { return false }
            return true
        }
        if !changed.isEmpty {
            HelperLabeledGroup(label: L10n.render("바꾼 것")) {
                ForEach(changed) { card($0) }
            }
        }
        if !waiting.isEmpty {
            HelperLabeledGroup(label: L10n.render("제안")) {
                ForEach(waiting) { card($0) }
            }
        }
    }

    private func card(_ proposal: HelperProposalItem) -> some View {
        HelperProposalCard(proposal: proposal, ink: ink, fill: fill, confirming: $confirming, actions: actions)
    }
}

struct HelperPlanLimitMessage: View {
    let ink: Color
    let manage: () -> Void
    let addKey: (() -> Void)?
    let retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(verbatim: "ChatGPT").font(HelperLook.captionStrong).foregroundStyle(.secondary)
            Text(L10n.render("사용 한도에 닿았어요")).fontWeight(.semibold)
            Text(HelperWords.planLimitDetail).font(HelperLook.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: RelayMetrics.Spacing.m) {
                Button(L10n.render("사용량 관리"), action: manage).buttonStyle(RelayActionButtonStyle(prominent: true))
                if let addKey { Button(L10n.render("API 키 넣기"), action: addKey).buttonStyle(RelayActionButtonStyle()) }
                if let retry { HelperLinkButton(title: L10n.render("다시 해 보기"), ink: ink, action: retry) }
            }
            .padding(.top, RelayMetrics.Spacing.xxs)
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
        .accessibilityElement(children: .contain)
    }
}

struct HelperLabeledGroup<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(label).font(HelperLook.captionStrong).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            content
        }
    }
}

struct HelperCauseView: View {
    let cause: HelperCause
    let showLikelihood: Bool
    let ink: Color
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Text(cause.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                if showLikelihood {
                    Text(HelperWords.likelihood(cause.likelihood)).font(HelperLook.caption).foregroundStyle(.secondary)
                }
            }
            if !cause.evidence.isEmpty {
                HelperDisclosureButton(title: L10n.render("근거 \(cause.evidence.count)줄"), open: $open, ink: ink)
                if open { HelperEvidenceBox(lines: cause.evidence) }
            }
        }
    }
}

struct HelperDisclosureButton: View {
    let title: String
    @Binding var open: Bool
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { open.toggle() }
        } label: {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Text(title)
                RelayDisclosureChevron(open: open)
            }
            .font(HelperLook.captionStrong).foregroundStyle(ink).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? L10n.render("펼침") : L10n.render("접힘"))
    }
}

struct HelperEvidenceBox: View {
    let lines: [HelperEvidenceLine]
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            ForEach(lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                    Text(line.time).font(HelperLook.mono).foregroundStyle(.secondary).monospacedDigit()
                    HelperMaskedTextView(text: line.text).font(HelperLook.caption).fixedSize(
                        horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, RelayMetrics.Spacing.m).padding(.horizontal, RelayMetrics.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
        .textSelection(.enabled)
    }
}

struct HelperMaskedTextView: View {
    let text: HelperMaskedText
    @Environment(\.helperInk) private var ink

    var body: some View {
        Text(attributed)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        for part in text.parts {
            switch part {
            case .text(let value): result += AttributedString(value)
            case .masked(let name):
                var pill = AttributedString("\u{2009}\(name)\u{2009}")
                pill.backgroundColor = ink.opacity(0.14)
                pill.foregroundColor = ink
                pill.font = HelperLook.captionStrong
                result += pill
            }
        }
        return result
    }
}

private struct HelperInkKey: EnvironmentKey { static let defaultValue = Color.accentColor }
extension EnvironmentValues {
    var helperInk: Color {
        get { self[HelperInkKey.self] }
        set { self[HelperInkKey.self] = newValue }
    }
}

struct HelperProposalCard: View {
    let proposal: HelperProposalItem
    let ink: Color
    let fill: Color
    @Binding var confirming: String?
    let actions: HelperScreenActions?

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            switch proposal.state {
            case .applied(let result), .autoApplied(let result): applied(result)
            case .undone(let at): undone(at)
            default:
                if confirming == proposal.id { confirm } else { ready }
            }
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    (Text(proposal.title).fontWeight(.semibold)
                        + Text("  ")
                        + Text(HelperWords.device(proposal.device)).font(HelperLook.caption).foregroundColor(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(proposal.impact).font(HelperLook.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if proposal.state == .applying {
                    ProgressView().controlSize(.small).frame(height: 28)
                } else if !isNotAllowed {
                    Button(L10n.render("적용")) { confirming = proposal.id }
                        .buttonStyle(RelayActionButtonStyle(prominent: true))
                        .accessibilityLabel(L10n.render("\(proposal.title) 적용"))
                }
            }
            switch proposal.state {
            case .failed(let problem):
                Label(
                    HelperWords.applyProblem(problem, device: proposal.device, action: proposal.action),
                    systemImage: "exclamationmark.triangle"
                )
                .font(HelperLook.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(
                    horizontal: false, vertical: true)
            case .notAllowed(let problem):
                Text(HelperWords.applyProblem(problem, device: proposal.device, action: proposal.action)).font(
                    HelperLook.caption
                ).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            default: EmptyView()
            }
        }
    }

    private var isNotAllowed: Bool {
        if case .notAllowed = proposal.state { return true }
        return false
    }

    private var confirm: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(proposal.change.question).fontWeight(.semibold)
            Grid(
                alignment: .leadingFirstTextBaseline, horizontalSpacing: RelayMetrics.Spacing.m,
                verticalSpacing: RelayMetrics.Spacing.xs
            ) {
                if !proposal.change.current.isEmpty { row(L10n.render("지금"), proposal.change.current) }
                if !proposal.change.next.isEmpty { row(L10n.render("바꾼 뒤"), proposal.change.next) }
                if !proposal.change.impact.isEmpty { row(L10n.render("영향"), proposal.change.impact) }
            }
            HStack(spacing: RelayMetrics.Spacing.m) {
                Spacer(minLength: 0)
                Button(L10n.render("취소")) { confirming = nil }.relayCancelAction()
                Button(proposal.change.actionTitle) {
                    confirming = nil
                    actions?.apply(proposalID: proposal.id)
                }
                .buttonStyle(RelayActionButtonStyle(prominent: true)).relayDefaultAction()
            }
            .padding(.top, RelayMetrics.Spacing.xs)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(proposal.change.question)
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).font(HelperLook.caption).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func applied(_ result: HelperAppliedResult) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(HelperLook.success).accessibilityHidden(true)
                Text(result.title).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                if result.canUndo {
                    Button(result.undo == .working ? L10n.render("되돌리는 중") : L10n.render("되돌리기")) {
                        actions?.undo(operationID: result.operationID)
                    }.controlSize(.small).disabled(result.undo == .working)
                }
            }
            Text(result.undo?.failure ?? appliedLine(result)).font(HelperLook.caption).foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if let verification = result.verification { verificationLine(verification) }
        }
    }

    private func appliedLine(_ result: HelperAppliedResult) -> String {
        let time = HelperWords.time(result.at)
        guard let detail = result.detail else { return time }
        return "\(time), \(detail)"
    }

    @ViewBuilder private func verificationLine(_ verification: HelperVerification) -> some View {
        switch verification {
        case .checking:
            HStack(spacing: RelayMetrics.Spacing.xs) {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16)
                Text(L10n.render("되는지 확인하는 중")).font(HelperLook.caption).foregroundStyle(.secondary)
            }
        case .resolved:
            Label(L10n.render("해결됐어요"), systemImage: "checkmark").font(HelperLook.captionStrong).foregroundStyle(
                HelperLook.success)
        case .notYet:
            HStack(spacing: RelayMetrics.Spacing.m) {
                Text(L10n.render("아직 안 돼요")).font(HelperLook.captionStrong)
                HelperLinkButton(title: L10n.render("다시 묻기"), ink: ink) {
                    actions?.ask(L10n.render("바꿨는데 아직 안 돼요"), purpose: .whyNot)
                }
            }
        }
    }

    private func undone(_ at: Date) -> some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            Image(systemName: "arrow.uturn.backward.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(L10n.render("\(proposal.title), 되돌렸어요")).fontWeight(.semibold)
                Text(HelperWords.time(at)).font(HelperLook.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

struct HelperWebSourceRow: View {
    let source: HelperWebSourceItem
    let ink: Color
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                Text(source.title).font(HelperLook.captionStrong).foregroundStyle(ink).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if source.title != source.host {
                    Text(source.host).font(HelperLook.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(source.url.absoluteString)
        .accessibilityLabel(source.title == source.host ? source.title : "\(source.title), \(source.host)")
        .accessibilityAddTraits(.isLink)
        .accessibilityHint(L10n.render("브라우저에서 열어요"))
    }
}

struct HelperLinkButton: View {
    let title: String
    let ink: Color
    let action: () -> Void
    var body: some View {
        Button(title, action: action)
            .buttonStyle(RelayActionButtonStyle()).fixedSize()
    }
}

struct HelperRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { HelperRowBody(configuration: configuration) }
}

private struct HelperRowBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.1 : hovered && enabled ? 0.06 : 0))
            )
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovered = $0 }
    }
}

struct HelperIconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: RelayMetrics.Size.symbolSmall, weight: .medium))
                .frame(width: 28, height: 28)
                .background(HelperLook.fill2, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct HelperFlowLayout: Layout {
    var spacing: CGFloat = RelayMetrics.Spacing.m
    var trailing = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        var row: [(view: LayoutSubview, x: CGFloat, size: CGSize)] = []
        func placeRow() {
            let shift = trailing ? bounds.maxX - (x - spacing) : 0
            for item in row {
                item.view.place(at: CGPoint(x: item.x + shift, y: y), proposal: ProposedViewSize(item.size))
            }
            row = []
        }
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let fitted = CGSize(width: min(size.width, bounds.width), height: size.height)
            if x > bounds.minX && x + fitted.width > bounds.maxX {
                placeRow()
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            row.append((subview, x, fitted))
            x += fitted.width + spacing
            rowHeight = max(rowHeight, fitted.height)
        }
        placeRow()
    }
}
