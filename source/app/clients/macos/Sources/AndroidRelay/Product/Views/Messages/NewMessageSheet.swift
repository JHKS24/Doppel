import AndroidRelayCore
import AppKit
import SwiftUI

struct NewMessageSheet: View {
    @ObservedObject var model: ProductPhoneModel
    @ObservedObject var connection: MessageConnection
    let service: ProductService
    let initialNumber: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.externalPhoneLinks) private var links
    @State private var query = ""
    @State private var releasedNumber: String?
    private var recipient: String? { model.newMessageRecipient.isEmpty ? nil : model.newMessageRecipient }
    @State private var chosenName: (number: String, name: String?)?
    private var recipientName: String? { chosenName?.number == recipient ? chosenName?.name : nil }
    @State private var candidateIndex = 0
    @State private var invalid = false
    @State private var candidates: [MessageRecipientSuggestions.Candidate] = []
    private var contactsNotice: MessageContactsNotice? {
        MessageContactsNotice.resolve(
            loadState: model.contactsLoadState,
            contactsReady: connection.visible.contactsReady, callsAllowed: connection.visible.callsAllowed,
            pagingAvailable: model.messageContactsAvailable, capabilitiesKnown: model.threadsLoadState == .loaded,
            connected: connection.visible.access.connected)
    }
    private func updateCandidates(_ contacts: [ProductContact]? = nil) {
        let selected = contacts != nil && candidates.indices.contains(candidateIndex) ? candidates[candidateIndex] : nil
        candidates = MessageRecipientSuggestions.candidates(
            contacts ?? model.contacts, query: query, country: model.phoneNumberCountryISO)
        if let selected {
            candidateIndex = candidates.firstIndex { $0.id == selected.id && $0.number == selected.number } ?? -1
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Text(L10n.render("새 문자")).font(.title2.weight(.semibold))
            if let links { MessagePrefillConflictNotice(links: links) }
            HStack(alignment: .center, spacing: RelayMetrics.Spacing.m) {
                Text(L10n.render("받는 사람")).foregroundStyle(.secondary)
                if let recipient {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                            if let recipientName { Text(recipientName).font(.caption).lineLimit(2) }
                            Text(recipient).monospacedDigit().textSelection(.enabled)
                        }.help(recipient)
                        Button {
                            releasedNumber = recipient
                            query = recipient
                            clearRecipient()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).help(L10n.render("받는 사람 변경")).accessibilityLabel(L10n.render("받는 사람 변경"))
                    }.padding(.horizontal, RelayMetrics.Spacing.l).padding(.vertical, RelayMetrics.Spacing.m)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                    Spacer(minLength: 0)
                } else {
                    TextField(L10n.render("이름 또는 번호"), text: $query)
                        .textFieldStyle(.roundedBorder).onSubmit { chooseCandidate() }
                        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                            let editor = NSApp.currentEvent?.window?.firstResponder as? NSTextView
                            guard !candidates.isEmpty, editor?.hasMarkedText() != true,
                                key.modifiers.isDisjoint(with: [.command, .control, .option, .shift])
                            else { return .ignored }
                            candidateIndex = min(
                                candidates.count - 1, max(0, candidateIndex + (key.key == .downArrow ? 1 : -1)))
                            announceGuide(candidates[candidateIndex].title)
                            return .handled
                        }
                }
            }
            if recipient == nil, !candidates.isEmpty {
                ViewThatFits(in: .vertical) {
                    candidateRows
                    ScrollViewReader { scroll in
                        ScrollView { candidateRows }.id(query)
                            .onChange(of: candidateIndex) { _, index in
                                if candidates.indices.contains(index) { scroll.scrollTo(candidates[index].id) }
                            }
                    }
                }.frame(maxHeight: RelayMetrics.Size.messageSheetHeight).layoutPriority(1)
            }
            if invalid || model.messageSendFailure == .identity {
                Text(invalid ? L10n.render("이름을 선택하거나 올바른 전화번호를 입력해 주세요.") : L10n.render("번호를 확인하지 못해 보내지 않았어요."))
                    .font(.caption).foregroundStyle(RelayStatusColor.danger)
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
                let recent = model.outgoingMessages.filter { $0.number == recipient && $0.providerID == nil }.suffix(
                    MessagePolicy.composeReceiptLimit)
                if !recent.isEmpty {
                    ScrollView {
                        ForEach(recent) { message in
                            VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.xs) {
                                MessageBubble(bodyText: message.body, outgoing: true)
                                if let name = message.attachmentName {
                                    Label(name, systemImage: "paperclip").font(.caption).lineLimit(2)
                                }
                                OutgoingMessageStatus(message: message, model: model, isNewMessage: true)
                            }.frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }.defaultScrollAnchor(.bottom).frame(maxHeight: RelayMetrics.Size.messageSheetHeight)
                }
            }
            Spacer(minLength: RelayMetrics.Spacing.l)
            let typed = MessageRecipientSuggestions.singleTypedRecipient(
                candidates, query: query, released: releasedNumber)
            MessageComposer(model: model, isNewMessage: true, recipientReady: recipient != nil || typed != nil) {
                if recipient == nil, let typed { choose(number: typed.number, name: typed.contact?.name) }
                guard let recipient else { return }
                let subscription = model.newMessageSubscriptionID
                let pending = links?.pendingMessage
                model.onSamePhone {
                    guard await model.sendNewMessage(to: recipient), model.newMessageRecipient == recipient,
                        model.newMessageSubscriptionID == subscription, model.newMessageDraft.isEmpty,
                        model.newMessageAttachments.fileURL == nil
                    else { return }
                    if links?.pendingMessage == pending { links?.discardPendingMessage() }
                    model.newMessageRecipient = ""
                    dismiss()
                }
            }
            if !connection.visible.access.connected {
                Text(service.missingPhoneTitle).font(.caption).foregroundStyle(.secondary)
            } else if connection.visible.sendUnavailable {
                MessageSendPermission(service: service)
            } else {
                Text(L10n.render("RCS가 아닌 문자(SMS, MMS)로 보내요."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(L10n.render("닫기")) { dismiss() }.relayCancelAction()
            }
        }.padding(RelayMetrics.Spacing.xxl).frame(
            minWidth: RelayMetrics.Size.messageSheetMinimum, idealWidth: RelayMetrics.Size.messageSheetIdeal,
            minHeight: RelayMetrics.Size.messageSheetHeight
        )
        .onChange(of: query) { _, query in
            if query != releasedNumber { releasedNumber = nil }
            candidateIndex = 0
            invalid = false
            updateCandidates()
        }
        .task(id: model.composeNumber) {
            let number = model.composeNumber ?? initialNumber
            guard !number.isEmpty || model.composeNumber != nil else { return }
            await model.restoreMessagesIfNeeded()
            guard !Task.isCancelled, model.messagePersistenceFailure == nil else { return }
            applyInitialRecipient(number)
        }
        .onReceive(model.$contacts) { updateCandidates($0) }
        .onChange(of: model.phoneNumberCountryISO) { _, _ in updateCandidates() }
        .staysWhenChanged(query)
        .task(id: model.messageContactsAvailable) { await model.refreshContacts() }
        .onDisappear {
            model.composeNumber = nil
            links?.discardRejectedMessage()
            model.writeTypedDrafts()
        }
    }
    private var candidateRows: some View {
        LazyVStack(spacing: RelayMetrics.Spacing.xxs) {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                Button {
                    choose(number: candidate.number, name: candidate.contact?.name)
                } label: {
                    HStack {
                        if let contact = candidate.contact {
                            ContactAvatar(name: contact.name, size: RelayMetrics.Size.compactRow)
                        }
                        Text(candidate.title)
                        Spacer()
                        if let contact = candidate.contact {
                            Text(RecentGroup.displayNumber(contact.number, country: model.phoneNumberCountryISO))
                                .foregroundStyle(.secondary)
                        }
                    }.padding(RelayMetrics.Spacing.m).contentShape(Rectangle())
                        .background(
                            index == candidateIndex ? Color.accentColor.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
                }.buttonStyle(.plain).accessibilityAddTraits(index == candidateIndex ? .isSelected : [])
            }
        }
    }
    private func applyInitialRecipient(_ input: String) {
        guard let number = PhoneRecipient.validated(input) else {
            query = input
            clearRecipient()
            return
        }
        guard links?.needsRecipientChoice(number) != true else { return }
        query = number
        choose(number: number, name: nil)
    }
    private func chooseCandidate() {
        if candidates.indices.contains(candidateIndex) {
            let candidate = candidates[candidateIndex]
            choose(number: candidate.number, name: candidate.contact?.name)
        } else {
            invalid = true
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
