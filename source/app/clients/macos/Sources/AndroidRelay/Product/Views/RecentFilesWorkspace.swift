import AndroidRelayCore
import AppKit
import SwiftUI

private struct PhoneFolderScope: Equatable {
    let device: String
    let kind: ProductRecentKind
    let path: String
    let access: String
    let scan: String
    func sameFolder(as other: Self?) -> Bool {
        device == other?.device && kind == other?.kind && path == other?.path && access == other?.access
    }
}
private struct PhoneFolderAccess: Decodable, Sendable { let token: String? }
private struct PhoneFolderCreated: Decodable, Sendable { let name: String }

struct FileWorkspaceFeedback<Work> {
    var message: String? { didSet { retry = nil } }
    private(set) var retry: Work?
    private var waiting: [(device: String, work: Work, directory: URL)] = []

    mutating func wait(_ work: Work, into directory: URL, device: String) {
        waiting.append((device, work, directory))
        message = L10n.render("폰이 다시 연결되면 이어서 받아요")
    }

    mutating func resume(current: String?, connected: Bool) -> [(device: String, work: Work, directory: URL)] {
        guard !waiting.isEmpty, let current else { return [] }
        waiting.removeAll { $0.device != current }
        guard !waiting.isEmpty else {
            message = L10n.render("폰이 바뀌어 작업을 멈췄어요")
            return []
        }
        guard connected else { return [] }
        defer {
            waiting = []
            message = nil
        }
        return waiting
    }

    mutating func block(_ work: Work, issue: FileTransferIssue) {
        message = issue.message(.receive)
        if issue != .connectionChanged { retry = work }
    }

    mutating func selectedAll(partial: Bool) {
        let notice = L10n.render("불러온 항목만 선택했어요. 목록을 새로고침해 주세요.")
        if partial { message = notice } else if message == notice { message = nil }
    }

    mutating func transferChanged() {
        if retry == nil { message = nil }
    }

    func displayed(sender: String, queue: String?) -> String? {
        message ?? (sender.isEmpty ? nil : sender) ?? queue
    }
}

struct RecentFilesWorkspace: View {
    @ObservedObject var root: ProductRoot
    let photos: Bool
    @ObservedObject private var service: ProductService
    private let recent: RecentContentController
    @StateObject private var observation: FileWorkspaceObservation
    @ObservedObject private var queue: FileReceiveQueue
    @ObservedObject private var sender: PhoneFileSender
    @ObservedObject private var receipts: FileReceiptLedger
    @ObservedObject private var preferences: ProductPreferences
    @ObservedObject private var destinationAction: ReceiveDestinationAction
    @AppStorage("photos.showSaved") private var showSaved = false
    @AppStorage("gridView.files") private var filesGrid = false
    @AppStorage("gridView.photos") private var photosGrid = true
    @Kept private var selection: FileSelectionState<String>
    @Kept private var savedSelection: FileSelectionState<UUID>
    @Kept private var history: FileBrowserHistory
    @Kept private var search: String
    @Kept private var savedSearch: String
    @Kept private var album: String
    @State private var dragSource = PhoneFileDragSource()
    @State private var checkedFolder: PhoneFolderScope?
    @State private var folderToken: String?
    @State private var folderCheckFailed = false
    @State private var addingFolder = false
    @State private var choosingDates = false
    @State private var folderName = ""
    @State private var creatingFolder = false
    @State private var newFolderIssue: String?
    @State private var projection = FileBrowserProjection<ProductRecentItem>()
    @State private var destination = ""
    @State private var destinationBookmark: Data?
    @State private var destinationTask: Task<Void, Never>?
    @State private var feedback = FileWorkspaceFeedback<DestinationWork>()
    @State private var pendingWork: DestinationWork?
    @State private var selectingAll = false
    @State private var selectionTask: Task<Void, Never>?
    @State private var sortLoading = false
    @State private var pickerBusy = false
    @State private var clicks = FileClickOwner()
    @FocusState private var browserFocused: Bool

    private enum DestinationWork {
        case receive([ProductRecentItem])
        case share(ProductRecentItem, @MainActor (URL) -> Void)
        case open(ProductRecentItem)

        var items: [ProductRecentItem] {
            switch self {
            case .receive(let items): items
            case .share(let item, _), .open(let item): [item]
            }
        }
    }
    private static let destinationKey = "recent-files-workspace"

    init(root: ProductRoot, photos: Bool) {
        _root = ObservedObject(wrappedValue: root)
        self.photos = photos
        let page = photos ? "photos." : "files."
        _selection = Kept(wrappedValue: .init(), page + "selection", in: root.keptPlaces)
        _savedSelection = Kept(wrappedValue: .init(), "photos.savedSelection", in: root.keptPlaces)
        _history = Kept(wrappedValue: .init(), page + "history", in: root.keptPlaces)
        _search = Kept(wrappedValue: "", page + "search", in: root.keptPlaces)
        _savedSearch = Kept(wrappedValue: "", "photos.savedSearch", in: root.keptPlaces)
        _album = Kept(wrappedValue: "", "photos.album", in: root.keptPlaces)
        service = root.service
        recent = root.recentContent
        _observation = StateObject(wrappedValue: FileWorkspaceObservation(root.recentContent))
        queue = root.recentContent.receiveQueue
        sender = root.recentContent.fileSender
        receipts = root.recentContent.receiveQueue.receipts
        preferences = root.preferences
        destinationAction = root.recentContent.destinationAction
    }

    private var kind: ProductRecentKind { photos ? .photos : .files }
    private var loadScope: String {
        "\(kind.rawValue)-\(recent.catalogRevision(kind) ?? 0)-\(recent.catalogRange(kind).rawValue)-\(photos ? "" : recent.fileFolder)-\(service.status?.deviceID ?? "")-\(recent.sort(kind).rawValue)-\(recent.descending(kind))-\(recent.fileOrder.rawValue)-\(showSaved)-\(service.isConnected)-\(preferences.policy.permits(photos ? .photos : .files))"
    }
    private var page: ProductRecentPage? { recent.pages[kind] }
    private var catalogState: CatalogState? { recent.catalogStates[kind] }
    private var gridView: Binding<Bool> { photos ? $photosGrid : $filesGrid }
    private var fileSort: FileBrowserSort { FileBrowserSort(rawValue: recent.fileOrder.rawValue) ?? .name }
    private var columnSort: FileBrowserSort? { photos ? FileBrowserSort.photoColumn(for: recent.photoSort) : fileSort }
    private var listSelection: Binding<Set<String>> {
        Binding(
            get: { selection.selected },
            set: { ids in
                guard ids != selection.selected, clicks.takes(.list) else { return }
                let click = FileClickInput.current()
                cancelSelectAll()
                selection.updateFromList(ids, order: snapshot.order, extending: click.shift, command: click.command)
            })
    }
    private var snapshot: FileBrowserSnapshot<ProductRecentItem> {
        projection.value(
            key: .init(
                revision: recent.contentRevision,
                scope: kind.rawValue + album + (service.isConnected ? "|live" : "|offline"),
                search: search, sort: photos ? recent.photoSort.rawValue : recent.fileOrder.rawValue,
                descending: recent.descending(kind), language: L10n.language)
        ) {
            let values = (page?.items ?? []).filter {
                (!photos || album.isEmpty || $0.folder == album || $0.folder?.hasPrefix(album + "/") == true)
                    && (search.isEmpty || $0.name.localizedStandardContains(search))
            }
            if photos {
                return service.isConnected
                    ? values
                    : FileBrowserSort.orderedPhotos(values, by: recent.photoSort, descending: recent.photoDescending)
            }
            return fileSort.ordered(
                values, descending: recent.fileDescending,
                phoneVersion: service.isConnected ? service.status?.appVersionCode : nil)
        }
    }
    private var items: [ProductRecentItem] { snapshot.items }
    private var selectedItems: [ProductRecentItem] { snapshot.selected(selection.selected) }
    private var receivable: [ProductRecentItem] { selectedItems.filter { !$0.isDirectory } }
    private var selectedBytes: String {
        RelayFormat.byteCount(
            receivable.reduce(Int64(0)) { total, item in
                let sum = total.addingReportingOverflow(max(0, item.size))
                return sum.overflow ? Int64.max : sum.partialValue
            })
    }
    private var catalogNotice: CatalogStatusPresentation.Notice? {
        CatalogStatusPresentation.notice(
            state: catalogState, failure: recent.catalogFailures[kind], photos: photos,
            inFolder: !photos && !recent.fileFolder.isEmpty, canNarrow: canNarrowRange,
            hasRows: page != nil, hasMore: page?.hasMore == true)
    }
    private var period: Binding<ProductRecentRange> {
        Binding(get: { recent.catalogRange(kind) }, set: { recent.setCatalogRange($0, kind: kind) })
    }
    private var canNarrowRange: Bool { period.wrappedValue == .all }
    private var needsDestination: Bool {
        pendingWork != nil
            && ReceiveDestinationPresentation.needsSelection(
                destinationAction.state,
                pending: destinationAction.pendingItemID, key: Self.destinationKey)
    }

    private var currentPath: String { photos ? album : recent.fileFolder }
    private var folderScope: PhoneFolderScope? {
        guard (!photos || (!showSaved && !album.isEmpty)), sender.canSend(root: root),
            let status = service.status, status.phoneFoldersSupported == true, let access = page?.access,
            let scan = recent.folderScan(kind),
            access == "folder" || access == "all_files" || (photos && access == "granted")
        else { return nil }
        return PhoneFolderScope(device: status.deviceID, kind: kind, path: currentPath, access: access, scan: scan)
    }
    private var currentToken: String? {
        checkedFolder == folderScope ? folderToken : nil
    }
    private var targetsFolder: Bool { !currentPath.isEmpty || (!photos && page?.access == "folder") }
    private var canSendHere: Bool {
        sender.canSend(root: root) && page != nil && (!targetsFolder || currentToken != nil)
    }
    private var sendLabel: String {
        if !targetsFolder { return L10n.render("폰의 다운로드 폴더로 보내기") }
        let name = currentPath.isEmpty ? CatalogStatusPresentation.rootTitle(access: page?.access) : currentPath
        return L10n.render("‘\(name)’에 보내기")
    }

    private func checkFolder(_ scope: PhoneFolderScope?) async {
        checkedFolder = nil
        folderToken = nil
        folderCheckFailed = false
        guard let scope else { return }
        do {
            let response: PhoneFolderAccess = try await service.request(
                "folderAccess",
                parameters: ["kind": scope.kind.rawValue, "folder": scope.path], feature: .files, target: scope.device)
            guard !Task.isCancelled, scope == folderScope else { return }
            folderToken = response.token
        } catch {
            guard !Task.isCancelled, scope == folderScope else { return }
            folderCheckFailed = true
        }
        checkedFolder = scope
    }

    private var folderNotice: PhoneFolderNotice.Reason? {
        guard page != nil, service.isConnected, catalogState != .stale else { return nil }
        if targetsFolder && service.status?.phoneFoldersSupported != true { return .update }
        if photos && targetsFolder && !sender.canSend(root: root) { return .sharingDisabled }
        guard let scope = folderScope, checkedFolder == scope, currentToken == nil else { return nil }
        return folderCheckFailed ? .unavailable : .readOnly
    }

    private var newFolderPanel: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            Label(L10n.render("새 폴더"), systemImage: "folder.badge.plus").font(.headline)
            Text(currentPath.isEmpty ? CatalogStatusPresentation.rootTitle(access: page?.access) : currentPath)
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            TextField(L10n.render("폴더 이름"), text: $folderName).disabled(creatingFolder)
            if let message = newFolderIssue {
                Text(message).foregroundStyle(RelayStatusColor.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if creatingFolder { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.render("취소")) { addingFolder = false }
                    .relayCancelAction().disabled(creatingFolder)
                Button(L10n.render("만들기")) { createFolder() }
                    .relayDefaultAction()
                    .disabled(
                        creatingFolder || currentToken == nil
                            || folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(RelayMetrics.Spacing.xxxl).frame(width: 360).interactiveDismissDisabled(creatingFolder)
            .staysWhenChanged(folderName, saving: creatingFolder)
    }

    private func createFolder() {
        guard let token = currentToken, let scope = folderScope else { return }
        guard let name = FileNamePolicy.phoneFolderName(folderName) else {
            newFolderIssue = L10n.render("폴더 이름의 길이와 특수 문자를 확인해 주세요.")
            return
        }
        creatingFolder = true
        newFolderIssue = nil
        manual {
            defer { creatingFolder = false }
            do {
                let made: PhoneFolderCreated = try await service.request(
                    "createFolder",
                    parameters: ["folderToken": token, "name": name], feature: .files, target: scope.device)
                guard scope.sameFolder(as: folderScope) else { return }
                addingFolder = false
                search = ""
                await recent.refresh(.files, keepingLoaded: true)
                if scope.sameFolder(as: folderScope),
                    let item = items.first(where: { $0.isDirectory && $0.name == made.name })
                {
                    selection.click(item.id, order: snapshot.order)
                }
            } catch ProductError.remote("name_taken") {
                newFolderIssue = L10n.render("같은 이름의 항목이 있어요. 다른 이름을 입력해 주세요.")
            } catch ProductError.remote("permission") {
                addingFolder = false
                await recent.refresh(.files, keepingLoaded: true)
            } catch {
                newFolderIssue = error.localizedDescription
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if photos && showSaved {
                SavedPhotosWorkspace(
                    library: root.savedPhotos, destination: destinationAction,
                    selection: _savedSelection, search: $savedSearch)
            } else {
                pathBar
                Divider()
                if let folderNotice {
                    PhoneFolderNotice(reason: folderNotice) {
                        manual { await recent.refresh(kind, keepingLoaded: true) }
                    }
                }
                browser
                Divider()
                bottomBar
            }
        }
        .task(id: folderScope) { await checkFolder(folderScope) }
        .onChange(of: service.mainDeviceID) { _, _ in addingFolder = false }
        .onChange(of: currentPath) { _, _ in addingFolder = false }
        .sheet(isPresented: $addingFolder) { newFolderPanel }
        .onChange(of: sender.message) { _, _ in feedback.transferChanged() }
        .onChange(of: queue.notice) { _, _ in feedback.transferChanged() }
        .onChange(of: sender.isBusy) { wasBusy, isBusy in
            if isBusy { feedback.message = nil }
            if wasBusy && !isBusy && targetsFolder && service.isConnected {
                manual { await recent.refresh(kind, keepingLoaded: true, everyLoadedPage: true) }
            }
        }
        .navigationTitle(photos ? L10n.render("사진") : L10n.render("파일"))
        .sheet(isPresented: $choosingDates) {
            RecentDatesSheet(range: period.wrappedValue) { period.wrappedValue = $0 }
        }
        .modifier(
            WorkspaceToolbar(
                title: photos ? L10n.render("사진") : L10n.render("파일"),
                text: photos && showSaved ? $savedSearch : $search,
                prompt: photos
                    ? (showSaved ? L10n.render("Mac에 받은 항목 검색") : L10n.render("사진 검색")) : L10n.render("현재 폴더에서 검색"),
                minimumWidth: photos ? (L10n.language == .english ? 880 : 836) : 720,
                compactWidth: photos ? (L10n.language == .english ? 1016 : 872) : 600
            ) { compact in
                if photos && compact {
                    WorkspaceChoiceMenu(title: L10n.render("사진 위치"), choices: [false, true], selection: $showSaved) {
                        $0 ? L10n.render("Mac에 받은 항목") : L10n.render("폰 사진")
                    }
                } else if photos {
                    RelayViewChoice(title: L10n.render("사진 위치"), choices: [false, true], selection: $showSaved) {
                        $0 ? L10n.render("Mac에 받은 항목") : L10n.render("폰 사진")
                    }
                }
                let showsPeriod = !photos || !showSaved
                if showsPeriod && !(compact && photos) { periodBar(compact: false) }
                RecentRefreshButton(root: root, photos: photos)
                if compact {
                    FileTransfersButton(root: root)
                    WorkspaceMoreMenu {
                        if showsPeriod && photos {
                            Picker(L10n.render("기간"), selection: period) {
                                ForEach(ProductRecentRange.fixed, id: \.self) { Text($0.title).tag($0) }
                            }
                            chooseDates
                        }
                        Picker(L10n.render("보기"), selection: gridView) {
                            Label(L10n.render("격자로 보기"), systemImage: "square.grid.2x2").tag(true)
                            Label(L10n.render("목록으로 보기"), systemImage: "list.bullet").tag(false)
                        }
                        if !photos || !showSaved {
                            sortChoices
                            Divider()
                            Button(sendLabel, systemImage: "square.and.arrow.up") {
                                sender.chooseFiles(root: root, folderToken: targetsFolder ? currentToken : nil)
                            }.disabled(!canSendHere)
                        }
                    }
                } else {
                    viewControls(compact: false)
                    if !photos || !showSaved {
                        sortMenu.menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayToolbarIconStyle())
                            .fixedSize()
                        Button {
                            sender.chooseFiles(root: root, folderToken: targetsFolder ? currentToken : nil)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }.help(sendLabel).accessibilityLabel(sendLabel).disabled(!canSendHere)
                    }
                    FileTransfersButton(root: root)
                }
            }
        )
        .sheet(isPresented: Binding(get: { recent.previewItem != nil }, set: { if !$0 { recent.dismissPreview() } })) {
            PhoneFilePreview(root: root, kind: kind, ordered: previewOrder(items))
                .onChange(of: recent.previewItem?.id) { _, id in
                    if let id, selection.selected.count <= 1 { selection.click(id, order: snapshot.order) }
                }
        }
        .task(id: loadScope) {
            guard (!photos || !showSaved), service.isConnected, preferences.policy.permits(photos ? .photos : .files)
            else { return }
            await recent.loadIfNeeded(kind)
        }
        .task(id: "\(loadScope)-\(root.permitsAutomaticContentDownloads)") {
            sortLoading = false
            guard (!photos || !showSaved), service.isConnected, preferences.policy.permits(photos ? .photos : .files),
                root.permitsAutomaticContentDownloads
            else { return }
            await recent.loadIfNeeded(kind, automatic: true)
            if !photos && recent.fileOrder.requiresCompleteScope {
                sortLoading = true
                await recent.loadAll(.files)
                if !Task.isCancelled { sortLoading = false }
            }
            if photos { await recent.warmAfterConnection() }
        }
        .onAppear {
            sender.bind(queue)
            updateDestination()
            history.visit(recent.fileFolder)
        }
        .onDisappear {
            selectionTask?.cancel()
            selectionTask = nil
            selectingAll = false
            destinationTask?.cancel()
            sortLoading = false
            cancelPendingDestination()
        }
        .onChange(of: page == nil ? nil : snapshot.order.ids, initial: true) { _, ids in
            if ids != nil { selection.reconcile(snapshot.order) }
        }
        .onChange(of: photos) { _, _ in
            selection.clear()
            search = ""
            album = ""
        }
        .onChange(of: service.identityEpoch) { _, _ in
            feedback.message = nil
            selection.clear()
            album = ""
            history = FileBrowserHistory()
            cancelPendingDestination()
        }
        .onReceive(service.uiPublication.changes) { resumeAfterReconnect(service.status?.deviceID) }
        .onChange(of: album) { _, _ in
            selection.clear()
            search = ""
        }
        .onChange(of: recent.fileFolder) { _, path in
            history.visit(path)
            selection.clear()
            search = ""
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            updateDestination()
        }
    }

    private var chooseDates: some View {
        let supported = (service.status?.appVersionCode ?? 0) >= ProductRecentRange.datesPhoneVersion
        let range = period.wrappedValue
        return Toggle(
            range.days == nil ? L10n.render("날짜 지정") : range.title,
            isOn: Binding(get: { range.days != nil }, set: { _ in choosingDates = true })
        )
        .disabled(!supported)
        .help(supported ? "" : L10n.render("폰 앱을 업데이트하면 날짜를 지정할 수 있어요."))
    }

    @ViewBuilder private func periodBar(compact: Bool) -> some View {
        Menu {
            Picker(L10n.render("기간"), selection: period) {
                ForEach(ProductRecentRange.fixed, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.inline)
            chooseDates
        } label: {
            WorkspaceMenuLabel(
                title: period.wrappedValue.title, compactIcon: compact && period.wrappedValue != .all ? "calendar" : nil
            )
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayActionButtonStyle())
        .help(period.wrappedValue.title).accessibilityLabel(L10n.render("기간")).accessibilityValue(
            period.wrappedValue.title)
    }

    private var pathBar: some View {
        let path = currentPath
        let rootTitle = CatalogStatusPresentation.rootTitle(
            access: page?.access, album: photos ? path : nil,
            photosLimited: recent.photosLimited)
        return HStack(spacing: RelayMetrics.Spacing.m) {
            Button {
                navigate(CatalogStatusPresentation.parentFolder(of: currentPath))
            } label: {
                pathIcon("arrow.up")
            }.disabled(path.isEmpty).help(L10n.render("상위 폴더")).accessibilityLabel(L10n.render("상위 폴더"))
                .keyboardShortcut(.upArrow, modifiers: .command)
            if !photos {
                Button {
                    recent.fileFolder = history.back()
                } label: {
                    pathIcon("chevron.backward", offset: 1)
                }
                .disabled(!service.isConnected || !history.canGoBack).help(L10n.render("뒤로")).accessibilityLabel(
                    L10n.render("뒤로"))
                Button {
                    recent.fileFolder = history.forward()
                } label: {
                    pathIcon("chevron.forward", offset: -1)
                }
                .disabled(!service.isConnected || !history.canGoForward).help(L10n.render("앞으로")).accessibilityLabel(
                    L10n.render("앞으로"))
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        Group {
                            if path.isEmpty { Text(rootTitle) } else { Button(rootTitle) { navigate("") } }
                        }.modifier(OptionalHelp(text: CatalogStatusPresentation.scopeHelp(access: page?.access)))
                        ForEach(FileBrowserHistory.breadcrumbs(path), id: \.path) { chip in
                            HStack(spacing: RelayMetrics.Spacing.xs) {
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                Button(chip.name) { navigate(chip.path) }.fontWeight(
                                    chip.path == path ? .semibold : .regular)
                            }
                        }
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .onChange(of: path, initial: true) { _, folder in
                    if !folder.isEmpty { proxy.scrollTo(folder, anchor: .trailing) }
                }
            }
            if photos {
                Menu {
                    Button(CatalogStatusPresentation.photoRootTitle(limited: recent.photosLimited)) { navigate("") }
                    ForEach(Array(Set((page?.items ?? []).compactMap(\.folder))).sorted(), id: \.self) { name in
                        Button(name) { navigate(name) }
                    }
                    if page?.hasMore == true {
                        Button(L10n.render("모든 앨범 불러오기")) { manual { await recent.loadAll(.photos) } }
                            .disabled(!service.isConnected || recent.isBusy)
                    }
                } label: {
                    WorkspaceMenuLabel(title: L10n.render("앨범"))
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayActionButtonStyle()).fixedSize()
            } else {
                Menu {
                    ForEach(recent.fileRootFolders) { folder in
                        Button(folder.name) { navigate(folder.folder ?? "") }
                    }
                    if recent.fileRootFolders.isEmpty {
                        Button(CatalogStatusPresentation.rootTitle(access: page?.access)) { navigate("") }
                    }
                } label: {
                    Image(systemName: "bookmark").foregroundStyle(.secondary)
                }
                .tint(Color(nsColor: .secondaryLabelColor))
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: RelayMetrics.Size.iconLarge)
                .help(L10n.render("자주 가는 곳")).accessibilityLabel(L10n.render("자주 가는 곳"))
                if folderNotice == .readOnly {
                    Text(L10n.render("읽기 전용")).font(.callout.weight(.medium)).foregroundStyle(RelayStatusColor.warning)
                } else if service.status?.phoneFoldersSupported == true {
                    Button {
                        folderName = ""
                        newFolderIssue = nil
                        addingFolder = true
                    } label: {
                        Label(L10n.render("새 폴더"), systemImage: "folder.badge.plus")
                    }.disabled(currentToken == nil)
                        .keyboardShortcut("n", modifiers: [.command, .shift])
                        .help(L10n.render("새 폴더")).accessibilityLabel(L10n.render("새 폴더"))
                }
            }
        }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, RelayMetrics.Size.fileEdge).frame(
            minHeight: RelayMetrics.Size.fileBar
        )
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func pathIcon(_ symbol: String, offset: CGFloat = 0) -> some View {
        Image(systemName: symbol).offset(x: offset)
            .frame(width: RelayMetrics.Size.iconLarge, height: RelayMetrics.Size.iconLarge)
            .contentShape(Rectangle())
    }

    private func viewControls(compact: Bool) -> some View {
        Picker(L10n.render("보기"), selection: gridView) {
            Image(systemName: "square.grid.2x2").tag(true).help(L10n.render("격자로 보기")).accessibilityLabel(
                L10n.render("격자로 보기"))
            Image(systemName: "list.bullet").tag(false).help(L10n.render("목록으로 보기")).accessibilityLabel(
                L10n.render("목록으로 보기"))
        }.labelsHidden().pickerStyle(.segmented).frame(
            width: compact ? RelayMetrics.Size.control * 2 : RelayMetrics.Size.fileViewPicker
        ).help(L10n.render("보기 방식"))
    }

    private var sortMenu: some View {
        Menu {
            sortChoices
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .help(L10n.render("정렬")).accessibilityLabel(L10n.render("정렬"))
        .accessibilityValue(photos ? recent.photoSort.title : fileSort.title)
    }

    @ViewBuilder private var sortChoices: some View {
        if photos {
            Picker(
                L10n.render("정렬"),
                selection: Binding(get: { recent.photoSort }, set: { recent.setSort($0, kind: .photos) })
            ) {
                ForEach(ProductRecentSort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } else {
            Picker(L10n.render("정렬"), selection: Binding(get: { fileSort }, set: { setSort($0) })) {
                ForEach(FileBrowserSort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        Divider()
        Toggle(
            L10n.render("내림차순"),
            isOn: Binding(get: { recent.descending(kind) }, set: { recent.setDescending($0, kind: kind) }))
    }

    private var browser: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                keyboardBrowser(
                    gridColumns: FileBrowserGridLayout.columnCount(viewportWidth: geometry.size.width),
                    viewport: geometry.size.width, proxy: proxy)
            }
        }
    }

    private func dropTarget<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(
                PhoneFileDropModifier(
                    root: root, sender: sender, enabled: canSendHere,
                    folderToken: targetsFolder ? currentToken : nil, destination: sendLabel))
    }

    private func keyboardBrowser(gridColumns: Int, viewport: CGFloat, proxy: ScrollViewProxy) -> some View {
        let isGrid = gridView.wrappedValue
        return browserContent(gridColumns: gridColumns, viewport: viewport, proxy: proxy)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .focusable().focused($browserFocused)
            .modifier(
                FileBrowserKeyboard(
                    selection: _selection, order: snapshot.order,
                    gridColumns: isGrid ? gridColumns : nil, proxy: proxy, open: openSelection,
                    preview: previewSelection, cancelSelectAll: cancelSelectAll, selectAll: selectAllItems))
    }

    @ViewBuilder private func browserContent(gridColumns: Int, viewport: CGFloat, proxy: ScrollViewProxy) -> some View {
        let feature: ProductFeature = photos ? .photos : .files
        if let reason = preferences.policy.permits(feature) ? service.featureOffReason(feature) : .macOff {
            ContentUnavailableView {
                Label(
                    reason.title(feature),
                    systemImage: reason == .phonePermission ? "lock" : photos ? "photo" : "folder")
            } description: {
                if let detail = reason.pageDetail { Text(detail) }
            } actions: {
                FeatureOffActions(service: service, feature: feature)
            }
        } else if !service.isConnected && page == nil {
            ContentUnavailableView {
                Label(service.missingPhoneTitle, systemImage: "iphone.slash")
            } actions: {
                PhoneConnectButton(service: service, pairings: root.pairings).buttonStyle(
                    RelayActionButtonStyle(prominent: true))
            }
        } else if page == nil {
            if recent.loadErrors[kind] != nil {
                let notice = CatalogStatusPresentation.notice(
                    state: .stale, failure: recent.catalogFailures[kind] ?? .unavailable,
                    photos: photos, inFolder: !photos && !recent.fileFolder.isEmpty, canNarrow: canNarrowRange,
                    hasRows: false, hasMore: false)
                ContentUnavailableView {
                    Label(
                        notice?.message ?? L10n.render("목록을 불러오지 못했어요."),
                        systemImage: CatalogStatusPresentation.symbol(recent.catalogFailures[kind]))
                } actions: {
                    if let action = notice?.action {
                        Button(CatalogStatusPresentation.title(action)) { perform(action) }.disabled(recent.isBusy)
                    }
                }
            } else if catalogState != .loading && !root.permitsAutomaticContentDownloads {
                ContentUnavailableView {
                    Label(L10n.render("자동 업데이트를 기다리는 중이에요"), systemImage: "clock.arrow.circlepath")
                } actions: {
                    Button(L10n.render("지금 업데이트")) { Task { await root.updateOfflineContentNow() } }
                        .disabled(root.isUpdatingOfflineContent)
                }
            } else {
                ProgressView(L10n.render("불러오는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if page?.access == "permission_required" || page?.access == "folder_required" {
            ContentUnavailableView(
                photos ? L10n.render("사진 접근 필요") : L10n.render("파일 접근 필요"),
                systemImage: photos ? "exclamationmark.triangle" : "folder.badge.questionmark",
                description: Text(
                    photos
                        ? L10n.render("폰의 \(ProductName.app)에서 설정 > Mac에서 쓰는 기능 > 사진을 켜고 전체 사진 또는 선택한 사진을 허용해 주세요.")
                        : L10n.render(
                            "폰의 \(ProductName.app)에서 설정 > Mac에서 쓰는 기능 > 파일을 켜고 공유할 폴더를 선택하거나 모든 파일 접근을 허용해 주세요. 선택했던 폴더의 권한이 사라졌다면 폴더를 다시 선택해 주세요."
                        )))
        } else if gridView.wrappedValue {
            dropTarget {
                ScrollView {
                    LazyVGrid(
                        columns: FileBrowserGridLayout.items(columns: gridColumns), spacing: RelayMetrics.Spacing.xl
                    ) {
                        ForEach(items) { item in
                            PhoneThumbnailTile(
                                recent: recent, item: item, photos: photos, deviceID: service.status?.deviceID,
                                selected: selection.selected.contains(item.id), received: savedURL(item) != nil
                            )
                            .modifier(FileItemFocusRing(active: browserFocused && selection.focused == item.id))
                            .id(item.id)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { open(item) }
                            .simultaneousGesture(TapGesture().onEnded { select(item) })
                            .simultaneousGesture(finderDrag(item))
                            .contextMenu { contextMenu(item) }
                            .onAppear { appeared(item) }.onDisappear {
                                if photos { recent.thumbnailBecameHidden(item) }
                            }
                            .accessibilityAction(named: Text(L10n.render("열기"))) { open(item) }
                        }
                    }.accessibilityRepresentation {
                        VStack(alignment: .leading) {
                            ForEach(items) { item in
                                Button(item.name) { select(item) }
                                    .accessibilityValue(
                                        PhoneFileTile.spokenValue(
                                            item, received: savedURL(item) != nil, dated: true,
                                            thumbnail: photos ? recent.thumbnailStates[item.id] : nil)
                                    )
                                    .accessibilityAddTraits(selection.selected.contains(item.id) ? .isSelected : [])
                                    .accessibilityAction(named: Text(L10n.render("열기"))) { open(item) }
                                    .accessibilityAction(named: Text(L10n.render("미리보기"))) {
                                        recent.preview(item, kind: kind)
                                    }
                                    .modifier(
                                        OptionalAccessibilityAction(
                                            name: L10n.render("Mac에 받기"),
                                            action: item.isDirectory ? nil : { receive([item]) })
                                    )
                                    .modifier(
                                        OptionalAccessibilityAction(
                                            name: L10n.render("미리보기 다시 불러오기"),
                                            action: photos
                                                && ThumbnailFailurePresentation.failure(recent.thumbnailStates[item.id])
                                                    != nil
                                                ? { recent.retryThumbnail(item) } : nil))
                            }
                        }.accessibilityElement(children: .contain)
                            .accessibilityLabel(photos ? L10n.render("사진 목록") : L10n.render("파일 목록"))
                    }.padding(.horizontal, FileBrowserGridLayout.horizontalPadding).padding(
                        .vertical, RelayMetrics.Spacing.xl)
                    moreButton
                    if items.isEmpty,
                        let empty = CatalogStatusPresentation.emptyText(searching: !search.isEmpty, state: catalogState)
                    {
                        Text(empty).foregroundStyle(.secondary).padding()
                    }
                }
                .onAppear { if let id = activeItem?.id { proxy.scrollTo(id, anchor: .center) } }
            }
        } else {
            FileListTable(
                width: viewport, source: photos ? .phonePhotos : .files,
                columnSort: columnSort, descending: recent.descending(kind),
                selectSort: { sort in
                    if columnSort == sort { recent.setDescending(!recent.descending(kind), kind: kind) }
                    setSort(sort)
                }
            ) { listColumns in
                dropTarget {
                    List(selection: listSelection) {
                        ForEach(items) { item in
                            fileRow(item, widths: listColumns).tag(item.id).id(item.id)
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                                .listRowSeparator(.hidden)
                                .onAppear { appeared(item) }.onDisappear {
                                    if photos { recent.thumbnailBecameHidden(item) }
                                }
                        }
                        moreButton.selectionDisabled()
                        if items.isEmpty,
                            let empty = CatalogStatusPresentation.emptyText(
                                searching: !search.isEmpty, state: catalogState)
                        {
                            Text(empty).foregroundStyle(.secondary).padding().selectionDisabled()
                        }
                    }.listStyle(.plain).contentMargins(.horizontal, 0, for: .scrollContent)
                        .environment(\.defaultMinListRowHeight, RelayMetrics.Size.compactRow)
                        .startsAt(self.activeItem?.id, in: proxy)
                }
            }
        }
    }

    private func fileRow(_ item: ProductRecentItem, widths: FileListColumns) -> some View {
        let selected = selection.selected.contains(item.id)
        return HStack(spacing: RelayMetrics.Spacing.l) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if photos {
                    PhonePhotoListThumbnail(recent: recent, item: item, device: service.status?.deviceID)
                } else {
                    Image(systemName: FileDisplay.icon(mime: item.mime)).frame(width: RelayMetrics.Size.iconMedium)
                        .foregroundStyle(item.isDirectory && !selected ? Color.accentColor : .primary)
                        .accessibilityHidden(true)
                }
                Text(item.name).lineLimit(1).truncationMode(.middle)
                if savedURL(item) != nil {
                    Image(systemName: "checkmark.circle").font(.caption).accessibilityLabel(L10n.render("Mac에 저장됨"))
                }
            }.frame(width: widths.name, alignment: .leading)
            Text(RelayFormat.fileModified(item.modifiedAtMilliseconds)).lineLimit(1)
                .frame(width: widths.modified, alignment: .leading)
            if widths.showsKind {
                Text(FileDisplay.kind(mime: item.mime)).lineLimit(1).frame(width: widths.kind, alignment: .leading)
            }
            Text(item.isDirectory ? "-" : RelayFormat.byteCount(item.size)).monospacedDigit().lineLimit(1)
                .frame(width: widths.size, alignment: .trailing)
        }
        .font(.body)
        .frame(maxWidth: .infinity, minHeight: photos ? 44 : 38)
        .modifier(FileItemFocusRing(active: browserFocused && selection.focused == item.id, onAccent: selected))
        .contentShape(Rectangle()).simultaneousGesture(TapGesture(count: 2).onEnded { open(item) })
        .simultaneousGesture(TapGesture().onEnded { if clicks.takes(.row) { select(item) } })
        .simultaneousGesture(finderDrag(item))
        .contextMenu { contextMenu(item) }
        .help(
            item.name + ", " + RelayFormat.fileModified(item.modifiedAtMilliseconds) + ", "
                + FileDisplay.kind(mime: item.mime)
        )
        .accessibilityElement(children: .combine)
        .accessibilityValue(FileDisplay.kind(mime: item.mime))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: Text(L10n.render("열기"))) { open(item) }
    }

    @ViewBuilder private var moreButton: some View {
        if page?.hasMore == true, catalogNotice == nil {
            Button(L10n.render("더 보기")) { manual { await recent.loadMore(kind) } }.disabled(recent.isBusy).padding(
                RelayMetrics.Spacing.l)
        }
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if !service.isConnected, page != nil {
                HStack {
                    Label(L10n.render("마지막으로 받은 내용"), systemImage: "clock.arrow.circlepath")
                    Spacer()
                    selectionSummary
                }.font(.caption).foregroundStyle(.secondary)
            } else if !selection.selected.isEmpty || selectingAll || sortNote != nil || page?.hasMore == true {
                selectionSummary
            }
            let canCancel = queue.transfers.contains { $0.direction == .send && $0.status.canCancel }
            if queue.waitingCount > 0 || canCancel {
                HStack {
                    if queue.waitingCount > 0 { Text(L10n.render("\(queue.waitingCount)개 대기 중")).font(.caption) }
                    Spacer()
                    if canCancel { Button(L10n.render("취소")) { sender.cancel() } }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    destinationControl
                    Spacer()
                    receiveButtons
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    destinationControl
                    receiveButtons.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if page != nil, let notice = catalogNotice {
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    Image(systemName: CatalogStatusPresentation.symbol(recent.catalogFailures[kind]))
                        .accessibilityHidden(true)
                    Text(notice.message).lineLimit(2)
                    if let action = notice.action {
                        Button(CatalogStatusPresentation.title(action)) { perform(action) }.buttonStyle(
                            RelayActionButtonStyle()
                        ).disabled(recent.isBusy)
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
            if needsDestination {
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    Image(systemName: "folder.badge.questionmark").accessibilityHidden(true)
                    Text(L10n.render("저장 폴더에 접근할 수 없어요.")).lineLimit(2)
                    Button(L10n.render("다른 폴더 선택")) { chooseSavedDestination() }.buttonStyle(RelayActionButtonStyle())
                    Button(L10n.render("취소")) { cancelPendingDestination() }.buttonStyle(RelayActionButtonStyle())
                }.font(.caption).foregroundStyle(.secondary)
            }
            if let message = feedback.displayed(sender: sender.message, queue: queue.notice) {
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if let work = feedback.retry {
                        Button(L10n.render("다른 폴더 선택")) { receiveElsewhere(work) }
                            .buttonStyle(RelayActionButtonStyle()).font(.caption).disabled(
                                recent.receiveDevice(for: work.items, kind: kind) == nil)
                    }
                }
            }
        }.padding(.horizontal, RelayMetrics.Size.fileEdge).padding(.vertical, RelayMetrics.Spacing.l).background(
            Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var destinationControl: some View {
        if !destination.isEmpty {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if destination.hasPrefix("/") {
                    let url = URL(fileURLWithPath: destination)
                    let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    let folder =
                        url.deletingLastPathComponent().path == downloads?.path
                        ? L10n.render("다운로드 / \(url.lastPathComponent)") : url.lastPathComponent
                    Button {
                        Task {
                            do {
                                let folder = try await ProductReceiveDestination.directoryAsync()
                                feedback.message =
                                    NSWorkspace.shared.open(folder) ? nil : L10n.render("저장 폴더를 다시 선택해 주세요")
                            } catch { feedback.message = L10n.render("저장 폴더를 다시 선택해 주세요") }
                        }
                    } label: {
                        Label(folder, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.plain).help(destination)
                } else {
                    Text(destination).lineLimit(1)
                }
                Button(L10n.render("변경")) { chooseSavedDestination() }.buttonStyle(RelayActionButtonStyle())
            }.font(.callout)
        }
    }

    private var selectionSummary: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Text(
                selection.selected.isEmpty
                    ? itemCount
                    : CatalogStatusPresentation.selection(
                        selectedItems.count, bytes: selectedBytes, state: catalogState,
                        folders: selectedItems.count - receivable.count)
            )
            .font(.callout).foregroundStyle(.secondary)
            .modifier(OptionalHelp(text: CatalogStatusPresentation.legacyHelp(catalogState)))
            if let note = sortNote
                ?? CatalogStatusPresentation.moreNote(state: catalogState, hasMore: page?.hasMore == true)
            {
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if selectingAll { ProgressView().controlSize(.small).help(L10n.render("모두 선택하는 중")) }
        }
    }
    private var sortNote: String? {
        photos
            ? nil
            : CatalogStatusPresentation.sortNote(
                order: recent.fileOrder, state: catalogState,
                loading: sortLoading || catalogState == .loading)
    }
    private var receiveButtons: some View {
        let receivable = receivable
        let disabled = selectingAll || recent.receiveDevice(for: receivable, kind: kind) == nil
        return FileReceiveActions {
            if photos, let item = activeItem, selectedItems.count == 1 {
                Button(L10n.render("미리보기")) { recent.preview(item, kind: .photos) }
                    .help(L10n.render("미리보기 (스페이스바)"))
            }
            if !photos {
                if !service.canRequestPhoneFilePicker,
                    let caption = PhoneFilePickerPresentation.caption(
                        service.phoneFilePickerAvailability,
                        pageExplains: !service.isConnected || !preferences.policy.permits(.files))
                {
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Button(L10n.render("폰에서 선택")) { chooseOnPhone() }
                    .disabled(
                        !PhoneFilePickerPresentation.usable(
                            canRequest: service.canRequestPhoneFilePicker,
                            availability: service.phoneFilePickerAvailability) || pickerBusy
                    )
                    .help(pickerHelp)
                    .accessibilityHint(pickerHelp)
            }
        } receiving: {
            if !receivable.isEmpty && (!photos || selectedItems.count > 1) {
                Button(L10n.render("다른 폴더에 받기")) { receiveElsewhere(.receive(receivable)) }.disabled(disabled)
            }
            if let item = receivable.first, receivable.count == 1, savedURL(item) != nil {
                Button(L10n.render("Finder에서 보기")) { reveal(item) }.buttonStyle(RelayActionButtonStyle(prominent: true))
            } else {
                Button(L10n.render("Mac에 받기")) { receive(receivable) }.buttonStyle(
                    RelayActionButtonStyle(prominent: true)
                )
                .disabled(disabled)
            }
        }
    }

    @ViewBuilder private func contextMenu(_ item: ProductRecentItem) -> some View {
        Button(L10n.render("열기")) { open(item) }
        Button(L10n.render("미리보기")) { recent.preview(item, kind: kind) }
        if !item.isDirectory {
            Divider()
            let items = contextItems(item)
            let disabled = recent.receiveDevice(for: items, kind: kind) == nil
            Button(L10n.render("Mac에 받기")) { receive(items) }.disabled(disabled)
            Button(L10n.render("다른 폴더에 받기")) { receiveElsewhere(.receive(items)) }.disabled(disabled)
            Button(L10n.render("공유")) { share(item) }
            if savedURL(item) != nil { Button(L10n.render("Finder에서 보기")) { reveal(item) } }
        }
    }

    private func finderDrag(_ item: ProductRecentItem) -> some Gesture {
        DragGesture(minimumDistance: 4).onChanged { _ in
            guard !item.isDirectory else { return }
            let files = contextItems(item)
            let valid = files.filter { FileNamePolicy.issue($0.name) == nil }
            if valid.isEmpty {
                feedback.message = FileNamePolicy.issue(item.name)?.message(.receive)
                return
            }
            if valid.count != files.count, let device = service.status?.deviceID {
                for file in files {
                    if let issue = FileNamePolicy.issue(file.name),
                        let id = queue.reserve(direction: .receive, name: file.name, deviceID: device)
                    {
                        queue.reject(id, issue: issue)
                    }
                }
            }
            dragSource.begin(valid, kind: kind, root: root)
        }
    }

    private func contextItems(_ item: ProductRecentItem) -> [ProductRecentItem] {
        snapshot.dragged(item, selection: selection.selected).filter { !$0.isDirectory }
    }
    private func select(_ item: ProductRecentItem) {
        let click = FileClickInput.current()
        guard click.count == 1 else { return }
        cancelSelectAll()
        selection.click(item.id, order: snapshot.order, shift: click.shift, command: click.command)
        browserFocused = true
    }
    private func previewOrder(_ shown: [ProductRecentItem]) -> [ProductRecentItem] {
        guard let id = recent.previewItem?.id, !shown.contains(where: { $0.id == id }) else { return shown }
        if let loaded = recent.pages[kind]?.items, loaded.contains(where: { $0.id == id }) { return loaded }
        if photos, recent.homePhotos.items.contains(where: { $0.id == id }) { return recent.homePhotos.items }
        return shown
    }

    private func navigate(_ folder: String) {
        if photos {
            album = folder
        } else if history.visit(folder, connected: service.isConnected) {
            recent.fileFolder = folder
        } else {
            feedback.message = L10n.render("폰이 연결되면 다시 시도해 주세요")
        }
    }
    private func setSort(_ sort: FileBrowserSort) {
        if photos {
            if let remote = sort.photoSort { recent.setSort(remote, kind: .photos) }
        } else {
            recent.setFileOrder(CatalogFileSort(rawValue: sort.rawValue) ?? .name)
        }
    }
    private func open(_ item: ProductRecentItem) {
        switch FileOpenDecision.decide(
            isDirectory: item.isDirectory, mime: item.mime, folder: item.folder, plays: !photos)
        {
        case .enterFolder(let folder): navigate(folder)
        case .preview: recent.preview(item, kind: kind)
        case .savedCopy: useSavedCopy(of: item, orReceive: .open(item), openSaved)
        }
    }
    private var activeItem: ProductRecentItem? {
        selectedItems.first { $0.id == selection.focused } ?? selectedItems.first
    }
    private func openSelection(_ id: String) {
        guard let item = snapshot.byID[id] else { return }
        if item.isDirectory { browserFocused = true }
        open(item)
    }
    private func previewSelection(_ id: String) { if let item = snapshot.byID[id] { recent.preview(item, kind: kind) } }
    private var itemCount: String {
        CatalogStatusPresentation.count(
            items.count, state: catalogState, total: page?.totalCount, searching: !search.isEmpty)
    }
    private func cancelSelectAll() {
        guard selectingAll else { return }
        selectionTask?.cancel()
        selectionTask = nil
        selectingAll = false
    }
    private func selectAllItems() {
        guard !selectingAll else { return }
        let folder = recent.fileFolder
        let range = period.wrappedValue
        let device = service.status?.deviceID
        let query = search
        let selectedAlbum = album
        let original = selection
        selectingAll = true
        selectionTask = Task {
            defer {
                if !Task.isCancelled {
                    selectingAll = false
                    selectionTask = nil
                }
            }
            await ContentDownloadExecution.$userInitiated.withValue(true) { await recent.loadAll(kind) }
            guard !Task.isCancelled, folder == recent.fileFolder, selectedAlbum == album, range == period.wrappedValue,
                device == service.status?.deviceID, query == search, original == selection
            else { return }
            selection.selectAll(snapshot.order.ids)
            feedback.selectedAll(partial: recent.loadErrors[kind] != nil)
        }
    }
    private func appeared(_ item: ProductRecentItem) {
        let snapshot = snapshot
        if photos { recent.thumbnailBecameVisible(item, in: snapshot) }
        let nearEnd =
            photos
            ? (snapshot.order.positions[item.id] ?? 0) >= snapshot.order.ids.count
                - RecentThumbnailPipeline.prefetchItems
            : item.id == items.last?.id
        if !selectingAll, (photos || !recent.fileOrder.requiresCompleteScope), catalogState != .stale,
            root.permitsAutomaticContentDownloads, nearEnd, let page, page.hasMore
        {
            let offset = page.nextOffset
            Task { await recent.loadMore(kind, after: offset) }
        }
    }
    private func manual(_ work: @escaping @MainActor () async -> Void) {
        Task { await ContentDownloadExecution.$userInitiated.withValue(true) { await work() } }
    }
    private func perform(_ action: CatalogStatusPresentation.Action) {
        switch action {
        case .refresh, .retry: manual { await recent.refresh(kind, keepingLoaded: true, everyLoadedPage: true) }
        case .continueLoading: manual { await recent.loadMore(kind) }
        case .narrowRange: period.wrappedValue = .thirtyDays
        case .parentFolder: navigate(CatalogStatusPresentation.parentFolder(of: recent.fileFolder))
        }
    }
    private func savedURL(_ item: ProductRecentItem) -> URL? {
        receipts.badgeURL(root.fileReceiptKey(item, kind: kind), revision: ProductRoot.fileRevision(item))
    }
    private func updateDestination() {
        let bookmark = UserDefaults.standard.data(forKey: ProductReceiveDestination.fileDestinationBookmarkKey)
        guard destination.isEmpty || bookmark != destinationBookmark else { return }
        destinationTask?.cancel()
        destinationTask = Task {
            let path = await ProductReceiveDestination.displayPathAsync()
            guard !Task.isCancelled else { return }
            destination = path
            destinationBookmark = UserDefaults.standard.data(
                forKey: ProductReceiveDestination.fileDestinationBookmarkKey)
        }
    }

    private func receive(_ items: [ProductRecentItem]) {
        guard !items.isEmpty else { return }
        withSavedDestination(.receive(items))
    }
    private func withSavedDestination(_ work: DestinationWork) {
        guard let device = recent.receiveDevice(for: work.items, kind: kind) else {
            feedback.message = L10n.render("폰이 연결되면 다시 시도해 주세요")
            return
        }
        pendingWork = work
        Task {
            guard let directory = await destinationAction.directory(for: Self.destinationKey, purpose: .receive) else {
                return
            }
            if case .ready = destinationAction.state { pendingWork = nil }
            await runOrWait(work, into: directory, device: device)
        }
    }
    private func runOrWait(_ work: DestinationWork, into directory: URL, device: String?) async {
        let target = recent.receiveDevice(for: work.items, kind: kind)
        switch FileReceiveReconnect.decision(
            captured: device, current: target ?? service.status?.deviceID, connected: target != nil)
        {
        case .run: await perform(work, into: directory)
        case .wait:
            guard let device else { return }
            feedback.wait(work, into: directory, device: device)
        case .changed: feedback.message = L10n.render("폰이 바뀌어 작업을 멈췄어요")
        }
    }
    private func resumeAfterReconnect(_ current: String?) {
        for waiting in feedback.resume(current: current, connected: service.isConnected) {
            Task { await runOrWait(waiting.work, into: waiting.directory, device: waiting.device) }
        }
    }
    private func perform(_ work: DestinationWork, into directory: URL) async {
        switch await root.receiveAfterCheckingDestination(work.items, kind: kind, into: directory) {
        case .success(let ids):
            feedback.message =
                ids.isEmpty && queue.notice == nil ? L10n.render("받지 못했어요. 연결과 저장 폴더를 확인한 뒤 다시 시도해 주세요.") : nil
            let use: @MainActor (URL) -> Void
            switch work {
            case .receive: return
            case .share(_, let present): use = present
            case .open: use = openSaved
            }
            guard let id = ids.first else { return }
            do { use(try await queue.receivedURL(for: id)) } catch let error as CocoaError
                where error.code == .userCancelled
            { feedback.message = nil } catch { feedback.message = error.localizedDescription }
        case .failure(let blocked):
            feedback.block(work, issue: blocked.issue)
        }
    }
    private func receiveElsewhere(_ work: DestinationWork) {
        guard let device = recent.receiveDevice(for: work.items, kind: kind) else {
            feedback.message = L10n.render("폰이 연결되면 다시 시도해 주세요")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if case .ready(let url) = destinationAction.state { panel.directoryURL = url }
        panel.prompt = L10n.render("Mac에 받기")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await runOrWait(work, into: url, device: device) }
        }
    }
    private func share(_ item: ProductRecentItem) {
        let present: @MainActor (URL) -> Void = { [weak window = NSApp.keyWindow] url in
            FileSharingPresenter.show([url], in: window)
        }
        useSavedCopy(of: item, orReceive: .share(item, present), present)
    }
    private func openSaved(_ url: URL) {
        feedback.message = NSWorkspace.shared.open(url) ? nil : L10n.render("Mac에서 이 파일을 열지 못했어요. Finder에서 확인해 주세요.")
    }
    private func useSavedCopy(
        of item: ProductRecentItem, orReceive work: DestinationWork, _ use: @escaping @MainActor (URL) -> Void
    ) {
        let key = root.fileReceiptKey(item, kind: kind)
        let revision = ProductRoot.fileRevision(item)
        Task {
            let state = await receipts.verify(key, revision: revision)
            guard key.deviceID == service.mainDeviceID else { return }
            if case .available(let url) = state {
                use(url)
                return
            }
            feedback.message = FileReceiptLedger.problem(state)
            withSavedDestination(work)
        }
    }
    private func chooseSavedDestination() {
        let work = pendingWork
        let device = service.mainDeviceID
        do {
            guard try ProductReceiveDestination.choose() != nil else {
                if work != nil { cancelPendingDestination() }
                return
            }
        } catch {
            feedback.message = L10n.render("저장 폴더를 다시 선택해 주세요")
            return
        }
        feedback.message = nil
        updateDestination()
        if let work, device == service.mainDeviceID { withSavedDestination(work) }
    }
    private func cancelPendingDestination() {
        if destinationAction.pendingItemID == Self.destinationKey { destinationAction.cancel() }
        pendingWork = nil
    }
    private func reveal(_ item: ProductRecentItem) {
        let key = root.fileReceiptKey(item, kind: kind)
        let revision = ProductRoot.fileRevision(item)
        Task {
            let state = await receipts.verify(key, revision: revision)
            if case .available(let url) = state {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                feedback.message = FileReceiptLedger.problem(state) ?? L10n.render("저장된 파일 없음")
            }
        }
    }
    private var pickerHelp: String {
        service.canRequestPhoneFilePicker
            ? L10n.render(LocalizedContent(stringLiteral: PhoneFilePickerPresentation.requestHelp))
            : PhoneFilePickerPresentation.help(service.phoneFilePickerAvailability)
    }
    private func chooseOnPhone() {
        let device = service.status?.deviceID
        if service.canRequestPhoneFilePicker, !pickerBusy {
            pickerBusy = true
            feedback.message = nil
            Task {
                let sent = (try? await service.requestPhoneFilePicker()) != nil
                pickerBusy = false
                guard service.status?.deviceID == device else { return }
                feedback.message = PhoneFilePickerPresentation.afterRequest(
                    sent: sent, noticed: service.phoneShowsRequestNotice)
            }
            return
        }
        guard !pickerBusy, service.phoneFilePickerAvailability.isAvailable else { return }
        pickerBusy = true
        feedback.message = nil
        Task {
            let result = await service.chooseFileOnPhone()
            pickerBusy = false
            guard service.status?.deviceID == device else { return }
            feedback.message = PhoneFilePickerPresentation.afterClick(
                result, availability: service.phoneFilePickerAvailability)
        }
    }
}

struct FileReceiveActions<Picking: View, Receiving: View>: View {
    @ViewBuilder let picking: Picking
    @ViewBuilder let receiving: Receiving

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                picking
                receiving
            }
            VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.m) {
                HStack(spacing: RelayMetrics.Spacing.m) { picking }
                HStack(spacing: RelayMetrics.Spacing.m) { receiving }
            }
        }
    }
}

struct OptionalHelp: ViewModifier {
    let text: String?
    @ViewBuilder func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

struct OptionalAccessibilityAction: ViewModifier {
    let name: String
    let action: (() -> Void)?
    @ViewBuilder func body(content: Content) -> some View {
        if let action { content.accessibilityAction(named: Text(name), action) } else { content }
    }
}

struct RecentRefreshButton: View {
    @AppStorage("photos.showSaved") private var showSaved = false
    let root: ProductRoot
    let photos: Bool
    @ObservedObject private var recent: RecentContentController
    @ObservedObject private var saved: SavedPhotoLibrary
    init(root: ProductRoot, photos: Bool) {
        self.root = root
        self.photos = photos
        recent = root.recentContent
        saved = root.savedPhotos
    }
    var body: some View {
        ToolbarRefreshButton(
            label: photos ? L10n.render("사진 새로고침") : L10n.render("파일 새로고침"),
            busy: ToolbarRefreshBusy.recent(
                showsSaved: photos && showSaved, savedLoading: saved.isLoading, phoneBusy: recent.isBusy)
        ) {
            if photos && showSaved {
                await root.savedPhotos.reloadAndWait()
                await root.savedPhotos.refreshAvailability()
                return
            }
            await ContentDownloadExecution.$userInitiated.withValue(true) {
                await recent.refresh(photos ? .photos : .files, keepingLoaded: true, everyLoadedPage: true)
                if photos { await recent.warmAfterConnection() }
                guard !Task.isCancelled else { return }
                Task { await root.receiveSharedFiles(manual: true) }
            }
        }
    }
}

enum FileReceiveReconnect: Equatable {
    case run, wait, changed
    static func decision(captured: String?, current: String?, connected: Bool) -> Self {
        guard let captured else { return .changed }
        if current == captured { return connected ? .run : .wait }
        return current == nil ? .wait : .changed
    }
}
