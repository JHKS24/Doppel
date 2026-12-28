import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

@MainActor final class MessageConnection: ObservableObject {
    struct Visible: Equatable {
        let identity: Int
        let device: String?
        let access: CommunicationsAccess
        let sendUnavailable: Bool
        let contactsReady: Bool
        let callsAllowed: Bool
        let screenAvailable: Bool

        @MainActor init(_ service: ProductService) {
            identity = service.identityEpoch
            device = service.status?.deviceID
            access = CommunicationsAccess(service, feature: .messages)
            sendUnavailable = service.status?.sendReady == false
            contactsReady = service.status?.contactsReady == true
            callsAllowed = service.allows(.calls)
            screenAvailable = AppAccessSnapshot(service).canLaunch
        }
    }

    @Published private(set) var visible: Visible
    private var subscription: AnyCancellable?

    init(_ service: ProductService) {
        visible = Visible(service)
        subscription = service.objectWillChange.merge(with: service.preferences.objectWillChange)
            .receive(on: DispatchQueue.main).sink { [weak self, weak service] in
                guard let self, let service else { return }
                let next = Visible(service)
                if visible != next { visible = next }
            }
    }
}

struct MessageSendPermission: View {
    let service: ProductService

    var body: some View {
        HStack {
            Text(L10n.render("폰에서 문자 보내기 권한을 허용해 주세요.")).font(.caption).foregroundStyle(.secondary)
            Spacer()
            PhonePermissionOpenButton(service: service, permission: .messages)
        }
    }
}

struct HiddenChatsNotice: View {
    @ObservedObject var chats: HiddenChatsAccess

    var body: some View {
        if let notice = chats.notice { Self.row(notice) { chats.retry() } }
    }

    @ViewBuilder static func row(_ notice: HiddenChatsAccess.Notice, retry: @escaping () -> Void) -> some View {
        switch notice {
        case .connect:
            MessageInlineNotice(
                symbol: "info.circle",
                text: L10n.render("폰을 USB로 연결하거나, 같은 Wi-Fi에서 폰의 무선 디버깅을 켜면 Google 메시지의 RCS도 보여요."))
        case .refused:
            MessageInlineNotice(
                symbol: "exclamationmark.circle", text: L10n.render("Google 메시지의 RCS를 켜지 못했어요."),
                actionTitle: L10n.render("다시 시도"), action: retry)
        }
    }
}

struct MessagesWorkspace: View {
    @ObservedObject var model: ProductPhoneModel
    let service: ProductService
    let pairings: PairedDeviceStore?
    let root: ProductRoot?
    @StateObject private var connection: MessageConnection

    init(
        model: ProductPhoneModel, service: ProductService, pairings: PairedDeviceStore? = nil, root: ProductRoot? = nil
    ) {
        self.model = model
        self.service = service
        self.pairings = pairings
        self.root = root
        _connection = StateObject(wrappedValue: MessageConnection(service))
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var composing = false
    @State private var picked: Set<String> = []
    @State private var dateReference = Date()
    @AppStorage("messages.unreadOnly") private var unreadOnly = false
    @AppStorage("messages.includeViewed") private var includeViewed = false
    @AppStorage(MessagePrivacy.key) private var hidePreviews = false
    @State private var revealedMessage: String?
    @State private var visibleMessage: (thread: String, id: String?)?
    @State private var appeared = false
    @State private var selectionTask: Task<Void, Never>?
    @State private var phoneSearchQuery: String?
    @State private var phoneSearchTask: Task<Void, Never>?
    @State private var phoneSearchRunning = false
    @State private var pendingSearch: (threadID: String, id: String)?
    @State private var find = ConversationFind()
    private var visibleThreads: [MessageThreadEntry] {
        model.visibleMessageThreads(unreadOnly: unreadOnly, includeViewed: includeViewed)
    }
    private var selection: Binding<Set<String>> {
        Binding(
            get: { picked.count > 1 ? picked : Set(model.selected.map { [$0] } ?? []) },
            set: { ids in
                picked = ids.count > 1 ? ids : []
                if ids.count == 1, let id = ids.first {
                    pendingSearch = nil
                    open(id)
                }
            })
    }
    private var trimmedSearch: String { model.search.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        CommunicationsGate(
            service: service, feature: .messages, pairings: pairings,
            hasCachedContent: !model.threads.isEmpty || !model.messages.isEmpty
        ) {
            HSplitView {
                VStack(spacing: 0) {
                    if let notice = model.messageJournalRecoveryNotice {
                        MessageInlineNotice(
                            symbol: "archivebox", text: MessageJournalRecoveryPresentation.text,
                            detail: MessageJournalRecoveryPresentation.detail,
                            actionTitle: MessageJournalRecoveryPresentation.actionTitle
                        ) {
                            Task { await model.markMessageJournalRecoveryNoticeSeen() }
                        }.help(MessageJournalRecoveryPresentation.help(notice))
                            .padding(.horizontal, RelayMetrics.Spacing.l).padding(.bottom, RelayMetrics.Spacing.m)
                    }
                    if let root {
                        HiddenChatsNotice(chats: root.hiddenChats)
                            .padding(.horizontal, RelayMetrics.Spacing.l)
                    }
                    if let query = phoneSearchQuery {
                        VStack(spacing: 0) { phoneSearchResults(query) }.overlay(alignment: .bottomTrailing) {
                            composeButton
                        }
                    } else {
                        if !trimmedSearch.isEmpty, model.messagePagingAvailable { phoneSearchButton }
                        MessageReadControls(
                            model: model, root: root, visible: visibleThreads, unreadOnly: unreadOnly, picked: $picked)
                        threads.overlay(alignment: .bottomTrailing) { composeButton }
                        threadNotices
                    }
                }.frame(
                    minWidth: RelayMetrics.Size.messageListMinimum, idealWidth: RelayMetrics.Size.messageListIdeal,
                    maxWidth: RelayMetrics.Size.messageListMaximum, maxHeight: .infinity, alignment: .topLeading)
                conversation.frame(
                    minWidth: RelayMetrics.Size.messageConversationMinimum, maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.navigationTitle(L10n.render("문자"))
            .trackListDate($dateReference)
            .modifier(
                WorkspaceToolbar(
                    title: L10n.render("문자"), text: $model.search, prompt: L10n.render("문자 검색"),
                    minimumWidth: 800, menuWidth: 520
                ) { compact in
                    WorkspaceViewChoice(
                        title: L10n.render("문자 필터"), choices: [false, true], selection: $unreadOnly,
                        closedLabel: { $0 ? L10n.render("읽지 않음") : L10n.render("전체") }
                    ) {
                        $0 ? (includeViewed ? L10n.render("폰에서 읽지 않음") : L10n.render("읽지 않음")) : L10n.render("전체")
                    }
                    .contextMenu {
                        Toggle(L10n.render("Mac에서 확인한 문자도 포함"), isOn: $includeViewed)
                    }
                    .help(L10n.render("Mac에서 읽은 문자는 목록에서 빠집니다. 보조 클릭으로 폰 기준을 선택할 수 있습니다."))
                    .controlSize(compact ? .small : .regular)
                    .disabled(phoneSearchQuery != nil)
                    WorkspaceToggle(
                        title: L10n.render("미리보기 숨기기"), systemImage: hidePreviews ? "hand.raised.fill" : "hand.raised",
                        isOn: $hidePreviews, iconOnly: compact
                    ).help(L10n.render("문자 미리보기와 대화 속 인증번호를 숨겨요."))
                    ToolbarRefreshButton(
                        label: L10n.render("새로고침"),
                        busy: phoneSearchQuery == nil
                            ? ToolbarRefreshBusy.messages(model.threadsLoadState) : phoneSearchRunning
                    ) {
                        if let query = phoneSearchQuery {
                            startPhoneSearch(query)
                        } else {
                            await model.refreshMessages(force: true)
                        }
                    }
                }
            )
            .task { await model.refreshMessages() }
            .onAppear {
                appeared = true
                updateVisibility(appeared: true)
                if model.composeNumber != nil { composing = true }
            }
            .onDisappear {
                selectionTask?.cancel()
                selectionTask = nil
                if phoneSearchQuery != nil { closePhoneSearch() }
                appeared = false
                updateVisibility(appeared: false)
                if model.dialPlace != .home { model.dialPlace = nil }
            }
            .onChange(of: connection.visible.identity) { _, _ in
                picked = []
                selectionTask?.cancel()
                selectionTask = nil
                closePhoneSearch()
                model.search = ""
                visibleMessage = nil
                revealedMessage = nil
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { revealedMessage = nil }
                updateVisibility(appeared: appeared)
            }
            .onChange(of: hidePreviews) { _, _ in revealedMessage = nil }
            .onChange(of: model.selected) { _, id in
                revealedMessage = nil
                picked = []
                find.close()
                if visibleMessage?.thread != id { visibleMessage = nil }
            }
            .onChange(of: model.search) { _, _ in
                if let query = phoneSearchQuery, query != trimmedSearch { closePhoneSearch() }
            }
            .sheet(isPresented: $composing) {
                NewMessageSheet(
                    model: model, connection: connection, service: service,
                    initialNumber: model.composeNumber ?? model.newMessageRecipient)
            }
            .onChange(of: model.composeNumber) { _, number in if number != nil { composing = true } }
    }
    private func updateVisibility(appeared: Bool) {
        let visible = appeared && scenePhase != .background
        if visible != model.messagesVisible { model.setMessagesVisible(visible) }
    }
    private func markRead(_ ids: [String]) {
        let marked = model.markRead(ids)
        picked = []
        if let root { model.markReadOnPhoneAfterUndo(marked, collections: root.collections) }
    }
    private func open(_ threadID: String) {
        selectionTask?.cancel()
        let target = pendingSearch?.threadID == threadID ? pendingSearch?.id : nil
        let searchID = model.messageSearchID
        let selection = model.generation
        selectionTask = Task {
            await model.selectListedThread(threadID, targetMessageID: target, selection: selection)
            guard !Task.isCancelled, let target, searchID == model.messageSearchID, let query = phoneSearchQuery else {
                return
            }
            if model.messageThreadIndex[threadID] == nil {
                if selection == model.generation { startPhoneSearch(query) }
            } else if model.selected == threadID, model.messagesComplete,
                !model.messages.contains(where: { $0.id == target })
            {
                startPhoneSearch(query)
            }
        }
    }
    private static let composeRoom = RelayMetrics.Size.largeRow + 2 * RelayMetrics.Spacing.xl
    private var composeButton: some View {
        Button {
            composing = true
        } label: {
            Image(systemName: "square.and.pencil")
        }
        .buttonStyle(FloatingActionButtonStyle())
        .help(L10n.render("새 문자")).accessibilityLabel(L10n.render("새 문자"))
        .keyboardShortcut("n", modifiers: .command)
        .padding(RelayMetrics.Spacing.xl)
    }
    @ViewBuilder private var threads: some View {
        let threads = visibleThreads
        switch (model.threads.isEmpty ? model.threadsLoadState : .loaded).presentation(hasContent: !threads.isEmpty) {
        case .loading:
            ProgressView(L10n.render("문자 목록 불러오는 중"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label(L10n.render("문자 목록을 불러오지 못했어요"), systemImage: "exclamationmark.bubble")
            } actions: {
                Button(L10n.render("새로고침")) { Task { await model.refreshMessages(force: true) } }
            }
        case .empty:
            ContentUnavailableView {
                Label(
                    model.search.isEmpty
                        ? (unreadOnly ? L10n.render("읽지 않은 문자가 없습니다.") : L10n.render("아직 문자가 없어요"))
                        : L10n.render("검색 결과가 없어요"), systemImage: "message")
            } actions: {
                Button(L10n.render("새 문자")) { composing = true }
            }
        case .content:
            List(selection: selection) {
                ForEach(threads) { entry in
                    threadRow(entry, day: dateReference).tag(entry.id).relayPageListRow()
                }
            }.listStyle(.inset).startsAt(model.selected).listRowSeparator(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    let unseen = visibleThreads.filter { ids.contains($0.id) && model.isUnseen($0.thread) }.map(\.id)
                    if !unseen.isEmpty {
                        Button(L10n.render("읽음으로 표시")) { markRead(unseen) }
                        if ids.count == 1 { Divider() }
                    }
                    if ids.count == 1, let id = ids.first, let thread = model.messageThreadIndex[id] {
                        let enabled = model.messageRecipientActionsAvailable(in: id)
                        Button(L10n.render("전화 걸기")) {
                            model.onSamePhone { await model.dial(number: thread.address, from: .messageList) }
                        }
                        .disabled(!model.callState.canDial || model.callActionPending || !enabled)
                        Button(L10n.render("번호 복사")) { copyNumber(thread.address) }.disabled(
                            !model.canCopyMessageNumber(in: id))
                    }
                }
                .safeAreaPadding(.bottom, Self.composeRoom)
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityValue(
                    MessageCompletenessNotice.listAccessibilityValue(
                        loadState: model.threadsLoadState,
                        complete: model.threadsComplete) ?? "")
        }
    }
    @ViewBuilder private var threadNotices: some View {
        DialResultLine(
            model: model, place: .messageList,
            insets: EdgeInsets(
                top: RelayMetrics.Spacing.m,
                leading: RelayMetrics.Spacing.xl, bottom: RelayMetrics.Spacing.m, trailing: RelayMetrics.Spacing.xl))
        if let notice = MessageCompletenessNotice.resolve(
            loadState: model.threadsLoadState, complete: model.threadsComplete,
            pagingAvailable: model.messagePagingAvailable, hasContent: !model.threads.isEmpty,
            capturedComplete: model.threadsCapturedComplete, stale: model.threadsAreStale)
        {
            MessageInlineNotice(
                symbol: notice.symbol, text: notice.title(list: true), detail: notice.hint(list: true),
                tint: notice == .failed ? RelayStatusColor.warning : .secondary,
                actionTitle: notice.actionTitle(list: true)
            ) {
                Task { await model.refreshMessages(force: true) }
            }.padding(.horizontal, RelayMetrics.Spacing.l).padding(.vertical, RelayMetrics.Spacing.m)
        }
    }
    private var phoneSearchButton: some View {
        let tooLong = trimmedSearch.utf16.count > 200
        return Button {
            startPhoneSearch(trimmedSearch)
        } label: {
            Label(
                tooLong ? L10n.render("폰 검색은 200자까지 가능해요") : L10n.render("폰에서 메시지 내용 검색"),
                systemImage: "text.magnifyingglass")
        }.buttonStyle(RelayActionButtonStyle())
            .disabled(tooLong)
            .help(tooLong ? L10n.render("폰 검색은 200자까지 가능해요") : L10n.render("폰에 있는 모든 문자의 내용에서 찾아요"))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, RelayMetrics.Spacing.l).padding(.bottom, RelayMetrics.Spacing.m)
    }
    private func startPhoneSearch(_ query: String) {
        guard !query.isEmpty else { return }
        phoneSearchTask?.cancel()
        pendingSearch = nil
        phoneSearchQuery = query
        phoneSearchRunning = true
        phoneSearchTask = Task {
            await model.searchMessageHistory(query)
            guard !Task.isCancelled, phoneSearchQuery == query else { return }
            phoneSearchRunning = false
        }
    }
    private func closePhoneSearch() {
        phoneSearchTask?.cancel()
        phoneSearchTask = nil
        phoneSearchQuery = nil
        phoneSearchRunning = false
        pendingSearch = nil
        model.clearMessageSearch()
    }
    @ViewBuilder private func phoneSearchResults(_ query: String) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Label(
                model.messageSearchAreStale ? L10n.render("이전 검색 결과") : L10n.render("폰 검색 결과"),
                systemImage: "text.magnifyingglass"
            ).font(.callout.weight(.semibold))
            Spacer(minLength: RelayMetrics.Spacing.m)
            Button(L10n.render("닫기")) { closePhoneSearch() }.buttonStyle(RelayActionButtonStyle())
        }.padding(.horizontal, RelayMetrics.Spacing.l).padding(.bottom, RelayMetrics.Spacing.m)
        if phoneSearchRunning {
            ProgressView(L10n.render("폰에서 검색하는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.messageSearchFailure != nil {
            ContentUnavailableView {
                Label(L10n.render("폰에서 검색하지 못했어요"), systemImage: "exclamationmark.magnifyingglass")
            } actions: {
                Button(L10n.render("다시 시도")) { startPhoneSearch(query) }
            }
        } else if model.messageSearchResults.isEmpty {
            ContentUnavailableView(L10n.render("검색 결과가 없어요"), systemImage: "text.magnifyingglass")
        } else {
            let names = Dictionary(
                model.threads.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
            List(model.messageSearchResults.uniqueIdentities()) { message in
                Button {
                    pendingSearch = (message.threadID, message.id)
                    open(message.threadID)
                } label: {
                    phoneSearchRow(message, name: names[message.threadID])
                }
                .buttonStyle(.plain)
                .listRowBackground(model.selected == message.threadID ? Color.accentColor.opacity(0.12) : Color.clear)
                .relayPageListRow()
            }.listStyle(.inset).safeAreaPadding(.bottom, Self.composeRoom)
        }
    }
    private func phoneSearchRow(_ message: AndroidTextMessage, name: String?) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(
                    RecentGroup.displayNumber(
                        MessageSender.label(name: name, address: message.address), country: model.phoneNumberCountryISO)
                ).fontWeight(.bold).lineLimit(1)
                Spacer(minLength: RelayMetrics.Spacing.xs)
                Text(RelayFormat.messageListDate(message.sentAtEpochMilliseconds, now: dateReference)).font(.callout)
                    .monospacedDigit().foregroundStyle(RelayStatusColor.metadata)
            }
            Text(MessagePrivacy.preview(message.body, hidden: hidePreviews)).font(.callout).foregroundStyle(
                RelayStatusColor.supporting
            ).lineLimit(2)
        }.padding(.vertical, RelayMetrics.Spacing.m).contentShape(Rectangle())
    }
    private func threadRow(_ entry: MessageThreadEntry, day: Date) -> some View {
        let thread = entry.thread
        let title = RecentGroup.displayNumber(model.conversationTitle(thread), country: model.phoneNumberCountryISO)
        let evidence = model.messageContentDevice.map { model.shownEvidence(thread, device: $0) } ?? .unseen
        let unread = MessageUnreadPresentation.resolve(
            phoneUnread: model.unreadCount(for: thread), viewedOnMac: evidence == .seen)
        return MessageThreadRow(
            title: title, updatedAt: thread.updatedAtEpochMilliseconds,
            preview: MessageProviderState.preview(thread), unread: unread, includeViewed: includeViewed,
            hidePreviews: hidePreviews,
            draft: model.hasDraft(for: thread.id) ? model.draftText(for: thread.id) : nil, code: entry.code,
            day: day, language: L10n.language
        )
        .equatable()
    }
    @ViewBuilder private var conversation: some View {
        if let id = model.selected, let thread = model.messageThreadIndex[id] {
            let title = RecentGroup.displayNumber(model.conversationTitle(thread), country: model.phoneNumberCountryISO)
            VStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        conversationName(thread, title: title)
                            .frame(
                                minWidth: RelayMetrics.Size.conversationName,
                                idealWidth: RelayMetrics.Size.conversationName, maxWidth: .infinity, alignment: .leading
                            )
                        conversationActions(thread)
                    }
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                        conversationName(thread, title: title)
                        HStack(spacing: RelayMetrics.Spacing.l) { conversationActions(thread) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.l)
                DialResultLine(
                    model: model, place: .conversation(thread.id),
                    insets: EdgeInsets(
                        top: 0,
                        leading: RelayMetrics.Spacing.xxl, bottom: RelayMetrics.Spacing.l,
                        trailing: RelayMetrics.Spacing.xxl))
                Divider()
                if find.isOpen {
                    ConversationFindBar(find: $find)
                    Divider()
                }
                conversationHistory(threadID: thread.id)
                Divider()
                if connection.visible.access.connected && connection.visible.sendUnavailable {
                    MessageSendPermission(service: service)
                        .padding(.horizontal, RelayMetrics.Spacing.l).padding(.top, RelayMetrics.Spacing.m)
                }
                MessageComposer(
                    model: model, threadID: thread.id,
                    rcs: model.messages.contains(where: \.isRCS)
                        ? RCSReplyNote(
                            root: root, service: service, screenAvailable: connection.visible.screenAvailable) : nil
                ) { model.onSamePhone { await model.sendDraft(in: thread.id) } }.id(thread.id)
            }
        } else {
            ContentUnavailableView {
                Label(L10n.render("대화를 선택하세요"), systemImage: "message")
            } actions: {
                Button(L10n.render("새 문자")) { composing = true }
            }
        }
    }
    private func conversationName(_ thread: AndroidMessageThread, title: String) -> some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            ContactAvatar(name: title, size: RelayMetrics.Size.avatar)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(title).font(.title3.bold()).lineLimit(2).textSelection(.enabled)
                let number = RecentGroup.displayNumber(thread.address, country: model.phoneNumberCountryISO)
                if !number.isEmpty && number != title && !thread.address.hasPrefix("#CMAS#") {
                    Text(number).font(.callout).foregroundStyle(RelayStatusColor.supporting).textSelection(.enabled)
                }
            }
        }
    }
    @ViewBuilder private func conversationActions(_ thread: AndroidMessageThread) -> some View {
        if thread.unreadCount > 0, let device = model.seenDevice, let collection = root?.collections,
            model.seenState.macEvidence(thread, device: device) == .seen
        {
            PhoneReadIndicator(
                model: model, collection: collection, thread: thread, watching: appeared && scenePhase == .active
            )
            .id(thread.id)
        }
        let people = ConversationPerson.people(in: thread)
        if !people.isEmpty {
            ConversationInfo(model: model, root: root, threadID: thread.id, people: people).id(thread.id)
        }
        Button {
            if find.isOpen { find.close() } else { find.isOpen = true }
        } label: {
            Label(L10n.render("이 대화에서 검색"), systemImage: "magnifyingglass")
        }
        .buttonStyle(RelayActionButtonStyle(iconOnly: true))
        .disabled(model.messageHistory(threadID: thread.id).isEmpty)
        .help(L10n.render("이 대화에서 검색"))
        Button {
            model.onSamePhone { await model.dial(number: thread.address, from: .conversation(thread.id)) }
        } label: {
            Label(L10n.render("전화 걸기"), systemImage: "phone")
        }
        .buttonStyle(RelayActionButtonStyle(iconOnly: true))
        .disabled(
            !model.callState.canDial || model.callActionPending
                || !model.messageRecipientActionsAvailable(in: thread.id)
        )
        .help(L10n.render("전화 걸기"))
    }
    @ViewBuilder private func conversationHistory(threadID: String) -> some View {
        let rows = model.messageHistory(threadID: threadID)
        let hasContent = !rows.isEmpty
        let pending = !hasContent && model.selectionReadID == threadID && model.messagesLoadState == .loaded
        let loadState = pending ? .loading : model.messagesLoadState
        switch loadState.presentation(hasContent: hasContent) {
        case .loading:
            if loadState == .notRequested && !connection.visible.access.connected {
                ContentUnavailableView(L10n.render("폰이 연결되면 가져올 수 있어요"), systemImage: "iphone.slash")
            } else {
                ProgressView(L10n.render("대화 불러오는 중"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .failed:
            ContentUnavailableView {
                Label(L10n.render("대화를 불러오지 못했어요"), systemImage: "exclamationmark.bubble")
            } actions: {
                Button(L10n.render("새로고침")) { open(threadID) }
            }
        case .empty:
            ContentUnavailableView(L10n.render("아직 대화 내용이 없어요"), systemImage: "message")
        case .content:
            let notice =
                threadID.hasPrefix("local:")
                ? nil
                : MessageCompletenessNotice.resolve(
                    loadState: loadState,
                    complete: model.messagesComplete, pagingAvailable: model.messagePagingAvailable,
                    hasContent: hasContent,
                    capturedComplete: model.messagesCapturedComplete, stale: model.messagesAreStale)
            conversationMessages(threadID: threadID, rows: rows, notice: notice)
                .safeAreaInset(edge: .top) {
                    if let notice, notice == .failed {
                        MessageInlineNotice(
                            symbol: notice.symbol, text: notice.title(list: false), tint: RelayStatusColor.warning,
                            actionTitle: notice.actionTitle(list: false)
                        ) { open(threadID) }
                        .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.m)
                        .background(.bar)
                    }
                }
        }
    }
    private func conversationMessages(threadID: String, rows: [MessageHistoryRow], notice: MessageCompletenessNotice?)
        -> some View
    {
        let position = Binding<String?>(
            get: { visibleMessage?.thread == threadID ? visibleMessage?.id : nil },
            set: { if model.selected == threadID { visibleMessage = (threadID, $0) } })
        let searchTarget = pendingSearch.flatMap { target -> String? in
            guard target.threadID == threadID else { return nil }
            return rows.first { $0.message?.id == target.id }?.id
        }
        let sent = model.latestID.flatMap { id in rows.last { $0.local?.id == id }?.id }
        return GeometryReader { geometry in
            let contentWidth = max(0, geometry.size.width - RelayMetrics.Spacing.xxl * 2)
            let bubbleWidth = MessagePolicy.bubbleWidth(available: contentWidth)
            ScrollView {
                LazyVStack(spacing: RelayMetrics.Spacing.l) {
                    if let notice, notice != .failed {
                        MessageInlineNotice(
                            symbol: notice.symbol, text: notice.title(list: false),
                            detail: model.messagesAreStale ? nil : notice.hint(list: false),
                            actionTitle: notice.actionTitle(list: false)
                        ) { open(threadID) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(rows) { row in
                        VStack(spacing: RelayMetrics.Spacing.l) {
                            if row.startsDay { dateSeparator(row.timestamp) }
                            messageRow(row, threadID: threadID, maximumWidth: bubbleWidth)
                                .background {
                                    if row.id == find.current {
                                        RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel).fill(
                                            Color.accentColor.opacity(0.14)
                                        )
                                        .padding(-RelayMetrics.Spacing.xs)
                                    }
                                }
                        }.id(row.id)
                    }
                }.padding(RelayMetrics.Spacing.xxl).scrollTargetLayout()
            }.defaultScrollAnchor(.bottom).scrollPosition(id: position, anchor: .bottom)
                .onChange(of: find.text) { _, _ in find.update(rows, hidingCodes: hidePreviews) }
                .onChange(of: rows.count) { _, _ in if find.isOpen { find.update(rows, hidingCodes: hidePreviews) } }
                .onChange(of: hidePreviews) { _, _ in if find.isOpen { find.update(rows, hidingCodes: hidePreviews) } }
                .onChange(of: find.current) { _, id in if let id { position.wrappedValue = id } }
                .onChange(
                    of: MessageScrollInputs(
                        threadID: threadID, lastID: rows.last?.id, target: searchTarget, sent: sent), initial: true
                ) {
                    previous, current in
                    switch MessageScrollInputs.move(
                        from: previous, to: current, rowIDs: Set(rows.map(\.id)),
                        visible: position.wrappedValue)
                    {
                    case .target(let id):
                        position.wrappedValue = id
                        pendingSearch = nil
                    case .bottom: position.wrappedValue = rows.last?.id
                    case .stay: break
                    }
                }
        }
    }
    private func messageRow(_ row: MessageHistoryRow, threadID: String, maximumWidth: CGFloat) -> some View {
        let providerState = MessageProviderState.resolve(message: row.message)
        let style: MessageBubble.Style =
            row.local == nil && providerState.isUnsent ? .unsent : (row.outgoing ? .outgoing : .incoming)
        return HStack(spacing: 0) {
            if row.outgoing { Spacer(minLength: 0) }
            VStack(alignment: row.outgoing ? .trailing : .leading, spacing: RelayMetrics.Spacing.xs) {
                if hidePreviews && !row.codes.isEmpty && revealedMessage != row.id {
                    Button {
                        revealedMessage = row.id
                    } label: {
                        Label(L10n.render("인증번호 보기"), systemImage: "lock")
                    }.buttonStyle(RelayActionButtonStyle())
                } else {
                    MessageBubble(bodyText: row.body, style: style)
                    ForEach(row.codes, id: \.self) { VerificationCodeChip(code: $0, showCode: row.codes.count > 1) }
                    if hidePreviews, revealedMessage == row.id {
                        Button(L10n.render("다시 가리기")) { revealedMessage = nil }.buttonStyle(RelayActionButtonStyle())
                    }
                }
                if row.message == nil, let local = row.local, local.body.isEmpty,
                    model.sendDetails[local.id]?.contentRemoved == true
                {
                    Text(L10n.render("전송 기록을 복원했어요")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(row.attachments) { attachment in
                    MessageAttachmentPreview(attachment: attachment, service: service, model: model)
                }
                if row.message == nil, let name = row.local?.attachmentName {
                    Label(name, systemImage: "paperclip").font(.caption).lineLimit(2)
                }
                if row.message?.partial == true {
                    MessageStatusLine(alignment: .leading) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                            .accessibilityHidden(true)
                        Text(L10n.render("일부 내용을 불러오지 못했어요")).foregroundStyle(.secondary)
                    } action: {
                        Button(L10n.render("다시 불러오기")) {
                            Task { if model.selected == threadID { await model.readSelectedMessages(changed: true) } }
                        }.buttonStyle(RelayActionButtonStyle())
                    }.font(.caption)
                }
                if let local = row.local {
                    OutgoingMessageStatus(
                        message: local, model: model, linkedToHistory: row.message != nil, timestamp: row.timestamp)
                } else {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        if let sender = model.groupSender(row.message) {
                            Text(sender).fontWeight(.medium).lineLimit(1).help(sender)
                        }
                        Text(RelayFormat.time(Date(timeIntervalSince1970: Double(row.timestamp) / 1_000)))
                        if let sim = providerSIM(row.message) { Text(sim) }
                        if let label = providerState.label {
                            HStack(spacing: RelayMetrics.Spacing.xxs) {
                                Image(systemName: providerState.symbol).accessibilityHidden(true)
                                Text(label)
                            }.foregroundStyle(providerState == .failed ? RelayStatusColor.danger : .secondary)
                        }
                    }.font(.callout).monospacedDigit().foregroundStyle(RelayStatusColor.metadata)
                }
            }.frame(maxWidth: maximumWidth, alignment: row.outgoing ? .trailing : .leading)
            if !row.outgoing { Spacer(minLength: 0) }
        }
    }
    private func providerSIM(_ message: AndroidTextMessage?) -> String? {
        guard let id = message?.fieldsV2?.subscriptionID.map({ Int($0) }) ?? message?.subscriptionID else { return nil }
        return model.subscriptionLabel(String(id))
    }
    private func dateSeparator(_ timestamp: Int64) -> some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
            Text(RelayFormat.messageSeparator(timestamp, now: dateReference)).font(.callout.weight(.medium))
                .help(MessageDateText.day(timestamp, now: dateReference))
                .foregroundStyle(RelayStatusColor.supporting).fixedSize()
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }.padding(.vertical, RelayMetrics.Spacing.m)
    }
    private func copyNumber(_ number: String) {
        NSPasteboard.relay.clearContents()
        NSPasteboard.relay.setString(number, forType: .string)
    }
}

struct CommunicationsAccess: Equatable {
    let connected: Bool
    let allowed: Bool
    let permitsCache: Bool

    @MainActor init(_ service: ProductService, feature: ProductFeature) {
        connected = service.isConnected
        allowed = service.allows(feature)
        permitsCache = service.preferences.policy.permits(feature) && service.status?.policy[feature.rawValue] != false
    }
}

struct CommunicationsGate<Content: View>: View {
    let service: ProductService
    let feature: ProductFeature
    var pairings: PairedDeviceStore? = nil
    let hasCachedContent: Bool
    let access: CommunicationsAccess
    let content: () -> Content

    init(
        service: ProductService, feature: ProductFeature, pairings: PairedDeviceStore? = nil,
        hasCachedContent: Bool = false, @ViewBuilder content: @escaping () -> Content
    ) {
        self.service = service
        self.feature = feature
        self.pairings = pairings
        self.hasCachedContent = hasCachedContent
        self.content = content
        access = CommunicationsAccess(service, feature: feature)
    }

    var body: some View {
        let stored = !access.allowed && hasCachedContent && !access.connected && access.permitsCache
        if access.allowed || stored {
            VStack(spacing: 0) {
                LastingNotice(stored) {
                    Label(L10n.render("마지막으로 받은 내용"), systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary).padding(RelayMetrics.Spacing.m)
                }
                content()
            }
        } else {
            let reason = access.connected ? service.featureOffReason(feature) : nil
            let symbol = feature == .messages ? "message" : "phone"
            ContentUnavailableView {
                Label(
                    reason?.title(feature)
                        ?? (access.connected ? L10n.render("폰에서 권한을 확인하세요") : service.missingPhoneTitle),
                    systemImage: access.connected ? (reason == .phonePermission ? "lock" : symbol) : "iphone")
            } description: {
                if let detail = reason?.pageDetail {
                    Text(detail)
                } else if !access.connected {
                    Text(
                        feature == .messages
                            ? L10n.render("문자를 보려면 폰 연결과 문자 권한이 필요해요.")
                            : L10n.render("최근 통화와 연락처를 보려면 폰 연결과 전화 권한이 필요해요."))
                }
            } actions: {
                if access.connected {
                    FeatureOffActions(service: service, feature: feature)
                } else {
                    if let pairings {
                        PhoneConnectButton(service: service, pairings: pairings)
                    } else {
                        Button(L10n.render("폰 연결하기")) { ShellNavigation.shared.connectPhone() }
                            .buttonStyle(RelayActionButtonStyle(prominent: true))
                    }
                }
            }
        }
    }
}

struct MessageScrollInputs: Equatable {
    let threadID: String
    let lastID: String?
    let target: String?
    var sent: String?

    enum Move: Equatable { case target(String), bottom, stay }

    static func move(from previous: Self, to current: Self, rowIDs: Set<String>, visible: String?) -> Move {
        if let target = current.target, rowIDs.contains(target) { return .target(target) }
        if previous.threadID != current.threadID { return .bottom }
        if let sent = current.sent, sent != previous.sent { return .bottom }
        if previous.lastID != current.lastID, previous.lastID == nil || visible == previous.lastID { return .bottom }
        return .stay
    }
}

struct PhoneReadIndicator: View {
    private struct Update: Equatable {
        let ready: Bool
        let revision: UInt64
        let reads: String?
        let thread: AndroidMessageThread
    }
    @ObservedObject var model: ProductPhoneModel
    @ObservedObject var collection: ProductCollections
    let thread: AndroidMessageThread
    let watching: Bool

    var body: some View {
        let reads = model.service.status?.messageReads
        Text(model.phoneReads.sending ? L10n.render("폰에서 확인 중") : L10n.render("Mac에서만 읽음"))
            .font(.caption).foregroundStyle(.secondary).fixedSize()
            .help(
                reads == "off"
                    ? L10n.render("폰을 케이블이나 무선 디버깅으로 한 번 연결하면 폰에서도 읽음으로 바뀌어요.")
                    : L10n.render("폰의 메시지 앱이 이 대화의 읽음 처리를 확인하지 않았습니다.")
            )
            .onChange(
                of: Update(ready: watching, revision: collection.notificationRevision, reads: reads, thread: thread),
                initial: true
            ) { _, current in
                guard current.ready else { return }
                Task { await model.markReadOnPhone([current.thread], collections: collection) }
            }
    }
}

struct MessageThreadRow: View, Equatable {
    @Environment(\.backgroundProminence) private var prominence
    let title: String
    let updatedAt: Int64
    let preview: String
    let unread: MessageUnreadPresentation
    let includeViewed: Bool
    let hidePreviews: Bool
    let draft: String?
    let code: String?
    let day: Date
    let language: AppLanguage
    private func ink(_ read: Color) -> Color { unread.isEmphasized || prominence == .increased ? .primary : read }
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.updatedAt == b.updatedAt && a.preview == b.preview && a.unread == b.unread
            && a.includeViewed == b.includeViewed && a.hidePreviews == b.hidePreviews && a.draft == b.draft
            && a.code == b.code && a.day == b.day && a.language == b.language
    }
    var body: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
            ContactAvatar(name: title)
                .overlay(alignment: .leading) {
                    Circle().fill(unread.isEmphasized ? Color.accentColor : .clear)
                        .frame(width: RelayMetrics.Size.messageUnreadDot, height: RelayMetrics.Size.messageUnreadDot)
                        .offset(x: -(RelayMetrics.Size.messageUnreadDot + RelayMetrics.Spacing.xs))
                        .accessibilityHidden(true)
                }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                let name = Text(title).font(.body.weight(unread.isEmphasized ? .bold : .medium)).foregroundStyle(
                    ink(RelayStatusColor.supporting)
                ).lineLimit(1)
                let stamp = Text(updatedAt > 0 ? RelayFormat.messageListDate(updatedAt, now: day) : "")
                    .font(.callout).monospacedDigit().foregroundStyle(
                        prominence == .increased ? .primary : RelayStatusColor.metadata)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        name.fixedSize()
                        Spacer(minLength: RelayMetrics.Spacing.xs)
                        stamp.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        name
                        stamp
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                    if hidePreviews {
                        Label(L10n.render("내용 숨김"), systemImage: "lock").foregroundStyle(RelayStatusColor.metadata)
                    } else if let draft {
                        Text(L10n.render("초안")).fontWeight(.semibold).foregroundStyle(RelayStatusColor.danger)
                        Text(draft.isEmpty ? L10n.render("첨부") : draft).foregroundStyle(.secondary).lineLimit(2)
                    } else {
                        Text(preview).foregroundStyle(ink(RelayStatusColor.metadata)).lineLimit(2)
                    }
                    if unread.count > 0 && (unread.isEmphasized || includeViewed) {
                        Spacer(minLength: 0)
                        Text(
                            unread.isEmphasized
                                ? unread.count.formatted() : L10n.render("폰 \(unread.count.formatted())")
                        )
                        .font(.caption.weight(.semibold)).fixedSize()
                        .foregroundStyle(unread.isEmphasized ? Color.primary : .secondary)
                        .padding(.horizontal, RelayMetrics.Spacing.xs)
                        .background(
                            (unread.isEmphasized ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12)),
                            in: Capsule()
                        )
                        .help(unread.isEmphasized ? L10n.render("폰에서 읽지 않음") : L10n.render("폰에서 읽지 않음, Mac에서 확인함"))
                        .accessibilityLabel(unread.accessibilityLabel ?? "")
                    }
                }.font(.callout)
                if !hidePreviews, let code {
                    VerificationCodeChip(code: code, showCode: false)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }.padding(.vertical, RelayMetrics.Spacing.m).contentShape(Rectangle())
    }
}
