import AndroidRelayCore
import Combine
import Foundation

@MainActor final class DoppConversationLink: ObservableObject {
    @Published private(set) var device: String?
    private var cursor = UUID()
    private var transcript: (cursor: UUID, provider: String, working: Bool, data: Data)?
    private let accounts: AIConnections
    private let native: HelperScreenModel
    private var changes: Set<AnyCancellable> = []
    private var reminderQuestion: String?
    private var undoing: UUID?

    init(accounts: AIConnections, native: HelperScreenModel) {
        self.accounts = accounts
        self.native = native
    }

    func share(confirmed target: String, current: String?) -> Bool {
        guard target == current else { return false }
        share(with: target)
        return true
    }

    func share(with target: String?) {
        changes.removeAll()
        transcript = nil
        reminderQuestion = nil
        undoing = nil
        cursor = UUID()
        device = target
        guard target != nil else { return }
        let receipts = accounts.selected == nil ? native.$reminderReceipt : accounts.$reminderReceipt
        receipts.dropFirst().sink { [weak self] receipt in
            guard let self, reminderQuestion != nil else { return }
            if receipt == nil { reminderQuestion = nil }
            cursor = UUID()
        }.store(in: &changes)
        accounts.$selectedID.dropFirst().sink { [weak self] _ in self?.share(with: nil) }.store(in: &changes)
        if accounts.selected != nil {
            accounts.$conversationID.dropFirst().sink { [weak self] _ in self?.share(with: nil) }.store(in: &changes)
            accounts.$messages.dropFirst().sink { [weak self] _ in
                self?.reminderQuestion = nil
                self?.cursor = UUID()
            }.store(in: &changes)
            accounts.$context.dropFirst().sink { [weak self] _ in self?.cursor = UUID() }.store(in: &changes)
            accounts.$notice.removeDuplicates().dropFirst().sink { [weak self] _ in self?.cursor = UUID() }.store(
                in: &changes)
            accounts.$running.dropFirst().sink { [weak self] _ in self?.cursor = UUID() }.store(in: &changes)
            accounts.$accounts.dropFirst().sink { [weak self] _ in self?.cursor = UUID() }.store(in: &changes)
        } else {
            native.$turns.dropFirst().sink { [weak self] turns in
                guard let self else { return }
                if turns.isEmpty && !native.turns.isEmpty { share(with: nil) } else { cursor = UUID() }
            }.store(in: &changes)
            native.$settings.map(\.applyMode).removeDuplicates().dropFirst().sink { [weak self] _ in
                self?.cursor = UUID()
            }.store(in: &changes)
            native.$selectedModelID.removeDuplicates().dropFirst().sink { [weak self] _ in self?.cursor = UUID() }
                .store(in: &changes)
        }
    }

    func eraseConversations() async throws {
        guard let actions = native.actions else { throw HelperError.unavailable }
        try await actions.eraseConversations()
        share(with: nil)
        try accounts.eraseChat()
    }

    private func addReminder(_ request: DoppChatRequest, agent: DoppAgent) {
        if accounts.selected != nil {
            accounts.addReminder(request, agent: agent, for: device)
        } else {
            native.addReminder(request, agent: agent, for: device)
        }
        reminderQuestion = request.text
        cursor = UUID()
    }

    func answer(_ query: DoppChatQuery, device: String, agent: DoppAgent? = nil) throws -> DoppChatPage {
        guard self.device == device else { throw MacControlErrorCode.sharingOff }
        if let id = query.undo {
            let receipt = accounts.selected == nil ? native.reminderReceipt : accounts.reminderReceipt
            guard query.cursor == cursor, let agent, reminderQuestion != nil, receipt?.id == id,
                receipt?.device == device,
                undoing == nil
            else { throw MacControlErrorCode.stale }
            undoing = id
            cursor = UUID()
            Task { [weak self] in
                let result = await DoppChatShortcut.undo(id, agent: agent, for: device)
                guard let self, self.device == device, undoing == id else { return }
                undoing = nil
                if accounts.selected == nil {
                    if native.reminderReceipt?.id == id { native.reminderReceipt = result }
                } else if accounts.reminderReceipt?.id == id {
                    accounts.reminderReceipt = result
                }
            }
        }
        if let question = query.question {
            guard query.cursor == cursor else { throw MacControlErrorCode.stale }
            guard undoing == nil else { throw MacControlErrorCode.leaseBusy }
            if accounts.selected != nil {
                guard !accounts.running, accounts.reminderRequest == nil else { throw MacControlErrorCode.leaseBusy }
            } else {
                guard !native.isWorking, native.reminderRequest == nil, !native.attachmentsHoldSending,
                    native.attachments.isEmpty
                else { throw MacControlErrorCode.leaseBusy }
            }
            if let agent, let request = DoppChatShortcut.request(question, now: agent.clock()) {
                addReminder(request, agent: agent)
            } else if let account = accounts.selected {
                guard !account.model.isEmpty else { throw MacControlErrorCode.unsupported }
                reminderQuestion = nil
                accounts.send(question: question)
            } else {
                guard let actions = native.actions, native.block == nil else { throw MacControlErrorCode.unsupported }
                reminderQuestion = nil
                let draft = native.draft
                actions.ask(question, purpose: .free)
                if draft == question { native.draft = draft }
            }
        }
        let needsLines = query.cursor != cursor && (query.offset ?? 0) == 0
        var lines: [DoppChatLine] = []
        let provider: String
        var working: Bool
        if let selected = accounts.selected {
            provider = selected.title + "  /  " + selected.model
            working = accounts.running
            if needsLines {
                if !accounts.context.summary.isEmpty { lines.append(.init(.summary, accounts.context.summary)) }
                for row in accounts.messages.dropFirst(accounts.context.through) {
                    lines.append(.init(row.isUser ? .user : .assistant, row.text))
                }
                if let issue = accounts.notice { lines.append(.init(.status, issue)) }
            }
        } else {
            provider = native.doppRouteTitle + "  /  " + (native.selectedModelName ?? "Dopp") + "  /  " + modeName
            working = native.isWorking
            if needsLines {
                for turn in native.turns.suffix(16) {
                    lines.append(.init(.user, turn.question))
                    switch turn.body {
                    case .working:
                        if turn.run?.pause != nil || turn.run?.command != nil {
                            lines.append(.init(.status, L10n.render("Mac에서 계속할지 골라 주세요"), needsDecision: true))
                        }
                    case .failed(.stopped): lines.append(.init(.status, HelperWords.failure(.stopped).text))
                    case .failed: lines.append(.init(.status, L10n.render("답변을 받지 못했어요. Mac에서 연결과 사용 한도를 확인하세요.")))
                    case .answer(let answer):
                        let content =
                            [answer.summary] + answer.userSteps.map(\.text) + [answer.askBack].compactMap { $0 }
                        lines.append(.init(.assistant, content.filter { !$0.isEmpty }.joined(separator: "\n")))
                        if let interruption = answer.interruption, let text = HelperWords.interruption(interruption) {
                            lines.append(.init(.status, text))
                        }
                        for proposal in answer.proposals {
                            let status: String
                            switch proposal.state {
                            case .applied, .autoApplied: status = L10n.render("적용됨")
                            case .undone: status = L10n.render("실행 취소됨")
                            case .failed, .notAllowed: status = L10n.render("적용 안 됨")
                            case .applying: status = L10n.render("적용 중")
                            case .ready: status = L10n.render("제안")
                            }
                            lines.append(.init(.status, proposal.title + "  /  " + status))
                        }
                    }
                }
            }
        }
        if let reminderQuestion {
            let receipt = accounts.selected == nil ? native.reminderReceipt : accounts.reminderReceipt
            let needsAccess = receipt == nil && agent?.reminders.needsAccessDecision == true
            working = working || receipt == nil || undoing != nil
            if needsLines {
                lines.append(.init(.user, reminderQuestion))
                if let receipt {
                    lines.append(.init(.status, receipt.text, undo: undoing == nil ? receipt.id : nil))
                } else if needsAccess {
                    lines.append(.init(.status, L10n.render("Mac에서 미리 알림 접근을 허용해 주세요.")))
                }
            }
        }
        if let offset = query.offset, needsLines || offset > 0 {
            let limit = PathManager.directPayloadLimit / 2
            if offset == 0, transcript?.cursor != cursor {
                let data = try JSONEncoder().encode(lines)
                transcript = data.count > limit ? (cursor, provider, working, data) : nil
            }
            if let transcript, transcript.cursor == (offset == 0 ? cursor : query.cursor),
                offset < transcript.data.count
            {
                let end = min(offset + limit, transcript.data.count)
                return DoppChatPage(
                    cursor: transcript.cursor, provider: transcript.provider, working: transcript.working, lines: nil,
                    fragment: transcript.data.subdata(in: offset..<end), more: end < transcript.data.count)
            }
            if offset > 0 { throw MacControlErrorCode.stale }
        }
        return DoppChatPage(
            cursor: cursor, provider: provider, working: working,
            lines: query.cursor == cursor ? nil : lines)
    }

    var modeName: String {
        switch native.settings.applyMode {
        case .proposeOnly: L10n.render("제안만")
        case .autoApply: L10n.render("자동 적용")
        case .fullAuthority: L10n.render("전권")
        }
    }
}
