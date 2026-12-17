import AndroidRelayCore
import SwiftUI

struct NewMessageSheet: View {
    @ObservedObject var model: ProductPhoneModel
    let initialNumber: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.externalPhoneLinks) private var links
    @State private var query = ""
    private var recipient: String? { model.newMessageRecipient.isEmpty ? nil : model.newMessageRecipient }
    @State private var chosenName: (number: String, name: String?)?
    private var recipientName: String? { chosenName?.number == recipient ? chosenName?.name : nil }
    @State private var candidateIndex = 0
    @State private var invalid = false
    @State private var candidates: [ProductContact] = []
    private var contactsNotice: MessageContactsNotice? {
        MessageContactsNotice.resolve(
            loadState: model.contactsLoadState,
            contactsReady: model.service.status?.contactsReady == true, callsAllowed: model.service.allows(.calls),
            pagingAvailable: model.messagePagingAvailable, capabilitiesKnown: model.threadsLoadState == .loaded)
    }
    private func updateCandidates(_ contacts: [ProductContact]? = nil) {
        candidates = MessageRecipientSuggestions.match(contacts ?? model.contacts, query: query)
        candidateIndex = min(candidateIndex, max(0, candidates.count - 1))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Text(L10n.render("새 문자")).font(.title2.weight(.semibold))
            if let links { MessagePrefillConflictNotice(links: links) }
            HStack(alignment: .center, spacing: RelayMetrics.Spacing.m) {
                Text(L10n.render("받는 사람")).foregroundStyle(.secondary)
                if let recipient {
                    HStack(spacing: RelayMetrics.Spacing.s) {
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                            if let recipientName { Text(recipientName).font(.caption).lineLimit(2) }
                            Text(recipient).monospacedDigit().textSelection(.enabled)
                        }.help(recipient)
                        Button {
                            query = recipient
                            clearRecipient()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).help(L10n.render("받는 사람 변경")).accessibilityLabel(L10n.render("받는 사람 변경"))
                    }.padding(.horizontal, RelayMetrics.Spacing.l).padding(.vertical, RelayMetrics.Spacing.s)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                    Spacer(minLength: 0)
                } else {
                    TextField(L10n.render("받는 사람: 이름 또는 번호"), text: $query)
                        .textFieldStyle(.roundedBorder).onSubmit { chooseCandidate() }
                        .onMoveCommand { direction in
                            if direction == .down {
                                candidateIndex = min(max(0, candidates.count - 1), candidateIndex + 1)
                            }
                            if direction == .up { candidateIndex = max(0, candidateIndex - 1) }
                        }
                }
            }
            if recipient == nil {
                VStack(spacing: RelayMetrics.Spacing.xxs) {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, contact in
                        Button {
                            choose(number: contact.number, name: contact.name)
                        } label: {
                            HStack {
                                ContactAvatar(name: contact.name, size: RelayMetrics.Size.compactRow)
                                Text(contact.name)
                                Spacer()
                                Text(contact.number).foregroundStyle(.secondary)
                            }.padding(RelayMetrics.Spacing.m).contentShape(Rectangle())
                                .background(
                                    index == candidateIndex ? Color.accentColor.opacity(0.1) : .clear,
                                    in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
                        }.buttonStyle(.plain)
                    }
                    if let number = PhoneRecipient.validated(query) {
                        Button(L10n.render("\(number) 번호 사용")) { choose(number: number, name: nil) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(RelayMetrics.Spacing.m)
                    }
                }
            }
            if invalid {
                Text(L10n.render("이름을 선택하거나 올바른 전화번호를 입력해 주세요.")).font(.caption).foregroundStyle(
                    RelayStatusColor.danger)
            }
            if recipient == nil, let notice = contactsNotice {
                MessageInlineNotice(
                    symbol: notice == .failed ? "exclamationmark.circle" : "person.crop.circle.badge.questionmark",
                    text: notice.text, actionTitle: notice == .failed ? L10n.render("다시 시도") : nil
                ) {
                    Task { await model.refreshContacts() }
                }
            }
            if let recipient {
                ForEach(
                    model.outgoingMessages.filter { $0.number == recipient && $0.providerID == nil }.suffix(
                        MessagePolicy.composeReceiptLimit)
                ) { message in
                    VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.xs) {
                        MessageBubble(bodyText: message.body, outgoing: true)
                        OutgoingMessageStatus(message: message, model: model)
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            Spacer(minLength: RelayMetrics.Spacing.l)
            MessageComposer(model: model, isNewMessage: true, recipientReady: recipient != nil) {
                guard let recipient else { return }
                Task {
                    if await model.sendNewMessage(to: recipient) {
                        model.newMessageRecipient = ""
                        dismiss()
                    }
                }
            }
            Text(L10n.render("RCS는 Wi-Fi나 모바일 데이터로 주고받는 채팅입니다. 도플은 RCS를 지원하지 않습니다."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.render("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(RelayMetrics.Spacing.xxl).frame(
            minWidth: RelayMetrics.Size.messageSheetMinimum, idealWidth: RelayMetrics.Size.messageSheetIdeal,
            minHeight: RelayMetrics.Size.messageSheetHeight
        )
        .onAppear {
            query = initialNumber
            if PhoneRecipient.validated(initialNumber) != nil { choose(number: initialNumber, name: nil) }
        }
        .onChange(of: query) { _, _ in
            candidateIndex = 0
            invalid = false
            updateCandidates()
        }
        .onChange(of: model.composeNumber) { _, number in
            guard let number else { return }
            query = number
            if PhoneRecipient.validated(number) != nil { choose(number: number, name: nil) } else { clearRecipient() }
        }
        .onReceive(model.$contacts) { updateCandidates($0) }
        .task { await model.refreshContacts() }
        .onDisappear { model.composeNumber = nil }
    }
    private func chooseCandidate() {
        if candidates.indices.contains(candidateIndex) {
            let contact = candidates[candidateIndex]
            choose(number: contact.number, name: contact.name)
        } else {
            choose(number: query, name: nil)
        }
    }
    private func choose(number: String, name: String?) {
        guard let number = PhoneRecipient.validated(number) else {
            invalid = true
            return
        }
        chosenName = (number, name)
        invalid = false
        model.newMessageRecipient = number
    }
    private func clearRecipient() {
        model.newMessageRecipient = ""
        chosenName = nil
    }
}
