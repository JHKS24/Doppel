import AndroidRelayCore
import AppKit
import SwiftUI

struct MessagesWorkspace: View {
    @ObservedObject var model: ProductPhoneModel
    @ObservedObject var service: ProductService
    var pairings: PairedDeviceStore? = nil
    var root: ProductRoot?
    @State private var messagingApps: [AndroidApplication] = []
    @State private var selectingApp = false
    @State private var loadingApps = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var composing = false
    @State private var unreadOnly = false
    @State private var includeViewed = false
    @AppStorage(MessagePrivacy.key) private var hidePreviews = false
    @State private var revealedMessage: String?
    @State private var visibleMessageID: String?
    @State private var visibleIncoming: MessageReadExposure?
    @State private var appeared = false
    @State private var selectionTask: Task<Void, Never>?
    @State private var phoneSearchQuery: String?
    @State private var phoneSearchTask: Task<Void, Never>?
    @State private var phoneSearchRunning = false
    @State private var searchTarget: String?
    private var visibleThreads: [MessageThreadEntry] {
        model.visibleMessageThreads(unreadOnly: unreadOnly, includeViewed: includeViewed)
    }
    private var selection: Binding<String?> {
        Binding(
            get: { model.selected },
            set: { id in
                if let id {
                    searchTarget = nil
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
                    if let query = phoneSearchQuery {
                        phoneSearchResults(query)
                    } else {
                        if !trimmedSearch.isEmpty, model.messagePagingAvailable { phoneSearchButton }
                        threadList
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.render("RCS는 Wi-Fi나 모바일 데이터로 주고받는 채팅입니다. 도플은 RCS 대화 동기화를 지원하지 않습니다."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let root, service.isConnected && service.allows(.screen) {
                            Button(L10n.render("폰 메시지 앱 열기")) {
                                guard let device = service.mainDeviceID else { return }
                                loadingApps = true
                                Task {
                                    defer { loadingApps = false }
                                    await root.collections.refreshApplications(loadIcons: false)
                                    guard device == service.mainDeviceID, appeared else { return }
                                    messagingApps = NotificationRoute.messagingApps(root.collections.applications)
                                    if messagingApps.count > 1 {
                                        selectingApp = true
                                    } else if let app = messagingApps.first {
                                        root.openApp(packageName: app.id, displayName: app.name)
                                    } else {
                                        root.showPhoneScreen()
                                    }
                                }
                            }.buttonStyle(.link).disabled(loadingApps)
                                .confirmationDialog(L10n.render("메시지 앱 선택"), isPresented: $selectingApp) {
                                    ForEach(messagingApps) { app in
                                        let title =
                                            switch app.packageName {
                                            case "com.samsung.android.messaging": L10n.render("삼성 메시지")
                                            case "com.google.android.apps.messaging": L10n.render("Google 메시지")
                                            default: app.name
                                            }
                                        Button(title) { root.openApp(packageName: app.id, displayName: app.name) }
                                    }
                                }
                        }
                    }.padding(RelayMetrics.Spacing.l)
                }.frame(
                    minWidth: RelayMetrics.Size.messageListMinimum, idealWidth: RelayMetrics.Size.messageListIdeal,
                    maxWidth: RelayMetrics.Size.messageListMaximum, maxHeight: .infinity, alignment: .topLeading)
                conversation.frame(
                    minWidth: RelayMetrics.Size.messageConversationMinimum, maxWidth: .infinity, maxHeight: .infinity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.navigationTitle(L10n.render("문자"))
            .toolbarSearch(text: $model.search, prompt: L10n.render("문자 검색"))
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 12) {
                        Text(L10n.render("문자")).font(.headline)
                        RelayViewChoice(title: L10n.render("문자 필터"), choices: [false, true], selection: $unreadOnly) {
                            $0 ? (includeViewed ? L10n.render("폰에서 읽지 않음") : L10n.render("읽지 않음")) : L10n.render("전체")
                        }
                        .contextMenu {
                            Toggle(L10n.render("Mac에서 확인한 문자도 포함"), isOn: $includeViewed)
                        }
                        .help(L10n.render("Mac에서 읽은 문자는 목록에서 빠집니다. 보조 클릭으로 폰 기준을 선택할 수 있습니다."))
                    }.padding(.leading, RelayMetrics.Spacing.xxl)
                }.productToolbarBackground()
            }
            .modifier(
                WorkspaceActions(minimumWidth: 764) {
                    HStack(spacing: 8) {
                        Text(L10n.render("미리보기 숨기기")).font(.callout.weight(.medium))
                        Toggle(L10n.render("미리보기 숨기기"), isOn: $hidePreviews)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }.fixedSize().help(MessagePrivacy.help)
                    Button {
                        composing = true
                    } label: {
                        Image(systemName: "square.and.pencil").frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .help(L10n.render("새 문자")).accessibilityLabel(L10n.render("새 문자"))
                    .keyboardShortcut("n", modifiers: .command)
                    ToolbarRefreshButton(
                        label: L10n.render("새로고침"), busy: ToolbarRefreshBusy.messages(model.threadsLoadState)
                    ) {
                        await model.refreshMessages(force: true)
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
                appeared = false
                updateVisibility(appeared: false)
            }
            .onChange(of: service.identityEpoch) { _, _ in
                selectingApp = false
                messagingApps = []
                visibleIncoming = nil
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { revealedMessage = nil }
                updateVisibility(appeared: appeared)
            }
            .onChange(of: hidePreviews) { _, _ in revealedMessage = nil }
            .onChange(of: model.selected) { _, _ in revealedMessage = nil }
            .onChange(of: model.search) { _, _ in
                if let query = phoneSearchQuery, query != trimmedSearch { closePhoneSearch() }
            }
            .sheet(isPresented: $composing) {
                NewMessageSheet(model: model, initialNumber: model.composeNumber ?? model.newMessageRecipient)
            }
            .onChange(of: model.composeNumber) { _, number in if number != nil { composing = true } }
    }
    private func updateVisibility(appeared: Bool) {
        let visible = appeared && scenePhase != .background
        if visible != model.messagesVisible { model.setMessagesVisible(visible) }
    }
    private func open(_ threadID: String) {
        selectionTask?.cancel()
        selectionTask = Task {
            if model.messageThreadIndex[threadID] == nil {
                await model.refreshMessages(includeHistory: false, force: true)
            }
            guard !Task.isCancelled else { return }
            await model.select(threadID)
        }
    }
    @ViewBuilder private var threadList: some View {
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
                    threadRow(entry).tag(entry.id)
                }
            }.listStyle(.inset).listRowSeparator(.hidden)
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let thread = model.messageThreadIndex[id] {
                        let enabled = model.messageRecipientActionsAvailable(in: id)
                        Button(L10n.render("전화 걸기")) { Task { await model.dial(number: thread.address) } }
                            .disabled(model.callState.dialReady != true || model.callActionPending || !enabled)
                        Button(L10n.render("번호 복사")) { copyNumber(thread.address) }.disabled(!enabled)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityValue(
                    MessageCompletenessNotice.listAccessibilityValue(
                        loadState: model.threadsLoadState,
                        complete: model.threadsComplete) ?? "")
        }
        if model.threadsLoadState == .loading, !threads.isEmpty {
            ProgressView(L10n.render("문자 목록 불러오는 중")).controlSize(.small).padding(RelayMetrics.Spacing.m)
        }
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
            }.padding(.horizontal, RelayMetrics.Spacing.l).padding(.top, RelayMetrics.Spacing.m)
        }
    }
    private var phoneSearchButton: some View {
        Button {
            startPhoneSearch(trimmedSearch)
        } label: {
            Label(L10n.render("폰에서 메시지 내용 검색"), systemImage: "text.magnifyingglass")
        }.buttonStyle(.borderless).font(.callout)
            .help(L10n.render("폰에 있는 모든 문자의 내용에서 찾아요"))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, RelayMetrics.Spacing.l).padding(.bottom, RelayMetrics.Spacing.m)
    }
    private func startPhoneSearch(_ query: String) {
        guard !query.isEmpty else { return }
        phoneSearchTask?.cancel()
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
        Task { await model.searchMessageHistory("") }
    }
    @ViewBuilder private func phoneSearchResults(_ query: String) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Label(L10n.render("폰 검색 결과"), systemImage: "text.magnifyingglass").font(.callout.weight(.semibold))
            Spacer(minLength: RelayMetrics.Spacing.m)
            Button(L10n.render("닫기")) { closePhoneSearch() }.buttonStyle(.link).font(.callout)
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
                    searchTarget = "provider:" + message.id
                    open(message.threadID)
                } label: {
                    phoneSearchRow(message, name: names[message.threadID])
                }
                .buttonStyle(.plain)
                .listRowBackground(model.selected == message.threadID ? Color.accentColor.opacity(0.12) : Color.clear)
            }.listStyle(.inset)
        }
    }
    private func phoneSearchRow(_ message: AndroidTextMessage, name: String?) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(MessageSender.label(name: name, address: message.address)).fontWeight(.bold).lineLimit(1)
                Spacer(minLength: RelayMetrics.Spacing.xs)
                Text(RelayFormat.messageListDate(message.sentAtEpochMilliseconds)).font(.callout).monospacedDigit()
                    .foregroundStyle(RelayStatusColor.metadata)
            }
            Text(MessagePrivacy.preview(message.body, hidden: hidePreviews)).font(.callout).foregroundStyle(
                RelayStatusColor.supporting
            ).lineLimit(2)
        }.padding(.vertical, RelayMetrics.Spacing.s).contentShape(Rectangle())
    }
    private func threadRow(_ entry: MessageThreadEntry) -> some View {
        let thread = entry.thread
        let title = model.conversationTitle(thread)
        let evidence = model.seenDevice.map { model.seenState.macEvidence(thread, device: $0) } ?? .unseen
        let unread = MessageUnreadPresentation.resolve(
            phoneUnread: model.unreadCount(for: thread), viewedOnMac: evidence == .seen)
        return HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
            Circle().fill(unread.isEmphasized ? Color.accentColor : .clear).frame(
                width: RelayMetrics.Size.messageUnreadDot, height: RelayMetrics.Size.messageUnreadDot
            ).padding(.top, RelayMetrics.Spacing.l)
                .accessibilityHidden(true)
            ContactAvatar(name: title)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.body.bold()).lineLimit(1)
                    Spacer(minLength: RelayMetrics.Spacing.xs)
                    Text(RelayFormat.messageListDate(thread.updatedAtEpochMilliseconds)).font(.callout)
                        .monospacedDigit().foregroundStyle(RelayStatusColor.metadata)
                }
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                    if hidePreviews {
                        Label(L10n.render("내용 숨김"), systemImage: "lock").foregroundStyle(RelayStatusColor.metadata)
                    } else if model.hasDraft(for: thread.id) {
                        Text(L10n.render("초안")).fontWeight(.semibold).foregroundStyle(RelayStatusColor.danger)
                        Text(
                            model.draftText(for: thread.id).isEmpty
                                ? L10n.render("첨부") : model.draftText(for: thread.id)
                        ).foregroundStyle(.secondary).lineLimit(2)
                    } else {
                        Text(thread.lastMessage).foregroundStyle(RelayStatusColor.supporting).lineLimit(2)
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
                if !hidePreviews, let code = entry.code {
                    VerificationCodeChip(code: code, showCode: false)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }.padding(.vertical, RelayMetrics.Spacing.m).contentShape(Rectangle())
    }
    @ViewBuilder private var conversation: some View {
        if let id = model.selected, let thread = model.messageThreadIndex[id] {
            let title = model.conversationTitle(thread)
            VStack(spacing: 0) {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    ContactAvatar(name: title, size: RelayMetrics.Size.avatar)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        Text(title).font(.title3.bold()).lineLimit(2).textSelection(.enabled)
                        if !thread.address.isEmpty && thread.address != title && !thread.address.hasPrefix("#CMAS#") {
                            Text(thread.address).font(.callout).foregroundStyle(RelayStatusColor.supporting)
                                .textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if thread.unreadCount > 0, let device = model.seenDevice, let collection = root?.collections,
                        model.seenState.macEvidence(thread, device: device) == .seen
                    {
                        PhoneReadIndicator(
                            model: model, collection: collection, device: device,
                            exposure: appeared && scenePhase == .active && visibleIncoming?.thread == id
                                ? visibleIncoming : nil
                        )
                        .id(id)
                    }
                    Button {
                        Task { await model.dial(number: thread.address) }
                    } label: {
                        Label(L10n.render("전화 걸기"), systemImage: "phone")
                    }
                    .labelStyle(.iconOnly).buttonStyle(RelayActionButtonStyle())
                    .disabled(
                        model.callState.dialReady != true || model.callActionPending
                            || !model.messageRecipientActionsAvailable(in: thread.id)
                    )
                    .help(L10n.render("전화 걸기"))
                }.padding(RelayMetrics.Spacing.xl)
                Divider()
                conversationHistory(threadID: thread.id)
                Divider()
                if service.status?.sendReady == false {
                    HStack {
                        Text(L10n.render("폰에서 문자 보내기 권한을 허용해 주세요.")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: .messages) }
                    }.padding(.horizontal, RelayMetrics.Spacing.l).padding(.top, RelayMetrics.Spacing.m)
                }
                MessageComposer(model: model, threadID: thread.id) { Task { await model.sendDraft(in: thread.id) } }.id(
                    thread.id)
            }
        } else {
            ContentUnavailableView {
                Label(L10n.render("대화를 선택하세요"), systemImage: "message")
            } actions: {
                Button(L10n.render("새 문자")) { composing = true }
            }
        }
    }
    @ViewBuilder private func conversationHistory(threadID: String) -> some View {
        let hasContent =
            !model.messages.isEmpty
            || model.outgoingMessages.contains { $0.threadID == threadID && $0.providerID == nil }
        let pending = !hasContent && model.selectionReadID == threadID && model.messagesLoadState == .loaded
        let loadState = pending ? .loading : model.messagesLoadState
        switch loadState.presentation(hasContent: hasContent) {
        case .loading:
            if loadState == .notRequested && !service.isConnected {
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
            conversationMessages(threadID: threadID, notice: notice)
                .safeAreaInset(edge: .top) {
                    VStack(spacing: 0) {
                        if loadState == .loading {
                            ProgressView(L10n.render("대화 불러오는 중")).controlSize(.small).padding(RelayMetrics.Spacing.m)
                        }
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
    }
    private func conversationMessages(threadID: String, notice: MessageCompletenessNotice?) -> some View {
        let rows = model.messageHistory(threadID: threadID)
        let incoming = model.messageThreadIndex[threadID]?.newestIncomingAtEpochMilliseconds
        return GeometryReader { geometry in
            let contentWidth = max(0, geometry.size.width - RelayMetrics.Spacing.xxl * 2)
            let bubbleWidth = MessagePolicy.bubbleWidth(available: contentWidth)
            ScrollView {
                LazyVStack(spacing: RelayMetrics.Spacing.l) {
                    if let notice, notice != .failed {
                        MessageInlineNotice(
                            symbol: notice.symbol, text: notice.title(list: false), detail: notice.hint(list: false),
                            actionTitle: notice.actionTitle(list: false)
                        ) { open(threadID) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(rows) { row in
                        VStack(spacing: RelayMetrics.Spacing.l) {
                            if row.startsDay { dateSeparator(row.timestamp) }
                            messageRow(row, threadID: threadID, maximumWidth: bubbleWidth)
                                .background {
                                    if !row.outgoing, row.timestamp == incoming,
                                        !hidePreviews || row.codes.isEmpty || revealedMessage == row.id
                                    {
                                        MessageReadExposure(thread: threadID, time: row.timestamp).observer(
                                            $visibleIncoming)
                                    }
                                }
                        }.id(row.id)
                    }
                }.padding(RelayMetrics.Spacing.xxl).scrollTargetLayout()
            }.defaultScrollAnchor(.bottom).scrollPosition(id: $visibleMessageID, anchor: .bottom)
                .onChange(
                    of: MessageScrollInputs(threadID: threadID, lastID: rows.last?.id, target: searchTarget),
                    initial: true
                ) {
                    previous, current in
                    switch MessageScrollInputs.move(
                        from: previous, to: current, rowIDs: Set(rows.map(\.id)),
                        visible: visibleMessageID, lastOutgoing: rows.last?.outgoing == true)
                    {
                    case .target(let id):
                        visibleMessageID = id
                        searchTarget = nil
                    case .bottom: visibleMessageID = rows.last?.id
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
                    HStack(spacing: RelayMetrics.Spacing.s) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                            .accessibilityHidden(true)
                        Text(L10n.render("일부 내용을 불러오지 못했어요")).foregroundStyle(.secondary)
                        Button(L10n.render("다시 불러오기")) { open(threadID) }.buttonStyle(.link)
                    }.font(.caption)
                }
                if let local = row.local {
                    OutgoingMessageStatus(message: local, model: model, linkedToHistory: row.message != nil)
                } else {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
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
            Text(RelayFormat.messageSeparator(timestamp)).font(.callout.weight(.medium))
                .foregroundStyle(RelayStatusColor.supporting).fixedSize()
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }.padding(.vertical, RelayMetrics.Spacing.m)
    }
    private func copyNumber(_ number: String) {
        NSPasteboard.relay.clearContents()
        NSPasteboard.relay.setString(number, forType: .string)
    }
}

struct CommunicationsGate<Content: View>: View {
    @ObservedObject var service: ProductService
    let feature: ProductFeature
    var pairings: PairedDeviceStore? = nil
    var hasCachedContent = false
    @ViewBuilder let content: () -> Content
    var body: some View {
        if service.allows(feature), feature != .messages || service.status?.messagesReady == true {
            content()
        } else if hasCachedContent, !service.isConnected,
            service.preferences.policy.permits(feature),
            service.status?.policy[feature.rawValue] != false
        {
            VStack(spacing: 0) {
                Label(L10n.render("마지막 확인된 내용을 표시 중"), systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary).padding(RelayMetrics.Spacing.m)
                content()
            }
        } else {
            ContentUnavailableView {
                Label(
                    service.isConnected ? L10n.render("폰에서 권한을 확인하세요") : L10n.render("폰을 연결해 주세요"),
                    systemImage: service.isConnected ? "lock" : "iphone")
            } description: {
                Text(
                    feature == .messages
                        ? L10n.render("문자를 보려면 폰 연결과 문자 권한이 필요해요.") : L10n.render("최근 통화와 연락처를 보려면 폰 연결과 전화 권한이 필요해요."))
            } actions: {
                if service.isConnected {
                    Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: feature) }
                } else {
                    if let pairings {
                        PhoneConnectButton(service: service, pairings: pairings)
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button(L10n.render("폰 연결하기")) { ShellNavigation.shared.connectPhone() }
                            .buttonStyle(.borderedProminent)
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

    enum Move: Equatable { case target(String), bottom, stay }

    static func move(
        from previous: Self, to current: Self, rowIDs: Set<String>, visible: String?,
        lastOutgoing: Bool
    ) -> Move {
        if let target = current.target, rowIDs.contains(target) { return .target(target) }
        if previous.threadID != current.threadID { return .bottom }
        if previous.lastID != current.lastID,
            previous.lastID == nil || visible == previous.lastID || lastOutgoing
        {
            return .bottom
        }
        return .stay
    }
}

struct MessageReadExposure: Equatable {
    let thread: String
    let time: Int64

    @MainActor func observer(_ current: Binding<Self?>) -> some View {
        Color.clear.onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return false }
            return CGRect(origin: .zero, size: proxy.size).intersects(viewport)
        } action: { visible in
            if visible {
                current.wrappedValue = self
            } else if current.wrappedValue == self {
                current.wrappedValue = nil
            }
        }
        .onDisappear { if current.wrappedValue == self { current.wrappedValue = nil } }
    }
}

private struct PhoneReadIndicator: View {
    let model: ProductPhoneModel
    @ObservedObject var collection: ProductCollections
    let device: String
    let exposure: MessageReadExposure?
    @State private var lastAction: String?
    @State private var sending = false

    var body: some View {
        let thread = exposure.flatMap(model.displayedUnread)
        let revision = thread != nil && collection.notificationActionsAllowed ? collection.notificationRevision : nil
        Text(sending ? L10n.render("폰에서 확인 중") : L10n.render("Mac에서만 읽음"))
            .font(.caption).foregroundStyle(.secondary).fixedSize()
            .help(L10n.render("폰의 메시지 앱이 이 대화의 읽음 처리를 확인하지 않았습니다."))
            .onChange(of: revision, initial: true) { _, current in
                guard current != nil, let thread,
                    let item = NotificationRoute.readTarget(
                        for: thread,
                        in: model.threads, notifications: collection.notifications),
                    let action = item.readAction, lastAction != action.id
                else { return }
                lastAction = action.id
                sending = true
                Task {
                    defer { sending = false }
                    if await collection.performNotificationAction(id: item.id, actionID: action.id, target: device),
                        device == model.seenDevice
                    {
                        await model.refreshMessages(includeHistory: false, force: true)
                    }
                }
            }
    }
}
