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
        cursor = UUID()
        device = target
        guard target != nil else { return }
        accounts.$selectedID.dropFirst().sink { [weak self] _ in self?.share(with: nil) }.store(in: &changes)
        if accounts.selected != nil {
            accounts.$conversationID.dropFirst().sink { [weak self] _ in self?.share(with: nil) }.store(in: &changes)
            accounts.$messages.dropFirst().sink { [weak self] _ in self?.cursor = UUID() }.store(in: &changes)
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

    func answer(_ query: DoppChatQuery, device: String) throws -> DoppChatPage {
        guard self.device == device else { throw MacControlErrorCode.sharingOff }
        if let question = query.question {
            guard query.cursor == cursor else { throw MacControlErrorCode.stale }
            if let account = accounts.selected {
                guard !accounts.running else { throw MacControlErrorCode.leaseBusy }
                guard !account.model.isEmpty else { throw MacControlErrorCode.unsupported }
                accounts.send(question: question)
            } else {
                guard let actions = native.actions, native.block == nil else { throw MacControlErrorCode.unsupported }
                guard !native.isWorking, !native.attachmentsHoldSending, native.attachments.isEmpty,
                    native.draft.isEmpty
                else {
                    throw MacControlErrorCode.leaseBusy
                }
                actions.ask(question, purpose: .free)
            }
        }
        let needsLines = query.cursor != cursor && (query.offset ?? 0) == 0
        var lines: [DoppChatLine] = []
        let provider: String
        let working: Bool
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
                    case .working: break
                    case .failed: lines.append(.init(.status, L10n.render("답변을 받지 못했어요. Mac에서 연결과 사용 한도를 확인하세요.")))
                    case .answer(let answer):
                        let content =
                            [answer.summary] + answer.userSteps.map(\.text) + [answer.askBack].compactMap { $0 }
                        lines.append(.init(.assistant, content.filter { !$0.isEmpty }.joined(separator: "\n")))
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
