import AndroidRelayCore
import SwiftUI

struct HelperAuthorityState: Equatable, Sendable {
    enum Approval: String, Sendable, CaseIterable { case askEachTime, judge }
    var loaded = false
    var fullAuthority = false
    var shellEnabled = false
    var approval: Approval = .askEachTime
    var judgeModelID: String?
    var judgeEffort: HelperEffort?
    var resetNoticePending = false

    var shellOn: Bool { fullAuthority && shellEnabled }
}

struct HelperJudgeChoice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let efforts: [HelperEffort]
    let defaultEffort: HelperEffort?
}

struct HelperGrantRow: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let device: String
    let target: String?
    let createdAt: Date?
    let usable: Bool
}

enum HelperCommandKind: String, Sendable { case read, connectivity, mutation, unverified }

struct HelperJudgeNote: Equatable, Sendable {
    enum Risk: String, Sendable { case low, medium, high, critical }
    let what: String
    let reads: String
    let changes: String
    let undo: String
    let connects: String
    let risk: Risk
    let why: String
}

struct HelperCommandCard: Equatable, Sendable {
    enum Decision: String, Sendable { case allow, ask, refuse }
    let id: String
    let command: String
    let executionCommand: String?
    let kind: HelperCommandKind
    let reason: HelperMaskedText
    let expected: HelperMaskedText
    let target: String?
    let timeoutSeconds: Int64
    let rememberable: Bool
    let judge: HelperJudgeNote?
    let decision: Decision?
    let judgeName: String?
}

struct HelperPauseCard: Equatable, Sendable {
    enum Kind: Sendable { case request, change, command }
    let id: String
    let kind: Kind
    let used: Int64
    let reserved: Int64
    let allowance: Int64
    let nextAllowance: Int64
    let spent: Decimal
    let held: Decimal
}

struct HelperRunStepRow: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case change, command, restore }
    enum State: Sendable {
        case refused, expired, prepared, cancelledBeforeStart, running, timedOut, cleaning, finished, unknown, failed
    }
    enum Approver: Sendable { case owner, standingGrant, judge }
    let id: String
    let kind: Kind
    let state: State
    let title: String
    let commandKind: HelperCommandKind?
    let approver: Approver?
    let judge: HelperJudgeNote?
    let undoAvailable: Bool
    var phoneChanged = false
}

enum HelperUndoState: Equatable, Sendable {
    case working
    case done(reverted: Int, failed: Int)
    case failed
}

struct HelperRunView: Equatable, Sendable {
    enum State: String, Sendable { case running, waitingApproval, waitingAllowance, waitingLonger, closing, closed }
    var state: State
    var endReason: String?
    var steps: [HelperRunStepRow]
    var judgeReviewing = false
    var command: HelperCommandCard?
    var pause: HelperPauseCard?
    var undoHere = false
    var undo: HelperUndoState?

    var canUndo: Bool { steps.contains { $0.kind == .change && $0.undoAvailable } }
    var ranCommands: Bool { steps.contains { $0.kind == .command } }
    var waits: Bool { judgeReviewing || command != nil || pause != nil }
    var isEmpty: Bool { steps.isEmpty && !waits && HelperAuthorityWords.endNote(endReason) == nil }

    var settled: HelperRunView {
        var copy = self
        copy.judgeReviewing = false
        copy.command = nil
        copy.pause = nil
        copy.undoHere = false
        return copy
    }
}

struct HelperUsagePart: Equatable, Sendable {
    enum Purpose: Sendable { case helper, judge }
    let purpose: Purpose
    let attempts: Int
    let cost: Decimal
    let settled: Bool
    let inputTokens: Int
    let cachedTokens: Int
    let outputTokens: Int
}

extension HelperEngineMapping {
    static func authority(_ value: HelperLocalAuthority?) -> HelperAuthorityState {
        guard let value else { return HelperAuthorityState() }
        return HelperAuthorityState(
            loaded: true, fullAuthority: value.fullAuthority, shellEnabled: value.shellEnabled,
            approval: value.approvalMode == .judge ? .judge : .askEachTime, judgeModelID: value.judgeModel,
            judgeEffort: value.judgeEffort.flatMap(HelperEffort.init(rawValue:)),
            resetNoticePending: value.resetNoticePending)
    }

    static func judgeChoices(_ catalog: HelperJSON, planRows: [HelperJSON] = []) -> [HelperJudgeChoice] {
        let rows = catalog["models"].array ?? []
        return models(catalog, costs: [:]).map { option in
            let row = rows.first { $0["id"].string == option.id } ?? .null
            let plan = option.onPlan ? planRows.first { $0["id"].string == option.id } : nil
            let offered = efforts(of: plan ?? row)
            let key = option.planOnly || plan == nil ? [] : efforts(of: row)
            let preferred = plan?["defaultEffort"].string ?? row["defaultEffort"].string
            return HelperJudgeChoice(
                id: option.id, name: option.name,
                efforts: HelperEffort.allCases.filter { offered.contains($0) || key.contains($0) },
                defaultEffort: preferred.flatMap(HelperEffort.init(rawValue:)))
        }
    }

    static func judgeEffort(for choice: HelperJudgeChoice, keeping current: HelperEffort?) -> HelperEffort? {
        if let current, choice.efforts.contains(current) { return current }
        if let preferred = choice.defaultEffort, choice.efforts.contains(preferred) { return preferred }
        if choice.efforts.contains(.medium) { return .medium }
        return choice.efforts.first
    }

    static func grants(_ items: [HelperGrantListItem]) -> [HelperGrantRow] {
        items.filter { $0.grant.revokedAtUtcMs == nil }.map { item in
            HelperGrantRow(
                id: item.grant.grantID, label: item.grant.redactedLabel,
                device: L10n.text(item.display.redactedDeviceLabel),
                target: item.display.redactedTargetLabel,
                createdAt: item.grant.createdAtUtcMs > 0
                    ? Date(timeIntervalSince1970: Double(item.grant.createdAtUtcMs) / 1000) : nil,
                usable: item.matchesCurrentPolicies)
        }
    }

    static func judgeName(model: String?, effort: String?) -> String? {
        guard let model else { return nil }
        guard let effort = effort.flatMap(HelperEffort.init(rawValue:)) else { return modelName(model) }
        return modelName(model) + ", " + HelperWords.effort(effort)
    }

    static func judgeNote(_ value: HelperJudgeExplanation) -> HelperJudgeNote {
        HelperJudgeNote(
            what: value.what, reads: value.reads, changes: value.changes, undo: value.undo, connects: value.connects,
            risk: HelperJudgeNote.Risk(rawValue: value.risk.rawValue) ?? .high, why: value.why)
    }

    static func command(_ value: HelperPendingShellApproval?) -> HelperCommandCard? {
        guard let value else { return nil }
        return HelperCommandCard(
            id: value.id, command: value.command,
            executionCommand: value.executionCommand.flatMap { $0 == value.command ? nil : $0 },
            kind: HelperCommandKind(rawValue: value.classification.rawValue) ?? .unverified,
            reason: .parse(value.maskedReason), expected: .parse(value.maskedExpected),
            target: value.connectionTarget.map(L10n.text),
            timeoutSeconds: max(1, (value.timeoutMs + 999) / 1000), rememberable: value.grantEligible,
            judge: value.explanation.map(judgeNote),
            decision: value.judgeDecision.flatMap { HelperCommandCard.Decision(rawValue: $0.rawValue) },
            judgeName: judgeName(model: value.judgeModel, effort: value.judgeEffort))
    }

    static func pause(_ value: HelperPendingRunAllowance?) -> HelperPauseCard? {
        guard let value else { return nil }
        let kind: HelperPauseCard.Kind
        switch value.kind {
        case .request: kind = .request
        case .mutation, .restore: kind = .change
        case .shell: kind = .command
        }
        return HelperPauseCard(
            id: value.id, kind: kind, used: value.used, reserved: value.reserved, allowance: value.allowance,
            nextAllowance: value.nextAllowance, spent: dollars(value.spentNanoUSD), held: dollars(value.reservedNanoUSD)
        )
    }

    static func runSteps(_ steps: [HelperRunStep]) -> [HelperRunStepRow] {
        steps.compactMap { step in
            let kind: HelperRunStepRow.Kind
            switch step.kind {
            case .request: return nil
            case .mutation: kind = .change
            case .shell: kind = .command
            case .restore: kind = .restore
            }
            let state: HelperRunStepRow.State
            switch step.state {
            case .waitingApproval, .waitingAllowance: return nil
            case .refused: state = .refused
            case .expired: state = .expired
            case .prepared: state = .prepared
            case .cancelledBeforeStart: state = .cancelledBeforeStart
            case .running: state = .running
            case .timedOut: state = .timedOut
            case .cleaning: state = .cleaning
            case .finished: state = .finished
            case .unknown: state = .unknown
            case .failed: state = .failed
            }
            let action = step.receipt["actionID"].string
            let title: String
            switch kind {
            case .change: title = action.map(HelperActionWords.title) ?? step.label ?? L10n.render("설정 변경")
            case .command: title = step.label ?? L10n.render("명령")
            case .restore:
                title =
                    action.map { L10n.render("\(HelperActionWords.title($0)) 되돌리기") } ?? step.label
                    ?? L10n.render("되돌리기")
            }
            let approver: HelperRunStepRow.Approver?
            switch step.approvedBy {
            case "owner": approver = .owner
            case "standingGrant": approver = .standingGrant
            case "judge": approver = .judge
            default: approver = nil
            }
            return HelperRunStepRow(
                id: step.id, kind: kind, state: state, title: title,
                commandKind: step.classification.flatMap(HelperCommandKind.init(rawValue:)), approver: approver,
                judge: step.explanation.map(judgeNote), undoAvailable: kind == .change && step.undoAvailable,
                phoneChanged: kind == .command && step.receipt["errorCode"].string == HelperError.peerRouteLost.rawValue
            )
        }
    }

    static func run(
        state: String?, endReason: String?, steps: [HelperRunStep], command: HelperPendingShellApproval?,
        reviewing: Bool, pause: HelperPendingRunAllowance?
    ) -> HelperRunView {
        let card = self.command(command)
        return HelperRunView(
            state: state.flatMap(HelperRunView.State.init(rawValue:)) ?? (card != nil ? .waitingApproval : .running),
            endReason: endReason, steps: runSteps(steps), judgeReviewing: reviewing && card == nil, command: card,
            pause: self.pause(pause))
    }

    static func usageParts(_ row: HelperJSON) -> [HelperUsagePart] {
        let byPurpose = row["usageByPurpose"]
        guard byPurpose != .null else { return [] }
        func count(_ value: HelperJSON) -> Int { Int(value.int ?? value.string.flatMap { Int64($0) } ?? 0) }
        return [("helper", HelperUsagePart.Purpose.helper), ("judge", .judge)].compactMap { key, purpose in
            let part = byPurpose[key]
            guard part != .null else { return nil }
            let attempts = count(part["attempts"])
            if purpose == .judge && attempts == 0 { return nil }
            let usage = part["usage"]
            return HelperUsagePart(
                purpose: purpose, attempts: attempts,
                cost: dollars(part["chargedNanoUSD"]) + dollars(part["reservedNanoUSD"]),
                settled: part["usageKnown"].bool == true,
                inputTokens: count(usage["input"]), cachedTokens: count(usage["cached"]),
                outputTokens: count(usage["output"]))
        }
    }
}

enum HelperAuthorityWords {
    static func modeDetail(_ mode: HelperApplyChoice) -> String {
        switch mode {
        case .proposeOnly: L10n.render("도우미는 바꿀 것을 제안만 하고, 적용은 내가 해요.")
        case .autoApply: L10n.render("자동 적용을 고르면 허용 목록의 설정만 바로 바꿔요.")
        case .fullAuthority:
            L10n.render("전권을 켜면 도우미가 이 Mac에서 진단과 허용된 변경을 여러 단계로 이어서 할 수 있어요. 중단하거나 전권을 끄면 새 작업은 시작하지 않아요.")
        }
    }

    static var scopeNote: String { L10n.render("제안만과 자동 적용은 폰과 같이 바뀌어요. 전권과 셸은 이 Mac에만 적용돼요.") }
    static var resetTitle: String { L10n.render("권한 설정을 처음 상태로 돌렸어요") }
    static var resetDetail: String { L10n.render("저장된 권한 설정을 읽지 못해 전권과 셸을 끄고 다시 묻지 않는 명령도 지웠어요. 필요하면 다시 켜 주세요.") }
    static var shellTitle: String { L10n.render("셸로 명령 실행") }
    static var shellDetail: String {
        L10n.render("셸을 켜면 도우미가 이 Mac에서 명령을 실행할 수 있어요. 실행 전 승인 방식에 따라 직접 묻거나 선택한 판정 모델이 판단해요.")
    }
    static var shellNeedsAuthority: String { L10n.render("전권을 고르면 켤 수 있어요.") }
    static var approvalDetail: String {
        L10n.render(
            "매번 묻기는 명령마다 내가 실행을 결정해요. 판정 모델은 내가 고른 별도 모델이 허용, 직접 묻기, 거절 중 하나를 결정해요. 판정 요청이 실패하면 자동 실행하지 않고 나에게 물어요.")
    }
    static var judgeFirst: String { L10n.render("판정 모델을 먼저 고르면 판정 모델 방식을 쓸 수 있어요.") }
    static var judgeUnavailable: String { L10n.render("고른 판정 모델을 지금 쓸 수 없어요. 다른 모델을 골라 주세요.") }
    static var contentRule: String {
        L10n.render("앱이 알아본 문자와 알림의 내용, 사진 자체와 사진에서 읽은 글자는 모델에 보내지 않아요. 질문에 내가 직접 첨부한 항목은 예외예요.")
    }
    static var grantsRule: String { L10n.render("저장한 승인은 실행을 중지해도 남아요. 여기에서 한 건씩 또는 모두 지울 수 있어요.") }
    static var recordRule: String {
        L10n.render("명령 원문은 대기가 끝나거나 앱이 닫히면 보관하지 않아요. 무엇을 했는지에 대한 가린 요약, 승인 주체, 판정 이유와 결과 상태는 남아요.")
    }
    static var changeFailed: String { L10n.render("설정을 바꾸지 못했어요. 다시 해 주세요.") }

    static func approval(_ approval: HelperAuthorityState.Approval) -> String {
        approval == .askEachTime ? L10n.render("매번 묻기") : L10n.render("판정 모델")
    }

    static func judgeDetail(_ approval: HelperAuthorityState.Approval) -> String {
        approval == .askEachTime
            ? L10n.render("고르면 명령을 묻는 카드에 판정 모델의 의견이 함께 나와요.")
            : L10n.render("이 모델이 명령마다 허용, 직접 묻기, 거절을 정해요.")
    }

    static func kind(_ kind: HelperCommandKind) -> String {
        switch kind {
        case .read: L10n.render("읽기만")
        case .connectivity: L10n.render("연결 확인")
        case .mutation: L10n.render("바꿈")
        case .unverified: L10n.render("확인 안 된 명령")
        }
    }

    static func risk(_ risk: HelperJudgeNote.Risk) -> String {
        switch risk {
        case .low: L10n.render("위험 낮음")
        case .medium: L10n.render("위험 보통")
        case .high: L10n.render("위험 높음")
        case .critical: L10n.render("위험 매우 높음")
        }
    }

    static func decision(_ decision: HelperCommandCard.Decision) -> String {
        switch decision {
        case .allow: L10n.render("판정 모델은 실행해도 된다고 했어요")
        case .ask: L10n.render("판정 모델이 나에게 물어보라고 했어요")
        case .refuse: L10n.render("판정 모델은 실행하지 말라고 했어요")
        }
    }

    static func state(_ state: HelperRunStepRow.State) -> String {
        switch state {
        case .refused: L10n.render("거절됨")
        case .expired: L10n.render("실행하지 않음")
        case .prepared: L10n.render("준비됨")
        case .cancelledBeforeStart: L10n.render("시작 전에 멈춤")
        case .running: L10n.render("실행 중")
        case .timedOut: L10n.render("시간 초과로 멈춤")
        case .cleaning: L10n.render("멈춘 뒤 정리 중")
        case .finished: L10n.render("끝남")
        case .unknown: L10n.render("결과를 알 수 없음")
        case .failed: L10n.render("실패")
        }
    }

    static func approver(_ approver: HelperRunStepRow.Approver) -> String {
        switch approver {
        case .owner: L10n.render("내가 허락함")
        case .standingGrant: L10n.render("다시 묻지 않기로 허락됨")
        case .judge: L10n.render("판정 모델이 허용함")
        }
    }

    static var timedOut: String { L10n.render("이 명령은 요청한 시간 안에 끝나지 않아 중단했어요. 나온 결과까지 도우미에게 전달하고 질문은 계속했어요.") }

    static var phoneChanged: String { L10n.render("폰 연결이 바뀌어 실행하지 않았어요.") }

    static func endNote(_ reason: String?) -> String? {
        switch reason {
        case "appRestart": L10n.render("앱이 다시 시작되어 기다리던 명령은 실행하지 않았어요. 이 대화에서 다시 요청할 수 있어요.")
        case "authorityChanged": L10n.render("권한 설정이 바뀌어 기다리던 작업을 멈췄어요.")
        case "signedOut": L10n.render("로그아웃해서 기다리던 작업을 멈췄어요.")
        case "keyRemoved": L10n.render("API 키를 지워서 기다리던 작업을 멈췄어요.")
        case "pairingChanged": L10n.render("연결된 기기가 바뀌어 기다리던 작업을 멈췄어요.")
        case "questionLimit": L10n.render("남은 질문당 한도로는 다음 요청을 보낼 수 없어 멈췄어요")
        case "monthlyLimit": L10n.render("이번 달 한도에 닿아 멈췄어요")
        case "inputLimit": L10n.render("보낼 내용이 너무 커서 보내지 않았어요")
        case "responseTooLarge": L10n.render("받은 답이 너무 커서 보여 주지 않았어요")
        default: nil
        }
    }

    static func pauseUsed(_ card: HelperPauseCard) -> String {
        switch card.kind {
        case .request: L10n.render("모델 요청 \(card.used)번")
        case .change: L10n.render("설정 변경 \(card.used)번")
        case .command: L10n.render("명령 실행 \(card.used)번")
        }
    }

    static func pauseNext(_ card: HelperPauseCard) -> String { L10n.render("계속하면 \(card.nextAllowance)번까지 해요") }

    static func pauseSpend(_ card: HelperPauseCard) -> String? {
        guard card.spent + card.held > 0 else { return nil }
        if card.held > 0 {
            return L10n.render("지금까지 \(HelperWords.money(card.spent)), \(HelperWords.pending(card.held))")
        }
        return L10n.render("지금까지 \(HelperWords.money(card.spent))")
    }

    static func undoResult(_ state: HelperUndoState) -> String? {
        switch state {
        case .working: nil
        case .done(let reverted, let failed) where reverted + failed == 0: L10n.render("되돌릴 것이 없어요")
        case .done(let reverted, 0): L10n.render("\(reverted)개를 되돌렸어요")
        case .done(0, let failed): L10n.render("\(failed)개를 되돌리지 못했어요")
        case .done(let reverted, let failed): L10n.render("\(reverted)개를 되돌리고 \(failed)개는 되돌리지 못했어요")
        case .failed: L10n.render("되돌리지 못했어요. 바꾼 기록에서 하나씩 되돌릴 수 있어요.")
        }
    }

    static func undoFailed(_ state: HelperUndoState) -> Bool {
        switch state {
        case .done(_, let failed): failed > 0
        case .failed: true
        case .working: false
        }
    }

    static func usagePurpose(_ purpose: HelperUsagePart.Purpose) -> String {
        purpose == .helper ? L10n.render("도우미") : L10n.render("명령 판정")
    }

    static func grantsCount(_ count: Int) -> String { count == 0 ? L10n.render("없음") : L10n.render("\(count)개") }

    static func grantLine(_ row: HelperGrantRow) -> String {
        var parts = [row.device]
        if let target = row.target, !target.isEmpty { parts.append(target) }
        if let created = row.createdAt { parts.append(L10n.render("\(HelperWords.dayAndTime(created))에 만듦")) }
        return parts.joined(separator: ", ")
    }
}

struct HelperShellSettingsSection: View {
    @ObservedObject var model: HelperScreenModel
    let ink: Color

    private var authority: HelperAuthorityState { model.authority }
    private var fullAuthority: Bool { model.settings.applyMode == .fullAuthority }
    private var judge: HelperJudgeChoice? { model.judgeChoices.first { $0.id == authority.judgeModelID } }

    var body: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { authority.shellEnabled && fullAuthority }, set: { model.actions?.setShellEnabled($0) })
            ) {
                SettingsExplanation(
                    title: HelperAuthorityWords.shellTitle,
                    detail: fullAuthority ? HelperAuthorityWords.shellDetail : HelperAuthorityWords.shellNeedsAuthority)
            }
            .disabled(!fullAuthority || !authority.loaded)
            .settingsSearchTarget("helper-shell")
            if authority.shellOn {
                LabeledContent(L10n.render("승인 방식")) {
                    Picker(L10n.render("승인 방식"), selection: Binding(get: { authority.approval }, set: { choose($0) })) {
                        ForEach(HelperAuthorityState.Approval.allCases, id: \.self) { approval in
                            Text(HelperAuthorityWords.approval(approval)).tag(approval)
                                .selectionDisabled(approval == .judge && judge == nil && authority.approval != .judge)
                        }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                SettingsExplanation(title: "", detail: HelperAuthorityWords.approvalDetail)
                if authority.judgeModelID == nil {
                    Text(HelperAuthorityWords.judgeFirst).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent {
                    Picker(
                        L10n.render("판정 모델"),
                        selection: Binding(get: { authority.judgeModelID ?? "" }, set: chooseJudge)
                    ) {
                        Text(L10n.render("고르지 않음")).tag("")
                        if let id = authority.judgeModelID, judge == nil {
                            Text(HelperEngineMapping.modelName(id)).tag(id)
                        }
                        ForEach(model.judgeChoices) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                } label: {
                    SettingsExplanation(
                        title: L10n.render("판정 모델"), detail: HelperAuthorityWords.judgeDetail(authority.approval))
                }
                if authority.judgeModelID != nil && judge == nil {
                    Label(HelperAuthorityWords.judgeUnavailable, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(
                            horizontal: false, vertical: true)
                }
                if let judge, let effort = HelperEngineMapping.judgeEffort(for: judge, keeping: authority.judgeEffort) {
                    LabeledContent(L10n.render("판정 모델 추론")) {
                        Picker(
                            L10n.render("판정 모델 추론"),
                            selection: Binding(
                                get: { effort },
                                set: { model.actions?.setJudge(model: judge.id, effort: $0) })
                        ) {
                            ForEach(judge.efforts) { Text(HelperWords.effort($0)).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            Button {
                model.settingsRoute = .grants
            } label: {
                HStack {
                    Text(L10n.render("다시 묻지 않는 명령"))
                    Spacer(minLength: 0)
                    Text(HelperAuthorityWords.grantsCount(model.grants.count)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .settingsSearchTarget("helper-grants")
        } header: {
            Text(L10n.render("셸"))
        } footer: {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                if model.authorityProblem == .settings {
                    Text(HelperAuthorityWords.changeFailed).foregroundStyle(RelayStatusColor.warning)
                }
                Text(HelperAuthorityWords.contentRule).foregroundStyle(.secondary)
            }
            .font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choose(_ approval: HelperAuthorityState.Approval) {
        if approval == .judge && judge == nil { return }
        model.actions?.setApprovalMode(approval)
    }

    private func chooseJudge(_ id: String) {
        guard !id.isEmpty, let choice = model.judgeChoices.first(where: { $0.id == id }) else {
            if id.isEmpty { model.actions?.setJudge(model: nil, effort: nil) }
            return
        }
        model.actions?.setJudge(
            model: id, effort: HelperEngineMapping.judgeEffort(for: choice, keeping: authority.judgeEffort))
    }
}

struct HelperAuthorityResetRow: View {
    @ObservedObject var model: HelperScreenModel

    var body: some View {
        if model.authority.resetNoticePending {
            SettingsAdaptiveRow {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                        .accessibilityHidden(true)
                    SettingsExplanation(
                        title: HelperAuthorityWords.resetTitle, detail: HelperAuthorityWords.resetDetail)
                }
            } trailing: {
                Button(L10n.render("확인")) { model.actions?.acknowledgeAuthorityReset() }
            }
        }
    }
}

struct HelperGrantsList: View {
    @ObservedObject var model: HelperScreenModel
    @State private var confirmAll = false

    var body: some View {
        Form {
            Section {
                if model.grants.isEmpty {
                    Text(L10n.render("다시 묻지 않는 명령이 없어요")).foregroundStyle(.secondary)
                }
                ForEach(model.grants) { row in
                    HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                            Text(row.label).font(HelperLook.mono).foregroundStyle(
                                row.usable ? Color.primary : Color.secondary
                            )
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            Text(HelperAuthorityWords.grantLine(row)).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !row.usable {
                                Text(L10n.render("지금 규칙과 맞지 않아 쓰지 않아요")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Button(L10n.render("지우기")) { model.actions?.revokeGrant(row.id) }
                            .accessibilityLabel(L10n.render("\(row.label) 지우기"))
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    if model.authorityProblem == .grants {
                        Text(HelperAuthorityWords.changeFailed).foregroundStyle(RelayStatusColor.warning)
                    }
                    Text(HelperAuthorityWords.grantsRule).foregroundStyle(.secondary)
                }
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if !model.grants.isEmpty {
                Section {
                    Button(L10n.render("모두 지우기"), role: .destructive) { confirmAll = true }
                        .settingsTrailing()
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(L10n.render("다시 묻지 않는 명령을 모두 지울까요?"), isPresented: $confirmAll) {
            Button(L10n.render("모두 지우기"), role: .destructive) { model.actions?.revokeAllGrants() }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("지운 뒤에는 같은 명령도 다시 물어요."))
        }
    }
}

struct HelperRunSection: View {
    let turnID: String
    let run: HelperRunView
    let ink: Color
    let actions: HelperScreenActions?
    let working: Bool
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            if !run.steps.isEmpty {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    if working {
                        Text(L10n.render("한 일")).font(HelperLook.captionStrong).foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        HelperDisclosureButton(title: L10n.render("한 일 \(run.steps.count)개"), open: $open, ink: ink)
                    }
                    if working || open {
                        ForEach(run.steps) { HelperRunStepLine(step: $0, ink: ink) }
                    }
                }
                .help(HelperAuthorityWords.recordRule)
            }
            if run.judgeReviewing { reviewing }
            if let command = run.command { HelperCommandCardView(card: command, ink: ink, actions: actions) }
            if let pause = run.pause { HelperPauseCardView(card: pause, actions: actions) }
            if let note = HelperAuthorityWords.endNote(run.endReason), run.state == .closed {
                Label(note, systemImage: "info.circle").font(HelperLook.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if run.undoHere && (run.canUndo || run.undo != nil) { undo }
        }
    }

    private var reviewing: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(L10n.render("판정 모델이 이 명령을 살펴보고 있어요"))
                Text(L10n.render("끝나지 않거나 판정 경로에 문제가 생기면 자동 실행하지 않고 나에게 물어요."))
                    .font(HelperLook.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.render("중단")) { actions?.stop() }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var undo: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if run.undo == .working {
                    ProgressView().controlSize(.small)
                    Text(L10n.render("되돌리는 중")).font(HelperLook.caption).foregroundStyle(.secondary)
                } else if run.canUndo {
                    HelperLinkButton(title: L10n.render("이 질문이 바꾼 것 되돌리기"), ink: ink) {
                        actions?.undoQuestion(turnID: turnID)
                    }
                }
            }
            if let state = run.undo, let line = HelperAuthorityWords.undoResult(state) {
                Text(line).font(HelperLook.caption)
                    .foregroundStyle(
                        HelperAuthorityWords.undoFailed(state) ? RelayStatusColor.warning : Color.secondary
                    )
                    .fixedSize(horizontal: false, vertical: true)
            }
            if run.ranCommands && run.canUndo {
                Text(L10n.render("셸 명령으로 바뀐 것은 되돌리지 않아요.")).font(HelperLook.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct HelperRunStepLine: View {
    let step: HelperRunStepRow
    let ink: Color
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                icon.frame(width: 16)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Text(step.title).font(step.kind == .command ? HelperLook.mono : .body).fixedSize(
                        horizontal: false, vertical: true)
                    Text(detail).font(HelperLook.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                    if step.state == .timedOut {
                        Text(HelperAuthorityWords.timedOut).font(HelperLook.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if step.phoneChanged {
                        Text(HelperAuthorityWords.phoneChanged).font(HelperLook.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if step.judge != nil {
                        HelperDisclosureButton(title: L10n.render("판정 모델의 의견"), open: $open, ink: ink)
                    }
                }
            }
            if open, let note = step.judge {
                HelperJudgeNoteView(note: note, judgeName: nil, decision: nil).padding(
                    .leading, RelayMetrics.Spacing.xxxl)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var detail: String {
        var parts = [HelperAuthorityWords.state(step.state)]
        if let kind = step.commandKind { parts.append(HelperAuthorityWords.kind(kind)) }
        if let approver = step.approver { parts.append(HelperAuthorityWords.approver(approver)) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var icon: some View {
        switch step.state {
        case .running, .cleaning, .prepared: ProgressView().controlSize(.small).scaleEffect(0.6)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
        case .timedOut: Image(systemName: "clock").foregroundStyle(.secondary)
        case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(RelayStatusColor.warning)
        case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(RelayStatusColor.warning)
        case .refused, .expired, .cancelledBeforeStart: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

struct HelperJudgeNoteView: View {
    let note: HelperJudgeNote
    let judgeName: String?
    let decision: HelperCommandCard.Decision?

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Text(HelperAuthorityWords.risk(note.risk)).font(HelperLook.captionStrong)
                    .foregroundStyle(
                        note.risk == .high || note.risk == .critical ? RelayStatusColor.warning : Color.primary)
                if let judgeName { Text(judgeName).font(HelperLook.caption).foregroundStyle(.secondary) }
            }
            if let decision { Text(HelperAuthorityWords.decision(decision)).font(HelperLook.caption) }
            Grid(
                alignment: .leadingFirstTextBaseline, horizontalSpacing: RelayMetrics.Spacing.m,
                verticalSpacing: RelayMetrics.Spacing.xs
            ) {
                line(L10n.render("하는 일"), note.what)
                line(L10n.render("읽는 것"), note.reads)
                line(L10n.render("바꾸는 것"), note.changes)
                line(L10n.render("되돌리기"), note.undo)
                line(L10n.render("연결 대상"), note.connects)
                line(L10n.render("이유"), note.why)
            }
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HelperLook.fill2, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
        .textSelection(.enabled)
    }

    @ViewBuilder private func line(_ name: String, _ value: String) -> some View {
        if !value.isEmpty {
            GridRow {
                Text(name).font(HelperLook.caption).foregroundStyle(.secondary)
                Text(value).font(HelperLook.caption).fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct HelperCommandCardView: View {
    let card: HelperCommandCard
    let ink: Color
    let actions: HelperScreenActions?
    @State private var remember = false
    @State private var showExecution = false
    @State private var deciding = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Label(L10n.render("이 명령을 실행할까요?"), systemImage: "terminal").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text(HelperAuthorityWords.kind(card.kind)).font(HelperLook.captionStrong)
                    .foregroundStyle(
                        card.kind == .read || card.kind == .connectivity ? Color.secondary : RelayStatusColor.warning)
            }
            Text(L10n.render("명령 결과를 AI 서비스에 보내요.")).font(HelperLook.caption).foregroundStyle(.secondary)
            Text(card.command).font(HelperLook.mono).textSelection(.enabled).fixedSize(
                horizontal: false, vertical: true
            )
            .padding(RelayMetrics.Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
            .background(HelperLook.fill2, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
            .accessibilityLabel(L10n.render("명령: \(card.command)"))
            if let execution = card.executionCommand {
                HelperDisclosureButton(title: L10n.render("실제로 실행할 형태"), open: $showExecution, ink: ink)
                if showExecution {
                    Text(execution).font(HelperLook.mono).textSelection(.enabled).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .padding(RelayMetrics.Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
                    .background(HelperLook.fill2, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                }
            }
            Grid(
                alignment: .leadingFirstTextBaseline, horizontalSpacing: RelayMetrics.Spacing.m,
                verticalSpacing: RelayMetrics.Spacing.m
            ) {
                fact(L10n.render("도우미가 말한 목적"), masked: card.reason)
                fact(L10n.render("도우미의 예상"), masked: card.expected)
                if let target = card.target { fact(L10n.render("연결 대상"), text: target) }
                fact(L10n.render("시간 상한"), text: L10n.render("최대 \(card.timeoutSeconds)초"))
            }
            if let note = card.judge {
                HelperLabeledGroup(label: L10n.render("판정 모델의 의견")) {
                    HelperJudgeNoteView(note: note, judgeName: card.judgeName, decision: card.decision)
                }
            } else if card.judgeName != nil {
                Text(L10n.render("판정 모델의 의견 없이 물어요.")).font(HelperLook.caption).foregroundStyle(.secondary)
            }
            if card.kind == .mutation || card.kind == .unverified {
                Text(L10n.render("앱이 이 명령의 변경을 되돌릴 수 없어요.")).font(HelperLook.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if card.rememberable {
                Toggle(isOn: $remember) {
                    SettingsExplanation(
                        title: L10n.render("다시 묻지 않기"),
                        detail: L10n.render("같은 기기의 같은 읽기나 연결 확인만 허용해요. 중지해도 승인은 남고 설정에서 지울 수 있어요."))
                }
                .toggleStyle(.checkbox)
            }
            HStack(spacing: RelayMetrics.Spacing.m) {
                Spacer(minLength: 0)
                Button(L10n.render("안 함")) { decide { actions?.declineCommand(card.id) } }
                Button(L10n.render("실행")) {
                    decide { actions?.approveCommand(card.id, remember: card.rememberable && remember) }
                }
                .buttonStyle(RelayActionButtonStyle(prominent: true))
            }
            .disabled(deciding)
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.render("이 명령을 실행할까요?"))
        .onChange(of: card.id) { _, _ in
            remember = false
            showExecution = false
            deciding = false
        }
    }

    private func decide(_ act: () -> Void) {
        guard !deciding else { return }
        deciding = true
        act()
    }

    private func fact(_ name: String, masked: HelperMaskedText) -> some View {
        GridRow {
            Text(name).font(HelperLook.caption).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            HelperMaskedTextView(text: masked).fixedSize(horizontal: false, vertical: true).frame(
                maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fact(_ name: String, text: String) -> some View {
        GridRow {
            Text(name).font(HelperLook.caption).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct HelperPauseCardView: View {
    let card: HelperPauseCard
    let actions: HelperScreenActions?
    @State private var deciding = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Label(L10n.render("여기까지 작업한 뒤 잠시 멈췄어요"), systemImage: "pause.circle").fontWeight(.semibold)
            Text(L10n.render("한 일과 사용량을 확인하고 같은 질문을 계속할 수 있어요.")).font(HelperLook.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(HelperAuthorityWords.pauseUsed(card))
                Text(HelperAuthorityWords.pauseNext(card)).foregroundStyle(.secondary)
                if let spend = HelperAuthorityWords.pauseSpend(card) { Text(spend).foregroundStyle(.secondary) }
            }
            .font(HelperLook.caption).monospacedDigit()
            HStack(spacing: RelayMetrics.Spacing.m) {
                Spacer(minLength: 0)
                Button(L10n.render("그만두기")) {
                    guard !deciding else { return }
                    deciding = true
                    actions?.stop()
                }
                Button(L10n.render("계속하기")) {
                    guard !deciding else { return }
                    deciding = true
                    actions?.continueRun(card.id)
                }
                .buttonStyle(RelayActionButtonStyle(prominent: true))
            }
            .disabled(deciding)
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
        .accessibilityElement(children: .contain)
        .onChange(of: card.id) { _, _ in deciding = false }
    }
}
