import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

struct MessageTextInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var isComposing: Bool
    var committer: MessageCompositionCommitter? = nil
    let attach: ((URL) -> Void)?
    let onSend: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let input = ComposerTextView.editor()
        input.font = .preferredFont(forTextStyle: .body)
        input.textColor = .labelColor
        input.drawsBackground = false
        input.textContainerInset = NSSize(width: RelayMetrics.Spacing.m, height: RelayMetrics.Spacing.m)
        input.textContainer?.lineFragmentPadding = 0
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.heightTracksTextView = false
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.delegate = context.coordinator
        input.setAccessibilityLabel(L10n.render("문자 내용"))
        input.setAccessibilityHelp(L10n.render("Return으로 보내기, ⇧Return 줄바꿈"))
        input.send = { context.coordinator.parent.onSend() }
        input.compositionChanged = { context.coordinator.parent.isComposing = $0 }
        committer?.input = input
        scroll.documentView = input
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let input = scroll.documentView as? ComposerTextView else { return }
        committer?.input = input
        input.setAccessibilityLabel(L10n.render("문자 내용"))
        input.setAccessibilityHelp(L10n.render("Return으로 보내기, ⇧Return 줄바꿈"))
        input.attach = attach
        input.loadDraft(text)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let input = scroll.documentView as? NSTextView,
            let container = input.textContainer, let layout = input.layoutManager
        else { return nil }
        let width = max(RelayMetrics.Size.messageInputMinimum, proposal.width ?? RelayMetrics.Size.messageListIdeal)
        container.containerSize = NSSize(
            width: width - input.textContainerInset.width * 2, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let line = layout.defaultLineHeight(for: input.font ?? .preferredFont(forTextStyle: .body))
        let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(
            width: width,
            height: min(line * MessagePolicy.composerMaximumLines, max(line, ceil(used))) + input.textContainerInset
                .height * 2)
    }
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MessageTextInput
        init(_ parent: MessageTextInput) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let input = notification.object as? NSTextView else { return }
            parent.text = input.string
            parent.isComposing = input.hasMarkedText()
            input.invalidateIntrinsicContentSize()
        }
    }
}

final class ComposerTextView: NSTextView {
    private let edits = UndoManager()
    override var undoManager: UndoManager? { edits }
    var attach: ((URL) -> Void)?

    static func editor() -> ComposerTextView {
        let input = ComposerTextView()
        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        return input
    }

    func loadDraft(_ text: String) {
        guard string != text, !hasMarkedText() else { return }
        string = text
        edits.removeAllActions()
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard board.canReadObject(forClasses: [NSURL.self], options: options) else {
            return super.readSelection(from: board, type: type)
        }
        guard let attach, let files = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
            files.count == 1, let file = files.first,
            (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { return false }
        attach(file)
        return true
    }

    private static let returnKey: UInt16 = 36
    private static let keypadEnterKey: UInt16 = 76
    var send: (() -> Void)?
    var compositionChanged: ((Bool) -> Void)?
    override func keyDown(with event: NSEvent) {
        guard event.keyCode == Self.returnKey || event.keyCode == Self.keypadEnterKey else {
            super.keyDown(with: event)
            return
        }
        switch MessageReturnAction.resolve(modifiers: event.modifierFlags, hasMarkedText: hasMarkedText()) {
        case .inputMethod: super.keyDown(with: event)
        case .newline: insertText("\n", replacementRange: selectedRange())
        case .send: send?()
        }
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        compositionChanged?(hasMarkedText())
    }
    override func unmarkText() {
        super.unmarkText()
        compositionChanged?(false)
    }
}

struct MessageComposer: View {
    @ObservedObject var model: ProductPhoneModel
    @ObservedObject private var typing: MessageDraftTyping
    let threadID: String?
    let isNewMessage: Bool
    let recipientReady: Bool
    let send: () -> Void

    init(
        model: ProductPhoneModel, threadID: String? = nil, isNewMessage: Bool = false, recipientReady: Bool = true,
        send: @escaping () -> Void
    ) {
        self.model = model
        typing = model.draftTyping
        self.threadID = threadID
        self.isNewMessage = isNewMessage
        self.recipientReady = recipientReady
        self.send = send
    }

    @State private var inputIsComposing = false
    @State private var committer = MessageCompositionCommitter()
    @State private var measuredFile: (selection: UUID, bytes: Int64?)?
    private var attachmentBytes: Int64? { measuredFile?.selection == session.generation ? measuredFile?.bytes : nil }
    private var attachmentSizeLabel: String {
        guard measuredFile?.selection == session.generation else { return L10n.render("확인 중") }
        guard let bytes = measuredFile?.bytes else { return L10n.render("파일을 읽지 못했어요.") }
        return bytes == 0 ? L10n.render("빈 파일은 보낼 수 없어요.") : MessageSizeFailureText.bytes(bytes)
    }
    @State private var showingRecordCleanup = false
    private var draftKey: String {
        isNewMessage ? model.newMessageDraftKey : threadID ?? model.selected ?? "unselected"
    }
    private var session: MessageAttachmentsController { model.draftAttachments(for: draftKey) }
    private var text: Binding<String> {
        let key = draftKey
        return Binding(get: { model.draftText(for: key) }, set: { model.typeDraftText($0, for: key) })
    }
    private var subscription: Binding<String> {
        let key = draftKey
        return Binding(
            get: { model.draftSubscriptionID(for: key) }, set: { model.setDraftSubscriptionID($0, for: key) })
    }
    private var replyAvailability: MessageReplyAvailability {
        guard !isNewMessage, let threadID else { return .allowed }
        return model.replyAvailability(in: threadID)
    }
    private var bodyUnits: Int { MessageBodyLimit.units(text.wrappedValue) }
    private var simUnavailable: Bool {
        MessageComposerNotice.simUnavailable(
            selection: subscription.wrappedValue, subscriptions: model.subscriptions,
            roster: model.messageSubscriptionsLoadState)
    }
    private var notices: [MessageComposerNotice] {
        MessageComposerNotice.current(
            persistence: model.messagePersistenceFailure, reply: replyAvailability,
            historySettled: model.messagesLoadState == .loaded || model.messagesLoadState == .failed,
            bodyUnits: bodyUnits, sendFailure: model.messageSendFailure, simUnavailable: simUnavailable,
            outgoingCount: model.outgoingMessages.count)
    }
    private var carrierStatus: MessageCarrierLimitStatus {
        MessageCarrierLimitStatus.resolve(
            available: model.mmsLimitsAvailable, roster: model.messageSubscriptionsLoadState,
            limits: model.mmsLimitsLoadState, limit: model.messageMMSLimit(for: subscription.wrappedValue))
    }
    private var attachmentRefusal: MessageSizeFailure? {
        guard session.fileURL != nil else { return nil }
        let freshLimit: V2MmsLimit? = if case .ready(let limit) = carrierStatus { limit } else { nil }
        return MessageAttachmentPreflight.sizeFailure(
            fileBytes: attachmentBytes,
            bodyUTF8: text.wrappedValue.utf8.count, limit: freshLimit)
    }
    static func canAttach(bytes: Int64?, refusal: MessageSizeFailure?) -> Bool {
        (bytes ?? 0) > 0 && refusal == nil
    }
    private var canSend: Bool { !inputIsComposing && canSendOnceComposed }
    private var canSendOnceComposed: Bool {
        recipientReady && model.canSend(in: draftKey) && replyAvailability == .allowed
            && !notices.contains(where: \.blocksSending)
            && (session.fileURL == nil || Self.canAttach(bytes: attachmentBytes, refusal: attachmentRefusal))
            && (!text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.fileURL != nil)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if let file = session.fileURL {
                let selection = session.generation
                let status = carrierStatus
                let refusal = attachmentRefusal
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Image(systemName: "paperclip").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(file.lastPathComponent).lineLimit(1).font(.caption)
                        Text(attachmentSizeLabel).font(.caption).foregroundStyle(.secondary).layoutPriority(1)
                        Button {
                            session.reset()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).help(L10n.render("첨부 취소")).accessibilityLabel(L10n.render("첨부 취소"))
                        Spacer()
                    }
                    if let refusal {
                        MessageInlineNotice(
                            symbol: "exclamationmark.triangle",
                            text: MessageSizeFailureText.text(refusal, subscriptions: model.subscriptions),
                            tint: RelayStatusColor.warning)
                    }
                    if status == .checking, let text = status.text {
                        HStack(spacing: RelayMetrics.Spacing.xs) {
                            ProgressView().controlSize(.mini)
                            Text(text).foregroundStyle(.secondary)
                        }.font(.caption)
                    } else if let text = status.text, !(status == .unavailableForSIM && simUnavailable),
                        !(refusal?.known == false)
                    {
                        MessageInlineNotice(
                            symbol: status.isProblem ? "exclamationmark.triangle" : "info.circle", text: text,
                            tint: status.isProblem ? RelayStatusColor.warning : .secondary,
                            actionTitle: status.canRetry ? L10n.render("다시 시도") : nil
                        ) {
                            Task { try? await model.refreshSubscriptions(feature: .messages) }
                        }
                    }
                }.task(id: selection) {
                    if model.mmsLimitsLoadState == .notRequested { model.scheduleMessageLimitsRefresh() }
                    let bytes = await Self.fileSize(file)
                    guard !Task.isCancelled, session.generation == selection else { return }
                    measuredFile = (selection, bytes)
                }
            }
            ForEach(notices, id: \.self) { notice in
                if notice == .draftsNotSaved {
                    MessageInlineNotice(
                        symbol: notice.symbol, text: notice.text, tint: RelayStatusColor.warning,
                        actionTitle: L10n.render("다시 시도")
                    ) { Task { await model.retryMessagePersistence() } }
                } else if notice == .outboxFull {
                    MessageInlineNotice(
                        symbol: notice.symbol, text: notice.text, tint: RelayStatusColor.warning,
                        actionTitle: L10n.render("기록 정리")
                    ) { showingRecordCleanup = true }
                } else {
                    MessageInlineNotice(
                        symbol: notice.symbol, text: notice.text,
                        tint: notice == .bodyTooLong ? RelayStatusColor.danger : RelayStatusColor.warning)
                }
            }
            HStack(alignment: .bottom, spacing: RelayMetrics.Spacing.l) {
                Button {
                    session.choose()
                } label: {
                    Image(systemName: "plus").frame(
                        width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                }
                .buttonStyle(RelayActionButtonStyle(iconOnly: true)).help(L10n.render("첨부")).accessibilityLabel(
                    L10n.render("첨부")
                )
                .frame(height: RelayMetrics.Size.control)
                .disabled(replyAvailability != .allowed)
                MessageTextInput(
                    text: text, isComposing: $inputIsComposing, committer: committer,
                    attach: replyAvailability == .allowed ? { session.restoreFile($0) } : nil
                ) { if canSend { send() } }
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .topLeading) {
                    if text.wrappedValue.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(L10n.render("문자 메시지, Return으로 보내기, ⇧Return 줄바꿈")).lineLimit(1).fixedSize()
                            Text(L10n.render("문자 메시지")).lineLimit(1)
                        }
                        .font(.body).foregroundStyle(.tertiary).padding(.horizontal, RelayMetrics.Spacing.m).padding(
                            .top, RelayMetrics.Spacing.m
                        )
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .background(.background, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel))
                .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel).strokeBorder(.quaternary))
                let sending = model.isSending(in: draftKey)
                Button {
                    committer.commit()
                    if canSendOnceComposed { send() }
                } label: {
                    Group {
                        if sending {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.up").fontWeight(.semibold)
                        }
                    }.frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                }.buttonStyle(RelayActionButtonStyle(prominent: true, iconOnly: true)).disabled(!canSendOnceComposed)
                    .frame(height: RelayMetrics.Size.control)
                    .help(sending ? L10n.render("보내는 중") : L10n.render("보내기 (Return)"))
                    .accessibilityLabel(sending ? L10n.render("보내는 중") : L10n.render("보내기 (Return)"))
            }
            let showsCounter = MessageBodyLimit.showsCounter(units: bodyUnits)
            let showsSIMPicker = !model.subscriptions.isEmpty || !subscription.wrappedValue.isEmpty
            if showsCounter || showsSIMPicker {
                HStack {
                    if showsCounter {
                        Text(MessageBodyLimit.counter(units: bodyUnits)).font(.caption.monospacedDigit())
                            .foregroundStyle(
                                MessageBodyLimit.exceeds(units: bodyUnits) ? RelayStatusColor.danger : .secondary
                            )
                            .accessibilityLabel(MessageBodyLimit.accessibilityCounter(units: bodyUnits))
                    }
                    Spacer()
                    if showsSIMPicker {
                        MessageSIMPicker(
                            subscriptions: model.subscriptions,
                            rosterUpdates: model.$subscriptions.eraseToAnyPublisher(),
                            selection: subscription, title: L10n.render("문자 회선")
                        ) {
                            Task { try? await model.refreshSubscriptions(feature: .messages) }
                        }.fixedSize()
                    }
                }
            }
        }.padding(.horizontal, isNewMessage ? 0 : RelayMetrics.Spacing.xxl).padding(
            .vertical, isNewMessage ? 0 : RelayMetrics.Spacing.l
        )
        .sheet(isPresented: $showingRecordCleanup) { MessageRecordCleanupSheet(model: model) }
    }
    nonisolated private static func fileSize(_ url: URL) async -> Int64? {
        await Task.detached(priority: .utility) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
            return Int64(size)
        }.value
    }
}

struct MessageSIMPicker: NSViewRepresentable {
    struct Option: Equatable {
        let tag: String
        let title: String
    }
    let subscriptions: [ProductSubscription]
    let rosterUpdates: AnyPublisher<[ProductSubscription], Never>
    @Binding var selection: String
    let title: String
    let onOpen: () -> Void

    static func options(subscriptions: [ProductSubscription], selection: String) -> [Option] {
        var options = [Option(tag: "", title: L10n.render("기본 문자 회선"))]
        options += subscriptions.map { line in
            let name = line.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let title: String
            if line.slot < 0 {
                title = name.isEmpty ? L10n.render("SIM ID \(line.id)") : name
            } else if name.isEmpty {
                title = L10n.render("SIM \(line.slot + 1)")
            } else {
                title = L10n.render("SIM \(line.slot + 1), \(name)")
            }
            return Option(tag: String(line.id), title: title)
        }
        if !selection.isEmpty, !options.contains(where: { $0.tag == selection }) {
            options.append(Option(tag: selection, title: L10n.render("사용할 수 없는 SIM")))
        }
        return options
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .regular
        button.isBordered = false
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        context.coordinator.attach(button)
        context.coordinator.observe(rosterUpdates)
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(Self.options(subscriptions: subscriptions, selection: selection))
        button.setAccessibilityLabel(title)
        button.toolTip = title
    }
    static func dismantleNSView(_ button: NSPopUpButton, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator: NSObject, NSMenuDelegate {
        var parent: MessageSIMPicker
        private(set) var options: [Option] = []
        private weak var button: NSPopUpButton?
        private var rosterObservation: AnyCancellable?
        init(_ parent: MessageSIMPicker) { self.parent = parent }
        func attach(_ button: NSPopUpButton) {
            self.button = button
            button.target = self
            button.action = #selector(changed(_:))
            button.menu?.delegate = self
        }
        func observe(_ updates: AnyPublisher<[ProductSubscription], Never>) {
            rosterObservation = updates.sink { [weak self] roster in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.apply(MessageSIMPicker.options(subscriptions: roster, selection: self.parent.selection))
                }
            }
        }
        func stop() { rosterObservation = nil }
        func apply(_ next: [Option]) {
            guard let button, let menu = button.menu else { return }
            if options != next {
                menu.removeAllItems()
                for option in next { menu.addItem(NSMenuItem(title: option.title, action: nil, keyEquivalent: "")) }
                options = next
            }
            let index = next.firstIndex { $0.tag == parent.selection } ?? 0
            if button.indexOfSelectedItem != index, index < button.numberOfItems { button.selectItem(at: index) }
        }
        @objc func changed(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard options.indices.contains(index) else { return }
            parent.selection = options[index].tag
        }
        func menuWillOpen(_ menu: NSMenu) { parent.onOpen() }
    }
}

@MainActor final class MessageCompositionCommitter {
    fileprivate weak var input: NSTextView?
    func commit() {
        guard let input, input.hasMarkedText() else { return }
        input.unmarkText()
        input.inputContext?.discardMarkedText()
    }
}
