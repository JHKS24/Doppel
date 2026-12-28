import AndroidRelayCore
import AppKit
import SwiftUI

struct ClipboardWorkspace: View {
    let root: ProductRoot
    @ObservedObject var preferences: ProductPreferences
    @ObservedObject var history: ClipboardHistoryStore
    @ObservedObject var automation: ClipboardObservationCoordinator
    @Binding var draft: String
    let isReceiving: Bool
    let phoneStatus: ProductStatus?
    let connected: Bool
    let copyFromMac: () -> Void
    let receiveFromPhone: () async -> ClipboardReceiveCompletion
    let cancelReceive: () -> Void

    init(
        root: ProductRoot, draft: Binding<String>, isReceiving: Bool, phoneStatus: ProductStatus?,
        connected: Bool, copyFromMac: @escaping () -> Void,
        receiveFromPhone: @escaping () async -> ClipboardReceiveCompletion,
        cancelReceive: @escaping () -> Void
    ) {
        self.root = root
        _preferences = ObservedObject(wrappedValue: root.preferences)
        _history = ObservedObject(wrappedValue: root.clipboardHistory)
        _automation = ObservedObject(wrappedValue: root.clipboardHistory.automation)
        _draft = draft
        self.isReceiving = isReceiving
        self.phoneStatus = phoneStatus
        self.connected = connected
        self.copyFromMac = copyFromMac
        self.receiveFromPhone = receiveFromPhone
        self.cancelReceive = cancelReceive
        let search = Kept(wrappedValue: "", "clipboard.search", in: root.keptPlaces)
        _search = search
        _lastSearch = State(initialValue: search.wrappedValue)
        _selectedID = Kept(wrappedValue: nil, "clipboard.selection", in: root.keptPlaces)
    }

    @Kept private var search: String
    @AppStorage("clipboard.filter") private var filter: ClipboardHistoryFilter = .all
    @State private var visibleItems: [ClipboardHistoryItem] = []
    @State private var isSearching = false
    @State private var lastSearch: String
    @Kept private var selectedID: String?
    @State private var showsPreview = false
    @FocusState private var listFocused: Bool
    @State private var pictureScale = 1.0
    @State private var imageHovered = false
    @State private var feedback = ClipboardCopyFeedback()
    @State private var copyTask: Task<Void, Never>?
    private var notice: ClipboardNoticeState {
        get { history.workspaceNotice }
        nonmutating set { history.workspaceNotice = newValue }
    }
    @State private var editor = ClipboardEditorDraft()
    @State private var working = false
    @State private var showingClearConfirmation = false
    @State private var showingCustomLimit = false
    @State private var customLimit = ""

    private struct SearchRequest: Equatable {
        let revision: Int
        let query: String
        let filter: ClipboardHistoryFilter
        let enabled: Bool
    }
    private var searchRequest: SearchRequest {
        SearchRequest(
            revision: history.itemsRevision, query: search, filter: filter,
            enabled: preferences.policy.permits(.clipboard))
    }
    private var busy: Bool { working || isReceiving || history.manualReceive.isActive }
    private var localBusy: Bool { working }
    private var receiving: Bool { isReceiving }
    private var images: ImageClipboardController? { root.imageClipboard }

    var body: some View {
        Group {
            if !preferences.policy.permits(.clipboard) {
                ContentUnavailableView {
                    Label(L10n.render("클립보드가 꺼져 있어요"), systemImage: "doc.on.clipboard")
                } actions: {
                    FeatureOffActions(service: root.service, feature: .clipboard)
                }
            } else {
                VStack(spacing: 0) {
                    historyHeader.padding(.top, RelayMetrics.Spacing.l)
                    Divider()
                    if protectedCopy != nil
                        || (history.current != nil && !history.items.contains { $0.id == history.current?.item.id })
                    {
                        currentCard.padding(.horizontal, RelayMetrics.Spacing.xxl).padding(
                            .vertical, RelayMetrics.Spacing.l)
                    } else {
                        captureState.padding(.horizontal, RelayMetrics.Spacing.xxl)
                    }
                    historyNotices
                    historyList
                }
                .background {
                    if let images {
                        ClipboardImageNoticeObserver(
                            controller: images, forward: { showNotice($0) }, withdraw: { withdrawNotice($0) }
                        )
                        .id(ObjectIdentifier(images))
                    }
                }
            }
        }
        .navigationTitle(L10n.render("클립보드"))
        .modifier(
            WorkspaceToolbar(
                title: L10n.render("클립보드"), text: $search, prompt: L10n.render("기록 검색"),
                minimumWidth: 760
            ) { compact in
                RelayViewChoice(
                    title: L10n.render("기록 필터"), choices: ClipboardHistoryFilter.allCases, selection: $filter
                ) { $0.title }
                .controlSize(compact ? .small : .regular)
            }
        )
        .task(id: searchRequest) {
            guard searchRequest.enabled else {
                visibleItems = []
                selectedID = nil
                isSearching = false
                return
            }
            isSearching = true
            if lastSearch != search {
                do { try await Task.sleep(for: .milliseconds(ClipboardTuning.searchDebounceMilliseconds)) } catch {
                    return
                }
            }
            lastSearch = search
            let rows = await history.searchInBackground(search, filter: filter)
            guard !Task.isCancelled else { return }
            isSearching = false
            guard let rows else { return }
            reconcileSelection(in: rows)
            visibleItems = rows
        }
        .task(id: notice.expiration) {
            guard let revision = notice.expiration else { return }
            do { try await Task.sleep(for: .seconds(ClipboardTuning.noticeSeconds)) } catch { return }
            if let next = notice.expired(revision: revision) { notice = next }
        }
        .onChange(of: preferences.policy.permits(.clipboard)) { _, enabled in
            if !enabled {
                clearNotice()
                editor.isOpen = false
                showsPreview = false
            }
        }
        .onChange(of: selectedID) { _, id in
            pictureScale = 1
            if id == nil { showsPreview = false }
        }
        .onDisappear {
            showsPreview = false
            feedback.clear()
            clearNotice()
        }
        .confirmationDialog(
            L10n.render("기록을 지울까요?"), isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.render("기록 지우기"), role: .destructive) { clearHistory() }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("고정된 항목은 남아요."))
        }
        .sheet(isPresented: $showingCustomLimit) { customLimitEditor }
        .sheet(isPresented: $editor.isOpen) {
            ClipboardEditor(
                item: editor.item, history: history, text: $editor.text,
                canSend: canSend && (editor.item?.kind != .image || images != nil), busy: busy, localBusy: localBusy,
                loadNote: editor.note, loadMac: loadEditorFromMac,
                copy: copyEditor, send: sendEditor, close: { editor.isOpen = false })
        }
    }

    private var currentCard: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RelayMetrics.Spacing.xl) {
                    currentPreview
                    currentActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                    currentPreview
                    currentActions
                }
            }
            captureState
        }.padding(RelayMetrics.Spacing.xl)
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
            .overlay { RoundedRectangle(cornerRadius: RelayMetrics.Radius.card).stroke(.quaternary) }
    }

    @ViewBuilder private var deliveryState: some View {
        if working || receiving { ProgressView().controlSize(.small) }
        Text(statusLine).font(.callout).foregroundStyle(RelayStatusColor.supporting).lineLimit(1).help(statusLine)
        if receiving { Button(L10n.render("취소"), action: cancelReceive).buttonStyle(RelayActionButtonStyle()) }
    }

    @ViewBuilder private var captureState: some View {
        if preferences.policy.permitsClipboard(.phoneToMac) {
            ClipboardPhoneCaptureRow(
                service: root.service, capture: history.foregroundCapture,
                automatic: preferences.policy.permitsAutomaticClipboard(.phoneToMac))
        }
    }

    private var protectedCopy: ClipboardHistorySource? { history.current == nil ? automation.protectedCopy : nil }

    private var currentPreview: some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            if let current = history.current {
                if current.item.kind == .image {
                    Button {
                        selectedID = current.item.id
                        showsPreview = true
                    } label: {
                        ClipboardThumbnail(item: current.item, history: history, edge: 56, width: 96)
                    }.buttonStyle(.plain).disabled(!visibleItems.contains { $0.id == current.item.id })
                        .accessibilityLabel(L10n.render("미리보기")).help(L10n.render("미리보기"))
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Text(L10n.render("현재 클립보드")).font(.headline)
                        Text(current.source.title + "  " + RelayFormat.listDate(current.copiedAt))
                            .font(.callout).foregroundStyle(RelayStatusColor.supporting).help(
                                RelayFormat.dayAndTime(current.copiedAt))
                    }.lineLimit(1)
                    if current.item.kind == .image {
                        Text(L10n.render("이미지") + "  " + RelayFormat.byteCount(Int64(current.item.byteCount)))
                    } else {
                        Text(String((current.item.previewText ?? "").prefix(ClipboardTuning.currentPreviewCharacters)))
                            .lineLimit(ClipboardTuning.currentPreviewLines)
                    }
                    if current.isOnPhone || current.source == .phone {
                        Label(
                            current.source == .phone ? L10n.render("Mac에도 있음") : L10n.render("폰으로 전송됨"),
                            systemImage: "checkmark"
                        )
                        .font(.callout).foregroundStyle(RelayStatusColor.success)
                    }
                }
            } else if let source = protectedCopy {
                Label(
                    source == .phone
                        ? L10n.render("폰에서 받은 민감한 내용은 기록에 저장하지 않아요")
                        : L10n.render("민감한 내용은 자동 공유하거나 기록에 저장하지 않아요"), systemImage: "lock"
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L10n.render("새로 복사한 내용이 여기에 표시돼요")).foregroundStyle(.secondary)
            }
        }.frame(minWidth: RelayMetrics.Size.clipboardPreviewMinWidth, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var currentActions: some View {
        if protectedCopy == .mac {
            Button(L10n.render("이번 한 번 보내기"), action: sendCurrentMac)
                .buttonStyle(RelayActionButtonStyle(prominent: true)).disabled(!canSend || busy)
                .help(L10n.render("기록에 남기지 않고 지금 한 번만 폰으로 보내요"))
        } else {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if history.current?.item.kind != .image {
                    Button(L10n.render("편집")) { edit(history.current?.item) }
                        .buttonStyle(RelayActionButtonStyle()).disabled(localBusy)
                }
                if let current = history.current {
                    Group {
                        if current.isOnPhone || current.source == .phone {
                            Button(L10n.render("다시 보내기")) { send(current.item) }.buttonStyle(RelayActionButtonStyle())
                        } else {
                            Button(L10n.render("폰으로 보내기")) { send(current.item) }.buttonStyle(
                                RelayActionButtonStyle(prominent: true))
                        }
                    }.disabled(!canSend || busy || (current.item.kind == .image && images == nil))
                }
            }
        }
    }

    private var historyHeader: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Button {
                startReceive()
            } label: {
                Label(L10n.render("폰에서 가져오기"), systemImage: "iphone")
            }.buttonStyle(RelayActionButtonStyle()).disabled(!canReceive || busy)
                .help(
                    preferences.policy.clipboardPhoneToMac
                        ? L10n.render("폰에서 복사한 내용을 지금 가져와요")
                        : L10n.render("폰 → Mac 공유가 꺼져 있어요"))
            if isSearching || history.operationState == .saving {
                ProgressView().controlSize(.small).accessibilityLabel(
                    isSearching ? L10n.render("기록 검색 중") : L10n.render("기록 저장 중"))
            }
            deliveryState
            Spacer(minLength: 0)
            Button(action: togglePreview) {
                Text(showsPreview ? L10n.render("미리보기 닫기") : L10n.render("미리보기")).frame(width: 90, height: 25)
            }.buttonStyle(RelayActionButtonStyle()).disabled(visibleItems.isEmpty)
                .help(L10n.render("미리보기 (스페이스바)")).accessibilityIdentifier("clipboard.preview")
            Menu {
                Text(L10n.render("저장한 항목 \(history.items.count)개"))
                retentionMenu
                Divider()
                Button(L10n.render("지금 Mac 클립보드 보내기"), action: sendCurrentMac)
                    .disabled(!canSend || busy).keyboardShortcut("c", modifiers: [.command, .shift])
                syncMenu
                Divider()
                Button(L10n.render("고정하지 않은 기록 지우기"), role: .destructive) { showingClearConfirmation = true }
                    .disabled(localBusy || history.operationState == .saving || !history.canClearUnpinned)
            } label: {
                WorkspaceMenuLabel(title: L10n.render("관리"))
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayActionButtonStyle())
            .fixedSize().help(L10n.render("기록 설정"))
        }.padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.l)
    }

    @ViewBuilder private var historyNotices: some View {
        if ClipboardHistoryLoadNotice.notice(for: history.loadState) != nil, !history.items.isEmpty {
            ClipboardHistoryLoadBanner(history: history)
                .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
            clipboardKeyRecovery.padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
        } else if case .failed(let failure) = history.operationState {
            Label(
                ClipboardHistoryOperationPresentation.message(
                    failure, pinnedCount: history.items.filter(\.isPinned).count),
                systemImage: ClipboardHistoryOperationPresentation.isLimit(failure)
                    ? "info.circle" : "exclamationmark.triangle"
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
        }
    }

    @ViewBuilder private var clipboardKeyRecovery: some View {
        if RelayIdentity.current.isClone, history.loadState == .locked {
            KeychainRecoveryRow(recovery: root.keychainRecovery, scope: .clipboardHistory)
        }
    }

    private var previewItem: ClipboardHistoryItem? {
        showsPreview ? visibleItems.first { $0.id == selectedID } : nil
    }

    private func togglePreview() {
        if selectedID == nil { selectedID = visibleItems.first?.id }
        pictureScale = 1
        showsPreview.toggle()
        listFocused = true
    }

    private func preview(_ item: ClipboardHistoryItem) -> some View {
        GeometryReader { area in
            ScrollView([.horizontal, .vertical]) {
                ClipboardThumbnail(item: item, history: history, edge: 1_500, fitsContainer: true)
                    .frame(width: area.size.width * pictureScale, height: area.size.height * pictureScale)
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Button {
                        pictureScale = max(1, pictureScale - 0.5)
                    } label: {
                        Label(L10n.render("축소"), systemImage: "minus.magnifyingglass").labelStyle(.iconOnly)
                    }.disabled(pictureScale <= 1)
                    Button(L10n.render("맞춤")) { pictureScale = 1 }
                    Button {
                        pictureScale = min(4, pictureScale + 0.5)
                    } label: {
                        Label(L10n.render("확대"), systemImage: "plus.magnifyingglass").labelStyle(.iconOnly)
                    }.disabled(pictureScale >= 4)
                }.buttonStyle(RelayActionButtonStyle()).padding(RelayMetrics.Spacing.m).background(
                    .regularMaterial, in: Capsule()
                )
                .opacity(imageHovered || pictureScale > 1 ? 1 : 0).padding(.bottom, RelayMetrics.Spacing.l)
            }
            .onHover { imageHovered = $0 }
        }.frame(height: 300).id(item.id)
    }

    @ViewBuilder private var historyList: some View {
        if visibleItems.isEmpty, history.items.isEmpty, history.loadState == .loading {
            ProgressView(L10n.render("기록을 불러오는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleItems.isEmpty, history.items.isEmpty,
            let problem = ClipboardHistoryLoadNotice.notice(for: history.loadState, operation: history.operationState)
        {
            ContentUnavailableView {
                Label(problem.title, systemImage: "exclamationmark.triangle")
            } description: {
                if let detail = problem.detail { Text(detail) }
            } actions: {
                ClipboardHistoryRetryButton(history: history)
                clipboardKeyRecovery.frame(maxWidth: 420)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSearching && visibleItems.isEmpty {
            ProgressView(L10n.render("기록 검색 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleItems.isEmpty {
            ContentUnavailableView {
                Label(
                    search.isEmpty
                        ? (filter == .all ? L10n.render("클립보드 기록이 없어요") : L10n.render("이 종류의 기록이 없어요"))
                        : L10n.render("검색 결과가 없어요"),
                    systemImage: search.isEmpty ? "clock" : "magnifyingglass")
            } actions: {
                if history.items.isEmpty, search.isEmpty { Button(L10n.render("편집")) { edit(nil) }.disabled(localBusy) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                historyRows
                    .startsAt(self.selectedID, in: proxy)
                    .task(id: showsPreview ? selectedID : nil) {
                        guard showsPreview, let id = selectedID else { return }
                        await Task.yield()
                        if !Task.isCancelled { proxy.scrollTo(id) }
                    }
            }
        }
    }

    private var historyRows: some View {
        List(selection: $selectedID) {
            ForEach(visibleItems) { item in
                VStack(spacing: RelayMetrics.Spacing.xs) {
                    ClipboardHistoryRow(
                        item: item, history: history,
                        copied: feedback.isVisible(for: item.id, at: Date()), selected: selectedID == item.id,
                        canSend: canSend && !busy && (item.kind != .image || images != nil),
                        previewOpen: showsPreview
                    ) { handle($0, item: item) }
                    if showsPreview, item.id == selectedID, item.kind == .image {
                        preview(item).padding(.bottom, RelayMetrics.Spacing.m)
                    }
                }.tag(item.id).relayPageListRow()
            }
        }.listStyle(.inset)
            .focused($listFocused)
            .help(
                showsPreview
                    ? L10n.render("누르면 미리보기, 스페이스바로 닫기")
                    : L10n.render("누르면 다시 복사, 더블클릭이나 Return으로 편집, Delete로 지우기")
            )
            .onDeleteCommand { selectedAction(.deleteKey) }
            .onKeyPress(.escape) {
                guard showsPreview else { return .ignored }
                showsPreview = false
                return .handled
            }
            .onKeyPress(.space) {
                guard !visibleItems.isEmpty else { return .ignored }
                togglePreview()
                return .handled
            }
            .onKeyPress(.return) {
                guard selectedID != nil else { return .ignored }
                selectedAction(.returnKey)
                return .handled
            }
    }

    private var syncMenu: some View {
        Menu {
            Toggle(
                L10n.render("클립보드 자동 공유"),
                isOn: Binding(
                    get: { preferences.policy.automaticClipboard },
                    set: { preferences.setAutomaticClipboard($0) })
            ).disabled(!preferences.canEdit)
            Section(L10n.render("공유 방향")) {
                directionToggle(.macToPhone)
                directionToggle(.phoneToMac)
            }
            if connected, preferences.policy.permitsAutomaticClipboard(.phoneToMac),
                let health = root.service.clipboardDetection?.captureNotice
                    ?? ClipboardCaptureStatePresentation.line(phoneStatus?.clipboardBackground, now: Date())
            {
                Text(health)
            }
            Divider()
            Button(L10n.render("공유 설정 열기")) { SettingsNavigator.open(.clipboard) }
        } label: {
            Text(L10n.render("공유 설정"))
        }
    }

    private func directionToggle(_ direction: ClipboardDirection) -> some View {
        Toggle(
            direction == .macToPhone ? L10n.render("Mac → 폰") : L10n.render("폰 → Mac"),
            isOn: Binding(
                get: { preferences.policy.permitsClipboard(direction) },
                set: { preferences.setClipboardDirection(direction, enabled: $0) }
            )
        ).disabled(!preferences.canEdit)
    }

    private var statusLine: String {
        if connected, phoneStatus?.isPrimaryMac == false { return FeatureOffReason.primaryMac.detail }
        return ClipboardWorkspaceStatus.line(
            notice: images?.progress(for: notice.text).map(L10n.render) ?? notice.text,
            automatic: previewItem != nil && selectedID != history.current?.item.id
                ? nil
                : ClipboardAutomaticDeliveryStatus.text(
                    lastDelivery: automation.lastDelivery,
                    pending: automation.hasPendingDelivery, canDeliver: canSend,
                    captureFailed: automation.captureFailed,
                    captureIssue: automation.captureIssue),
            connected: connected, phoneSharingOn: phoneStatus?.policy["clipboard"] == true, busy: working,
            receiving: receiving, directionOff: ClipboardWorkspaceStatus.directionOff(preferences.policy))
    }

    private func handle(_ action: ClipboardRowAction, item: ClipboardHistoryItem) {
        selectedID = item.id
        switch action {
        case .preview:
            showsPreview = true
            listFocused = true
        case .copy:
            listFocused = true
            copy(item)
        case .edit:
            if item.kind == .image { showsPreview = true } else { edit(item) }
        case .send: send(item)
        case .togglePin:
            Task {
                do { try await history.setPinned(!item.isPinned, id: item.id) } catch {
                    showNotice(L10n.render("기록을 변경하지 못했어요. 다시 시도해 주세요."))
                }
            }
        case .delete:
            Task {
                do { try await history.delete(id: item.id) } catch {
                    showNotice(L10n.render("기록을 지우지 못했어요. 다시 시도해 주세요."))
                }
            }
        }
    }

    private func selectedAction(_ trigger: ClipboardRowTrigger) {
        if let item = visibleItems.first(where: { $0.id == selectedID }) {
            handle(ClipboardRowPolicy.action(for: trigger), item: item)
        }
    }

    private func reconcileSelection(in rows: [ClipboardHistoryItem]) {
        guard let selectedID, !rows.contains(where: { $0.id == selectedID }) else { return }
        if !rows.isEmpty, !history.items.contains(where: { $0.id == selectedID }),
            let index = visibleItems.firstIndex(where: { $0.id == selectedID })
        {
            self.selectedID = rows[min(index, rows.count - 1)].id
        } else {
            self.selectedID = nil
            showsPreview = false
        }
    }

    private func copy(_ item: ClipboardHistoryItem) {
        copyTask?.cancel()
        copyTask = Task {
            let success = await history.restoreInBackground(item, to: SystemClipboardHistoryWriter())
            guard !Task.isCancelled else { return }
            feedback.record(id: item.id, succeeded: success, at: Date())
            if !success { showNotice(L10n.render("복사하지 못했어요. 다시 시도해 주세요.")) }
            do { try await Task.sleep(for: .seconds(ClipboardTuning.copiedFeedbackSeconds)) } catch { return }
            feedback.clear()
        }
    }

    private func edit(_ item: ClipboardHistoryItem?) {
        guard !localBusy else { return }
        editor.open(item)
    }

    private func loadEditorFromMac() {
        guard ClipboardPrivacy.permits(.relay) else {
            editor.note = L10n.render("이 복사 내용은 공유할 수 없어요")
            return
        }
        copyFromMac()
        guard !draft.isEmpty else {
            editor.note = L10n.render("클립보드에 텍스트가 없어요")
            return
        }
        editor.note = nil
        editor.text = draft
    }

    private func copyEditor() {
        if let item = editor.item, item.kind == .image {
            copy(item)
        } else {
            let text = editor.text
            copyTask?.cancel()
            copyTask = Task {
                let success = await SystemClipboardHistoryWriter().writeText(text)
                guard !Task.isCancelled else { return }
                if success {
                    draft = text
                    showNotice(L10n.render("복사됨"))
                    _ = try? await history.addText(text)
                } else {
                    showNotice(L10n.render("복사하지 못했어요. 다시 시도해 주세요."))
                }
            }
        }
        editor.isOpen = false
    }

    private func sendEditor() {
        guard canSend, !busy else { return }
        if let item = editor.item, item.kind == .image {
            send(item)
            editor.isOpen = false
        } else {
            sendText(editor.text)
        }
    }

    private func send(_ item: ClipboardHistoryItem) {
        guard canSend, !busy else { return }
        working = true
        Task {
            defer { working = false }
            let result = await MirrorClipboardActions.send(item, root: root)
            showNotice(ClipboardDeliveryPresentation.message(result))
        }
    }

    private func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        guard !ClipboardEditorLimits.exceedsTransfer(text) else {
            editor.note = L10n.render("복사 내용이 너무 커요. 내용을 줄여 다시 보내 주세요.")
            return
        }
        let service = root.service
        guard let device = service.status?.deviceID else {
            editor.note = ClipboardDeliveryPresentation.message(.locallyRefused(.disconnected))
            return
        }
        draft = text
        editor.note = nil
        working = true
        let epoch = service.identityEpoch
        Task {
            defer { working = false }
            let result: ClipboardDeliveryResult
            do {
                result = try await ClipboardManualTextSender.send(text, service: service, deviceID: device) {
                    MirrorClipboardActions.canSend(root) && service.identityEpoch == epoch
                }
            } catch { result = ClipboardManualTextSender.result(for: error) }
            if ClipboardDeliveryPresentation.marksOnPhone(result), MirrorClipboardActions.canSend(root),
                service.identityEpoch == epoch, service.status?.deviceID == device
            {
                history.markTextSentToPhone(text)
            }
            editor.finished(result, sent: text)
            if !editor.isOpen { showNotice(ClipboardDeliveryPresentation.message(result)) }
        }
    }

    private func sendCurrentMac() {
        guard canSend, !busy else { return }
        let identity = root.service.identityEpoch
        working = true
        Task {
            defer { working = false }
            if let outcome = await PhoneUtilities.perform(
                for: identity,
                current: { root.service.identityEpoch }, root.sendCurrentClipboard)
            {
                showNotice(outcome.message)
            }
        }
    }

    private func clearHistory() {
        Task {
            do { _ = try await history.deleteAllKeepingPinned() } catch {
                showNotice(L10n.render("기록을 지우지 못했어요. 다시 시도해 주세요."))
            }
        }
    }

    private func startReceive() {
        let owner = history
        guard let request = owner.manualReceive.requestIfIdle(receiving: isReceiving) else { return }
        clearNotice()
        Task {
            guard owner.manualReceive.tracks(request) else { return }
            let completion = await receiveFromPhone()
            if let line = owner.manualReceive.finished(completion, request: request),
                let next = owner.workspaceNotice.showing(line)
            {
                owner.workspaceNotice = next
            }
        }
    }
    private func showNotice(_ value: String) {
        if let next = notice.showing(value) { notice = next }
    }

    private func clearNotice() {
        if let next = notice.cleared() { notice = next }
    }

    private func withdrawNotice(_ value: String) {
        if let next = notice.withdrawn(value) { notice = next }
    }

    private var retentionMenu: some View {
        let limit = ClipboardRetentionChoices.normalized(history.retentionLimit)
        return Menu {
            ForEach(ClipboardRetentionChoices.presets, id: \.self) { value in
                Button {
                    setLimit(value)
                } label: {
                    if limit == value {
                        Label(ClipboardRetentionLabel.title(value), systemImage: "checkmark")
                    } else {
                        Text(ClipboardRetentionLabel.title(value))
                    }
                }
            }
            Button {
                customLimit = String(limit)
                showingCustomLimit = true
            } label: {
                if !ClipboardRetentionChoices.presets.contains(limit) {
                    Label(L10n.render("사용자 지정, \(limit)개"), systemImage: "checkmark")
                } else {
                    Text(L10n.render("사용자 지정"))
                }
            }
        } label: {
            Label(L10n.render("\(ClipboardRetentionLabel.title(limit)) 보관"), systemImage: "archivebox")
        }
        .disabled(!preferences.canEdit)
        .accessibilityLabel(L10n.render("기록 보관 개수 \(ClipboardRetentionLabel.title(limit))"))
    }

    private var customLimitEditor: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Text(L10n.render("보관 개수")).font(.headline)
            TextField(L10n.render("1에서 50 사이의 숫자"), text: $customLimit)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(L10n.render("사용자 지정 보관 개수"))
                .onSubmit(applyCustomLimit)
            Text(L10n.render("고정 항목을 포함해 최대 50개까지 보관해요")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.render("취소")) { showingCustomLimit = false }.relayCancelAction()
                Button(L10n.render("적용"), action: applyCustomLimit)
                    .relayDefaultAction()
                    .disabled(ClipboardRetentionChoices.parseCustom(customLimit) == nil)
            }
        }
        .padding(RelayMetrics.Spacing.xxl)
        .frame(minWidth: RelayMetrics.Size.inspectorMinWidth, idealWidth: RelayMetrics.Size.clipboardLimitIdealWidth)
        .staysWhenChanged(customLimit)
    }

    private var canSend: Bool {
        preferences.policy.permitsClipboard(.macToPhone) && connected && phoneStatus?.policy["clipboard"] == true
            && phoneStatus?.isPrimaryMac != false
    }
    private var canReceive: Bool {
        preferences.policy.permitsClipboard(.phoneToMac) && connected && phoneStatus?.policy["clipboard"] == true
            && phoneStatus?.isPrimaryMac != false
    }
    private func applyCustomLimit() {
        guard let value = ClipboardRetentionChoices.parseCustom(customLimit) else { return }
        setLimit(value)
        showingCustomLimit = false
    }
    private func setLimit(_ value: Int) {
        preferences.setClipboardHistoryLimit(ClipboardRetentionChoices.normalized(value))
    }
}

private struct ClipboardHistoryRetryButton: View {
    let history: ClipboardHistoryStore
    @State private var retrying = false
    var body: some View {
        Button(L10n.render("다시 시도")) {
            retrying = true
            Task {
                defer { retrying = false }
                try? await history.reload()
            }
        }.disabled(retrying)
    }
}

private struct ClipboardPhoneCaptureRow: View {
    @ObservedObject var service: ProductService
    @ObservedObject var capture: ClipboardForegroundCaptureController
    let automatic: Bool
    @State private var request: Task<Void, Never>?

    private var background: ProductClipboardBackground? {
        service.isConnected ? service.status?.clipboardBackground : nil
    }
    private var eligible: Bool {
        ClipboardForegroundCapturePresentation.isEligible(
            localRoute: service.activeTransport == .local && service.connection.adbSnapshot != nil,
            connected: service.isConnected, clipboardAllowed: service.allows(.clipboard), receiveEnabled: true,
            backgroundActive: background?.active == true)
    }

    var body: some View {
        let health =
            !automatic || background?.captureState == .healthy || background?.captureState == .waiting
            ? nil : ClipboardCaptureStatePresentation.line(background, now: Date())
        let active = ClipboardForegroundCapturePresentation.isActive(capture.state)
        let captureText = ClipboardForegroundCapturePresentation.text(capture.state)
        if service.clipboardDetection?.captureNotice != nil || health != nil || active || captureText != nil || eligible
        {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    labels(health, captureText)
                    Spacer(minLength: 0)
                    actions(active)
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    labels(health, captureText)
                    actions(active)
                }
            }.controlSize(.small)
        }
    }

    @ViewBuilder private func labels(_ health: String?, _ captureText: String?) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
            if let detection = service.clipboardDetection, let notice = detection.captureNotice {
                Text(notice).foregroundStyle(
                    detection.phoneLabel == .needed ? RelayStatusColor.warning : RelayStatusColor.supporting)
                if let guidance = detection.guidance { Text(guidance).foregroundStyle(RelayStatusColor.supporting) }
            } else if let health, let state = background?.captureState {
                Label(health, systemImage: symbol(ClipboardCaptureStatePresentation.tone(state)))
                    .foregroundStyle(
                        ClipboardCaptureStatePresentation.tone(state) == .problem
                            ? RelayStatusColor.warning : Color.secondary)
            }
            if let captureText {
                Text(captureText).foregroundStyle(.secondary)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func actions(_ active: Bool) -> some View {
        if active {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                ProgressView().controlSize(.small)
                Button(L10n.render("취소")) {
                    capture.cancel()
                    request?.cancel()
                    request = nil
                }
            }
        } else if eligible {
            Button(L10n.render("폰 앱을 열어 클립보드 가져오기")) {
                request = Task { _ = await capture.request(service: service) }
            }.buttonStyle(RelayActionButtonStyle())
        }
    }

    private func symbol(_ tone: ClipboardCaptureStatePresentation.Tone) -> String {
        switch tone {
        case .normal: "iphone"
        case .privacy: "lock"
        case .problem: "exclamationmark.triangle"
        case .unknown: "questionmark.circle"
        }
    }
}
