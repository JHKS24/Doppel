import AndroidRelayCore
import AppKit
import SwiftUI

struct RecentFilesWorkspace: View {
  @ObservedObject var root: ProductRoot
  let photos: Bool
  @ObservedObject private var service: ProductService
  private let recent: RecentContentController
  @StateObject private var observation: FileWorkspaceObservation
  @ObservedObject private var queue: FileReceiveQueue
  @ObservedObject private var sender: PhoneFileSender
  @ObservedObject private var receipts: FileReceiptLedger
  @ObservedObject private var mobile: MobileDataController
  @ObservedObject private var preferences: ProductPreferences
  @ObservedObject private var destinationAction: ReceiveDestinationAction
  @AppStorage("photos.showSaved") private var showSaved = false
  @AppStorage("gridView.files") private var filesGrid = false
  @AppStorage("gridView.photos") private var photosGrid = true
  @State private var selection = FileSelectionState<String>()
  @State private var history = FileBrowserHistory()
  @State private var search = ""
  @State private var projection = FileBrowserProjection<ProductRecentItem>()
  @State private var destination = ""
  @State private var destinationBookmark: Data?
  @State private var destinationTask: Task<Void, Never>?
  @State private var problem: String?
  @State private var blockedItems: [ProductRecentItem] = []
  @State private var pendingWork: DestinationWork?
  @State private var reconnectWork: ReconnectWork?
  @State private var sharedItemsOpen = false
  @State private var selectingAll = false
  @State private var selectionTask: Task<Void, Never>?
  @State private var sortLoading = false
  @State private var pickerBusy = false
  @State private var pickerNote: String?
  @FocusState private var browserFocused: Bool

  private struct ReconnectWork {
    let device: String
    let work: DestinationWork
    let directory: URL
  }
  private enum DestinationWork {
    case receive([ProductRecentItem])
    case share(ProductRecentItem)
    case shared(ProductFile)
  }
  private static let destinationKey = "recent-files-workspace"

  init(root: ProductRoot, photos: Bool) {
    _root = ObservedObject(wrappedValue: root); self.photos = photos
    service = root.service; recent = root.recentContent
    _observation = StateObject(wrappedValue: FileWorkspaceObservation(root.recentContent))
    queue = root.recentContent.receiveQueue; sender = root.recentContent.fileSender
    receipts = root.recentContent.receiveQueue.receipts
    mobile = root.mobileData; preferences = root.preferences
    destinationAction = root.recentContent.destinationAction
  }

  private var kind: ProductRecentKind { photos ? .photos : .files }
  private var page: ProductRecentPage? { recent.pages[kind] }
  private var catalogState: CatalogState? { recent.catalogStates[kind] }
  private var gridView: Binding<Bool> { photos ? $photosGrid : $filesGrid }
  private var fileSort: FileBrowserSort { FileBrowserSort(rawValue: recent.fileOrder.rawValue) ?? .name }
  private var columnSort: FileBrowserSort? { photos ? FileBrowserSort.photoColumn(for: recent.photoSort) : fileSort }
  private var listSelection: Binding<Set<String>> {
    Binding(get: { selection.selected }, set: { ids in
      let click = FileClickInput.current()
      cancelSelectAll()
      selection.updateFromList(ids, order: snapshot.order, extending: click.shift, command: click.command)
    })
  }
  private var snapshot: FileBrowserSnapshot<ProductRecentItem> {
    projection.value(key: .init(revision: recent.contentRevision, scope: kind.rawValue,
      search: search, sort: photos ? recent.photoSort.rawValue : recent.fileOrder.rawValue,
      descending: recent.descending(kind), language: L10n.language)) {
      let values = (page?.items ?? []).filter { search.isEmpty || $0.name.localizedStandardContains(search) }
      return photos ? values : fileSort.ordered(values, descending: recent.fileDescending)
    }
  }
  private var items: [ProductRecentItem] { snapshot.items }
  private var selectedItems: [ProductRecentItem] { snapshot.selected(selection.selected) }
  private var receivable: [ProductRecentItem] { selectedItems.filter { !$0.isDirectory } }
  private var selectedBytes: String {
    RelayFormat.byteCount(receivable.reduce(Int64(0)) { total, item in
      let sum = total.addingReportingOverflow(max(0, item.size)); return sum.overflow ? Int64.max : sum.partialValue
    })
  }
  private var catalogNotice: CatalogStatusPresentation.Notice? {
    CatalogStatusPresentation.notice(state: catalogState, failure: recent.catalogFailures[kind], photos: photos,
      inFolder: !photos && !recent.fileFolder.isEmpty, canNarrow: canNarrowRange,
      hasRows: page != nil, hasMore: page?.hasMore == true)
  }
  private var canNarrowRange: Bool { recent.range == .all && (photos || recent.fileFolder.isEmpty) }
  private var needsDestination: Bool {
    pendingWork != nil && ReceiveDestinationPresentation.needsSelection(destinationAction.state,
      pending: destinationAction.pendingItemID, key: Self.destinationKey)
  }

  var body: some View {
    VStack(spacing: 0) {
      if photos {
        Picker(L10n.render("사진 위치"), selection: $showSaved) {
          Text(L10n.render("폰 사진")).tag(false)
          Text(L10n.render("Mac에 받은 항목")).tag(true)
        }.pickerStyle(.segmented).labelsHidden().frame(idealWidth: RelayMetrics.Size.fileLocationPicker)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
        Divider()
      }
      if photos && showSaved {
        SavedPhotosWorkspace(library: root.savedPhotos, destination: destinationAction)
      } else {
        if !photos { pathBar; Divider() }
        if photos || recent.fileFolder.isEmpty { periodBar; Divider() }
        browser
        Divider()
        bottomBar
      }
    }
    .modifier(PhoneFileDropModifier(root: root, sender: sender, enabled: !(photos && showSaved)))
    .navigationTitle(photos ? L10n.render("사진") : L10n.render("파일"))
    .modifier(FileWorkspaceSearch(enabled: !photos || !showSaved, text: $search,
      prompt: photos ? L10n.render("사진 검색") : L10n.render("현재 폴더에서 검색")))
    .toolbar {
      if !photos || !showSaved {
        ToolbarItemGroup {
          viewControls
          sortMenu
          Button { sender.chooseFiles(root: root) } label: { Image(systemName: "square.and.arrow.up") }
            .help(L10n.render("폰으로 보내기")).accessibilityLabel(L10n.render("폰으로 보내기"))
            .disabled(!sender.canSend(root: root))
        }
      }
      ToolbarItem { FileTransfersButton(root: root) }
    }
    .sheet(isPresented: Binding(get: { recent.previewItem != nil }, set: { if !$0 { recent.dismissPreview() } })) {
      PhoneFilePreview(root: root, kind: kind, ordered: items)
    }
    .task(id: "\(kind.rawValue)-\(recent.range.rawValue)-\(photos ? "" : recent.fileFolder)-\(service.status?.deviceID ?? "")-\(recent.sort(kind).rawValue)-\(recent.descending(kind))-\(recent.fileOrder.rawValue)-\(showSaved)-\(service.isConnected)-\(preferences.policy.permits(photos ? .photos : .files))") {
      sortLoading = false
      guard (!photos || !showSaved), service.isConnected, preferences.policy.permits(photos ? .photos : .files) else { return }
      await recent.loadIfNeeded(kind)
      guard root.permitsAutomaticContentDownloads else { return }
      if !photos && recent.fileOrder.requiresCompleteScope {
        sortLoading = true
        await recent.loadAll(.files)
        if !Task.isCancelled { sortLoading = false }
      }
      if photos { await recent.warmAfterConnection() }
    }
    .onAppear { sender.bind(queue); updateDestination(); history.visit(recent.fileFolder) }
    .onDisappear {
      selectionTask?.cancel(); selectionTask = nil; selectingAll = false; destinationTask?.cancel()
      sortLoading = false; cancelPendingDestination()
    }
    .onChange(of: snapshot.order.ids) { _, ids in if page != nil { selection.reconcile(ids) } }
    .onChange(of: photos) { _, _ in selection.clear(); search = "" }
    .onChange(of: service.status?.deviceID) { _, current in
      selection.clear(); history = FileBrowserHistory(); pickerNote = nil; cancelPendingDestination()
      resumeAfterReconnect(current)
    }
    .onChange(of: service.isConnected) { _, connected in if connected { resumeAfterReconnect(service.status?.deviceID) } }
    .onChange(of: recent.fileFolder) { _, path in history.visit(path); selection.clear(); search = "" }
    .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in updateDestination() }
  }

  private var periodBar: some View {
    HStack(spacing: RelayMetrics.Spacing.l) {
      if !photos { Text(L10n.render("최근 항목")).font(.callout).foregroundStyle(.secondary) }
      Picker(L10n.render("기간"), selection: Binding(get: { recent.range }, set: { recent.range = $0 })) {
        ForEach(ProductRecentRange.allCases, id: \.self) { Text($0.title).tag($0) }
      }.labelsHidden().pickerStyle(.segmented).frame(idealWidth: RelayMetrics.Size.filePeriodPicker)
      Spacer()
      if recent.isBusy { ProgressView().controlSize(.small) }
    }.padding(.horizontal, RelayMetrics.Spacing.xl).frame(minHeight: RelayMetrics.Size.fileBar)
  }

  private var pathBar: some View {
    HStack(spacing: RelayMetrics.Spacing.m) {
      Button { recent.fileFolder = history.back() } label: { Image(systemName: "chevron.backward") }
        .disabled(!history.canGoBack).help(L10n.render("뒤로")).accessibilityLabel(L10n.render("뒤로"))
      Button { recent.fileFolder = history.forward() } label: { Image(systemName: "chevron.forward") }
        .disabled(!history.canGoForward).help(L10n.render("앞으로")).accessibilityLabel(L10n.render("앞으로"))
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: RelayMetrics.Spacing.xs) {
          Button(CatalogStatusPresentation.rootTitle(access: page?.access)) { navigate("") }
            .modifier(OptionalHelp(text: CatalogStatusPresentation.scopeHelp(access: page?.access)))
          ForEach(FileBrowserHistory.breadcrumbs(recent.fileFolder), id: \.path) { chip in
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            Button(chip.name) { navigate(chip.path) }.fontWeight(chip.path == recent.fileFolder ? .semibold : .regular)
          }
        }
      }
      Menu {
        ForEach(recent.fileRootFolders) { folder in
          Button(folder.name) { navigate(folder.folder ?? "") }
        }
        if recent.fileRootFolders.isEmpty { Button(CatalogStatusPresentation.rootTitle(access: page?.access)) { navigate("") } }
      } label: { Image(systemName: "folder.badge.plus") }
        .menuStyle(.borderlessButton).frame(width: RelayMetrics.Size.iconLarge)
        .help(L10n.render("자주 가는 곳")).accessibilityLabel(L10n.render("자주 가는 곳"))
    }.buttonStyle(.borderless).padding(.horizontal, RelayMetrics.Spacing.xl).frame(minHeight: RelayMetrics.Size.fileBar)
  }

  private var viewControls: some View {
    Picker(L10n.render("보기"), selection: gridView) {
      Image(systemName: "square.grid.2x2").tag(true).help(L10n.render("격자로 보기")).accessibilityLabel(L10n.render("격자로 보기"))
      Image(systemName: "list.bullet").tag(false).help(L10n.render("목록으로 보기")).accessibilityLabel(L10n.render("목록으로 보기"))
    }.labelsHidden().pickerStyle(.segmented).frame(width: RelayMetrics.Size.fileViewPicker).help(L10n.render("보기 방식"))
  }

  private var sortMenu: some View {
    Menu {
      if photos {
        Picker(L10n.render("정렬"), selection: Binding(get: { recent.photoSort }, set: { recent.setSort($0, kind: .photos) })) {
          ForEach(ProductRecentSort.allCases, id: \.self) { Text($0.title).tag($0) }
        }
      } else {
        Picker(L10n.render("정렬"), selection: Binding(get: { fileSort }, set: { setSort($0) })) {
          ForEach(FileBrowserSort.allCases, id: \.self) { Text($0.title).tag($0) }
        }
      }
      Divider()
      Toggle(L10n.render("내림차순"), isOn: Binding(get: { recent.descending(kind) }, set: { recent.setDescending($0, kind: kind) }))
    } label: { Image(systemName: "arrow.up.arrow.down") }
      .help(L10n.render("정렬")).accessibilityLabel(L10n.render("정렬"))
      .accessibilityValue(photos ? recent.photoSort.title : fileSort.title)
  }

  private var browser: some View {
    GeometryReader { geometry in
      ScrollViewReader { proxy in
        browserContent(gridColumns: FileBrowserGridLayout.columnCount(viewportWidth: geometry.size.width),
          listColumns: FileListColumns(width: geometry.size.width), proxy: proxy)
      }
    }
  }

  private func keyboardBrowser<Content: View>(columns: Int, isGrid: Bool, proxy: ScrollViewProxy,
    @ViewBuilder content: () -> Content) -> some View {
    content()
      .focusable().focused($browserFocused)
      .modifier(FileBrowserKeyboard(selection: $selection, ordered: snapshot.order.ids, columns: columns, isGrid: isGrid, proxy: proxy, order: snapshot.order))
      .onKeyPress(.return) { openSelection(); return .handled }
      .onKeyPress(.space) { previewSelection(); return .handled }
      .onKeyPress(characters: CharacterSet(charactersIn: "a")) { key in
        guard key.modifiers.contains(.command) else { return .ignored }
        selectAllItems(); return .handled
      }
  }

  @ViewBuilder private func browserContent(gridColumns: Int, listColumns: FileListColumns, proxy: ScrollViewProxy) -> some View {
    if !preferences.policy.permits(photos ? .photos : .files) {
      ContentUnavailableView {
        Label(photos ? L10n.render("사진 공유가 꺼져 있어요") : L10n.render("파일 공유가 꺼져 있어요"), systemImage: photos ? "photo" : "folder")
      } actions: { Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: photos ? .photos : .files) } }
    } else if !service.isConnected && page == nil {
      ContentUnavailableView { Label(L10n.render("폰을 연결해 주세요"), systemImage: "iphone.slash") }
        actions: { PhoneConnectButton(service: service, pairings: root.pairings).buttonStyle(.borderedProminent) }
    } else if page == nil {
      if recent.loadErrors[kind] != nil {
        let notice = CatalogStatusPresentation.notice(state: .stale, failure: recent.catalogFailures[kind] ?? .unavailable,
          photos: photos, inFolder: !photos && !recent.fileFolder.isEmpty, canNarrow: canNarrowRange, hasRows: false, hasMore: false)
        ContentUnavailableView {
          Label(notice?.message ?? L10n.render("목록을 불러오지 못했어요."), systemImage: CatalogStatusPresentation.symbol(recent.catalogFailures[kind]))
        } actions: {
          if let action = notice?.action {
            Button(CatalogStatusPresentation.title(action)) { perform(action) }.disabled(recent.isBusy)
          }
        }
      } else if !root.permitsAutomaticContentDownloads {
        ContentUnavailableView {
          Label(L10n.render("자동 업데이트를 기다리는 중이에요"), systemImage: "clock.arrow.circlepath")
        } actions: {
          Button(L10n.render("지금 업데이트")) { Task { await root.updateOfflineContentNow() } }
            .disabled(root.isUpdatingOfflineContent)
        }
      } else { ProgressView(L10n.render("불러오는 중")).frame(maxWidth: .infinity, maxHeight: .infinity) }
    } else if page?.access == "permission_required" || page?.access == "folder_required" {
      ContentUnavailableView(photos ? L10n.render("사진 접근 필요") : L10n.render("파일 접근 필요"),
        systemImage: photos ? "photo.badge.exclamationmark" : "folder.badge.questionmark",
        description: Text(photos ? L10n.render("폰의 \(ProductName.app)에서 기능 → 사진을 켜고 전체 사진 또는 선택한 사진을 허용해 주세요.")
          : L10n.render("폰의 \(ProductName.app)에서 기능 → 파일을 켜고 공유할 폴더를 선택하거나 모든 파일 접근을 허용해 주세요. 선택했던 폴더의 권한이 사라졌다면 폴더를 다시 선택해 주세요.")))
    } else if gridView.wrappedValue {
      keyboardBrowser(columns: gridColumns, isGrid: true, proxy: proxy) {
        ScrollView {
          LazyVGrid(columns: FileBrowserGridLayout.items(columns: gridColumns), spacing: RelayMetrics.Spacing.xl) {
            ForEach(items) { item in
              PhoneThumbnailTile(recent: recent, item: item, photos: photos, deviceID: service.status?.deviceID,
                selected: selection.selected.contains(item.id), received: savedURL(item) != nil)
                .modifier(FileItemFocusRing(active: browserFocused && selection.focused == item.id))
                .id(item.id)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { open(item) }
                .simultaneousGesture(TapGesture().onEnded { select(item) })
                .contextMenu { contextMenu(item) }
                .onAppear { appeared(item) }.onDisappear { if photos { recent.thumbnailBecameHidden(item) } }
                .accessibilityAction(named: Text(L10n.render("열기"))) { open(item) }
            }
          }.accessibilityRepresentation {
            VStack(alignment: .leading) {
              ForEach(items) { item in
                Button(item.name) { select(item) }
                  .accessibilityAddTraits(selection.selected.contains(item.id) ? .isSelected : [])
                  .accessibilityAction(named: Text(L10n.render("열기"))) { open(item) }
                  .accessibilityAction(named: Text(L10n.render("미리보기"))) { recent.preview(item, kind: kind) }
                  .accessibilityAction(named: Text(L10n.render("Mac에 받기"))) { if !item.isDirectory { receive([item]) } }
              }
            }.accessibilityElement(children: .contain)
              .accessibilityLabel(photos ? L10n.render("사진 목록") : L10n.render("파일 목록"))
          }.padding(.horizontal, FileBrowserGridLayout.horizontalPadding).padding(.vertical, RelayMetrics.Spacing.xl)
          moreButton
          if items.isEmpty, let empty = CatalogStatusPresentation.emptyText(searching: !search.isEmpty, state: catalogState) {
            Text(empty).foregroundStyle(.secondary).padding()
          }
          if !photos { PhoneFileDropZone(root: root).padding(RelayMetrics.Spacing.xl) }
        }
      }
    } else {
      VStack(spacing: 0) {
        columns(listColumns)
        keyboardBrowser(columns: 1, isGrid: false, proxy: proxy) {
          List(selection: listSelection) {
            ForEach(items) { item in
              fileRow(item, widths: listColumns).tag(item.id).id(item.id)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowSeparator(.hidden)
                .onAppear { appeared(item) }.onDisappear { if photos { recent.thumbnailBecameHidden(item) } }
            }
            moreButton.selectionDisabled()
            if items.isEmpty, let empty = CatalogStatusPresentation.emptyText(searching: !search.isEmpty, state: catalogState) {
              Text(empty).foregroundStyle(.secondary).padding().selectionDisabled()
            }
            PhoneFileDropZone(root: root).padding(RelayMetrics.Spacing.xl).selectionDisabled()
          }.listStyle(.inset(alternatesRowBackgrounds: true))
            .environment(\.defaultMinListRowHeight, RelayMetrics.Size.compactRow)
        }
      }
    }
  }

  private func columns(_ widths: FileListColumns) -> some View {
    HStack(spacing: RelayMetrics.Spacing.l) {
      column(.name).frame(maxWidth: .infinity, alignment: .leading)
      column(.modified).frame(width: widths.modified, alignment: .leading)
      column(.size).frame(width: widths.size, alignment: .leading)
      if widths.showsKind { column(.kind).frame(width: widths.kind, alignment: .leading) }
    }.font(.caption).foregroundStyle(.secondary).buttonStyle(.plain)
      .padding(.horizontal, RelayMetrics.Spacing.xxxl).frame(minHeight: RelayMetrics.Size.compactRow).background(.bar)
  }

  @ViewBuilder private func column(_ sort: FileBrowserSort) -> some View {
    if photos && sort.photoSort == nil {
      Text(sort.title)
    } else {
      Button { if columnSort == sort { recent.setDescending(!recent.descending(kind), kind: kind) }; setSort(sort) } label: {
        HStack(spacing: RelayMetrics.Spacing.xs) {
          Text(sort.title)
          if columnSort == sort { Image(systemName: recent.descending(kind) ? "chevron.down" : "chevron.up").font(.caption2) }
        }
      }.help(sort.title)
    }
  }

  private func fileRow(_ item: ProductRecentItem, widths: FileListColumns) -> some View {
    let selected = selection.selected.contains(item.id)
    return HStack(spacing: RelayMetrics.Spacing.l) {
      HStack(spacing: RelayMetrics.Spacing.m) {
        Image(systemName: FileDisplay.icon(mime: item.mime)).frame(width: RelayMetrics.Size.iconMedium).accessibilityHidden(true)
        Text(item.name).lineLimit(1).truncationMode(.middle)
        if savedURL(item) != nil {
          Image(systemName: "checkmark.circle").font(.caption).accessibilityLabel(L10n.render("Mac에 저장됨"))
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      Text(RelayFormat.fileModified(item.modifiedAtMilliseconds)).lineLimit(1)
        .frame(width: widths.modified, alignment: .leading)
      Text(item.isDirectory ? "" : RelayFormat.byteCount(item.size))
        .frame(width: widths.size, alignment: .leading)
      if widths.showsKind { Text(FileDisplay.kind(mime: item.mime)).lineLimit(1).frame(width: widths.kind, alignment: .leading) }
    }
    .font(.body)
    .padding(.horizontal, RelayMetrics.Spacing.l).frame(minHeight: RelayMetrics.Size.compactRow)
    .modifier(FileItemFocusRing(active: browserFocused && selection.focused == item.id, onAccent: selected))
    .contentShape(Rectangle()).simultaneousGesture(TapGesture(count: 2).onEnded { open(item) })
    .contextMenu { contextMenu(item) }
    .help(item.name + ", " + RelayFormat.fileModified(item.modifiedAtMilliseconds) + ", " + FileDisplay.kind(mime: item.mime))
    .accessibilityElement(children: .combine)
    .accessibilityValue(FileDisplay.kind(mime: item.mime))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityAction(named: Text(L10n.render("열기"))) { open(item) }
  }

  @ViewBuilder private var moreButton: some View {
    if page?.hasMore == true, catalogNotice == nil {
      Button(L10n.render("더 보기")) { manual { await recent.loadMore(kind) } }.disabled(recent.isBusy).padding(RelayMetrics.Spacing.l)
    }
  }

  private var bottomBar: some View {
    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) {
      if !service.isConnected, page != nil {
        Label(L10n.render("마지막 확인된 내용을 표시 중"), systemImage: "clock.arrow.circlepath")
          .font(.caption).foregroundStyle(.secondary)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: RelayMetrics.Spacing.l) { selectionSummary; Spacer(); receiveButtons }
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) { selectionSummary; HStack { receiveButtons } }
      }
      HStack(spacing: RelayMetrics.Spacing.s) {
        Text(L10n.render("받는 위치: \(destination)")).lineLimit(1).truncationMode(.middle)
        Button(L10n.render("바꾸기")) { chooseSavedDestination() }.buttonStyle(.link)
        Spacer()
        if queue.waitingCount > 0 { Text(L10n.render("\(queue.waitingCount)개 대기 중")) }
        if sender.isBusy { Button(L10n.render("취소")) { sender.cancel() } }
      }.font(.caption).foregroundStyle(.secondary)
      if page != nil, let notice = catalogNotice {
        HStack(spacing: RelayMetrics.Spacing.s) {
          Image(systemName: CatalogStatusPresentation.symbol(recent.catalogFailures[kind])).accessibilityHidden(true)
          Text(notice.message).lineLimit(2)
          if let action = notice.action {
            Button(CatalogStatusPresentation.title(action)) { perform(action) }.buttonStyle(.link).disabled(recent.isBusy)
          }
        }.font(.caption).foregroundStyle(.secondary)
      }
      if needsDestination {
        HStack(spacing: RelayMetrics.Spacing.s) {
          Image(systemName: "folder.badge.questionmark").accessibilityHidden(true)
          Text(L10n.render("저장 폴더에 접근할 수 없어요.")).lineLimit(2)
          Button(L10n.render("다른 폴더 선택")) { chooseSavedDestination() }.buttonStyle(.link)
          Button(L10n.render("취소")) { cancelPendingDestination() }.buttonStyle(.link)
        }.font(.caption).foregroundStyle(.secondary)
      }
      if let message = problem ?? pickerNote ?? (sender.message.isEmpty ? nil : sender.message) ?? queue.notice {
        HStack(spacing: RelayMetrics.Spacing.s) {
          Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
          if problem != nil && !blockedItems.isEmpty {
            Button(L10n.render("다른 폴더 선택")) { receiveElsewhere(blockedItems) }.buttonStyle(.link).font(.caption)
          }
        }
      }
    }.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.l).background(.bar)
  }

  private var selectionSummary: some View {
    HStack(spacing: RelayMetrics.Spacing.s) {
      Text(selection.selected.isEmpty ? itemCount
        : CatalogStatusPresentation.selection(selection.selected.count, bytes: selectedBytes, state: catalogState))
        .font(.callout).foregroundStyle(.secondary)
        .modifier(OptionalHelp(text: CatalogStatusPresentation.legacyHelp(catalogState)))
      if let note = sortNote ?? CatalogStatusPresentation.moreNote(state: catalogState, hasMore: page?.hasMore == true) {
        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      if selectingAll { ProgressView().controlSize(.small).help(L10n.render("모두 선택하는 중")) }
    }
  }
  private var sortNote: String? {
    photos ? nil : CatalogStatusPresentation.sortNote(order: recent.fileOrder, state: catalogState,
      loading: sortLoading || catalogState == .loading)
  }
  private var receiveButtons: some View {
    HStack(spacing: RelayMetrics.Spacing.m) {
        if !pendingFiles.isEmpty {
          Button { sharedItemsOpen.toggle() } label: { Image(systemName: "tray.and.arrow.down") }
            .help(L10n.render("공유 받은 항목")).accessibilityLabel(L10n.render("공유 받은 항목"))
            .popover(isPresented: $sharedItemsOpen) { pendingRows }
        }
        if !photos {
          if !service.canRequestPhoneFilePicker, let caption = PhoneFilePickerPresentation.caption(service.phoneFilePickerAvailability,
            pageExplains: !service.isConnected || !preferences.policy.permits(.files)) {
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
          Button(L10n.render("폰에서 파일 선택")) { chooseOnPhone() }
            .disabled(!PhoneFilePickerPresentation.usable(canRequest: service.canRequestPhoneFilePicker,
              availability: service.phoneFilePickerAvailability) || pickerBusy)
            .help(pickerHelp)
            .accessibilityHint(pickerHelp)
        }
        Button(L10n.render("다른 폴더에 받기")) { receiveElsewhere(receivable) }.disabled(receivable.isEmpty || !service.isConnected || selectingAll)
        Button(L10n.render("Mac에 받기")) { receive(receivable) }.buttonStyle(.borderedProminent).disabled(receivable.isEmpty || !service.isConnected || selectingAll)
      }
  }

  @ViewBuilder private func contextMenu(_ item: ProductRecentItem) -> some View {
    Button(L10n.render("열기")) { open(item) }
    Button(L10n.render("미리보기")) { recent.preview(item, kind: kind) }
    if !item.isDirectory {
      Divider()
      Button(L10n.render("Mac에 받기")) { receive(contextItems(item)) }
      Button(L10n.render("다른 폴더에 받기")) { receiveElsewhere(contextItems(item)) }
      Button(L10n.render("공유")) { share(item) }
      if savedURL(item) != nil { Button(L10n.render("Finder에서 보기")) { reveal(item) } }
    }
  }

  private func contextItems(_ item: ProductRecentItem) -> [ProductRecentItem] {
    selection.selected.contains(item.id) ? receivable : [item]
  }
  private func select(_ item: ProductRecentItem) {
    let click = FileClickInput.current()
    guard click.count == 1 else { return }
    cancelSelectAll()
    selection.click(item.id, order: snapshot.order, shift: click.shift, command: click.command)
    browserFocused = true
  }
  private func navigate(_ folder: String) { history.visit(folder); recent.fileFolder = folder }
  private func setSort(_ sort: FileBrowserSort) {
    if photos {
      if let remote = sort.photoSort { recent.setSort(remote, kind: .photos) }
    } else {
      recent.setFileOrder(CatalogFileSort(rawValue: sort.rawValue) ?? .name)
    }
  }
  private func open(_ item: ProductRecentItem) {
    switch FileOpenDecision.decide(isDirectory: item.isDirectory, mime: item.mime, folder: item.folder) {
    case .enterFolder(let folder): navigate(folder)
    case .preview: recent.preview(item, kind: kind)
    case .receive: receive([item])
    }
  }
  private var activeItem: ProductRecentItem? { selectedItems.first { $0.id == selection.focused } ?? selectedItems.first }
  private func openSelection() { if let item = activeItem { open(item) } }
  private func previewSelection() { if let item = activeItem { recent.preview(item, kind: kind) } }
  private var itemCount: String {
    CatalogStatusPresentation.count(items.count, state: catalogState, total: page?.totalCount, searching: !search.isEmpty)
  }
  private func cancelSelectAll() {
    guard selectingAll else { return }
    selectionTask?.cancel(); selectionTask = nil; selectingAll = false
  }
  private func selectAllItems() {
    guard !selectingAll else { return }
    let folder = recent.fileFolder, range = recent.range, device = service.status?.deviceID, query = search
    selectingAll = true
    selectionTask = Task {
      defer { if !Task.isCancelled { selectingAll = false; selectionTask = nil } }
      await ContentDownloadExecution.$userInitiated.withValue(true) { await recent.loadAll(kind) }
      guard !Task.isCancelled, folder == recent.fileFolder, range == recent.range,
        device == service.status?.deviceID, query == search else { return }
      selection.selectAll(snapshot.order.ids)
      if recent.loadErrors[kind] != nil { problem = L10n.render("불러온 항목만 선택했어요. 목록을 새로고침해 주세요.") }
    }
  }
  private func appeared(_ item: ProductRecentItem) {
    if photos { recent.thumbnailBecameVisible(item) }
    if !selectingAll, (photos || !recent.fileOrder.requiresCompleteScope), catalogState != .stale,
      root.permitsAutomaticContentDownloads, item.id == items.last?.id, page?.hasMore == true {
      Task { await recent.loadMore(kind) }
    }
  }
  private func manual(_ work: @escaping @MainActor () async -> Void) {
    Task { await ContentDownloadExecution.$userInitiated.withValue(true) { await work() } }
  }
  private func perform(_ action: CatalogStatusPresentation.Action) {
    switch action {
    case .refresh, .retry: manual { await recent.refresh(kind) }
    case .continueLoading: manual { await recent.loadMore(kind) }
    case .narrowRange: recent.range = .thirtyDays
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
      destinationBookmark = UserDefaults.standard.data(forKey: ProductReceiveDestination.fileDestinationBookmarkKey)
    }
  }


  private func receive(_ items: [ProductRecentItem]) {
    guard !items.isEmpty else { return }
    withSavedDestination(.receive(items))
  }
  private func withSavedDestination(_ work: DestinationWork) {
    guard service.isConnected else { problem = L10n.render("폰이 연결되면 다시 시도해 주세요"); return }
    let device = service.status?.deviceID
    pendingWork = work
    Task {
      guard let directory = await destinationAction.directory(for: Self.destinationKey, purpose: .receive) else { return }
      pendingWork = nil
      await runOrWait(work, into: directory, device: device)
    }
  }
  private func runOrWait(_ work: DestinationWork, into directory: URL, device: String?) async {
    switch FileReceiveReconnect.decision(captured: device, current: service.status?.deviceID, connected: service.isConnected) {
    case .run: await perform(work, into: directory)
    case .wait:
      guard let device else { return }
      reconnectWork = ReconnectWork(device: device, work: work, directory: directory)
      problem = L10n.render("폰이 다시 연결되면 이어서 받아요")
    case .changed: reconnectWork = nil; problem = L10n.render("폰이 바뀌어 작업을 멈췄어요")
    }
  }
  private func resumeAfterReconnect(_ current: String?) {
    guard let waiting = reconnectWork, let current else { return }
    guard current == waiting.device else { reconnectWork = nil; problem = L10n.render("폰이 바뀌어 작업을 멈췄어요"); return }
    guard service.isConnected else { return }
    reconnectWork = nil; problem = nil
    Task { await perform(waiting.work, into: waiting.directory) }
  }
  private func perform(_ work: DestinationWork, into directory: URL) async {
    switch work {
    case .receive(let items): await enqueue(items, into: directory)
    case .share(let item): await receiveThenShare(item, into: directory)
    case .shared(let file):
      if let issue = await FileReceiveDestinationCheck.issue(directory) { problem = issue.message(.receive); return }
      if root.enqueueSharedFile(file, into: directory) != nil { problem = nil }
    }
  }
  private func enqueue(_ items: [ProductRecentItem], into directory: URL) async {
    switch await root.receiveAfterCheckingDestination(items, kind: kind, into: directory) {
    case .success(let ids):
      blockedItems = []
      problem = ids.isEmpty && queue.notice == nil ? L10n.render("받지 못했어요. 연결과 저장 폴더를 확인한 뒤 다시 시도해 주세요.") : nil
    case .failure(let blocked): problem = blocked.issue.message(.receive); blockedItems = items
    }
  }
  private func receiveElsewhere(_ items: [ProductRecentItem]) {
    guard !items.isEmpty else { return }
    let device = service.status?.deviceID
    let panel = NSOpenPanel()
    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
    if case .ready(let url) = destinationAction.state { panel.directoryURL = url }
    panel.prompt = L10n.render("Mac에 받기")
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      Task { await runOrWait(.receive(items), into: url, device: device) }
    }
  }
  private func share(_ item: ProductRecentItem) {
    let key = root.fileReceiptKey(item, kind: kind), revision = ProductRoot.fileRevision(item)
    Task {
      let state = await receipts.verify(key, revision: revision)
      if case .available(let url) = state { FileSharingPresenter.show([url]); return }
      problem = FileReceiptLedger.problem(state)
      withSavedDestination(.share(item))
    }
  }
  private func receiveThenShare(_ item: ProductRecentItem, into directory: URL) async {
    switch await root.receiveAfterCheckingDestination([item], kind: kind, into: directory) {
    case .success(let ids):
      guard let id = ids.first, let url = await queue.result(for: id) else { return }
      problem = nil
      FileSharingPresenter.show([url])
    case .failure(let blocked): problem = blocked.issue.message(.receive); blockedItems = [item]
    }
  }
  private func chooseSavedDestination() {
    let work = pendingWork
    do {
      guard try ProductReceiveDestination.choose() != nil else {
        if work != nil { cancelPendingDestination() }
        return
      }
    } catch { problem = L10n.render("저장 폴더를 다시 선택해 주세요"); return }
    updateDestination()
    if let work { withSavedDestination(work) }
  }
  private func cancelPendingDestination() {
    if destinationAction.pendingItemID == Self.destinationKey { destinationAction.cancel() }
    pendingWork = nil
  }
  private func reveal(_ item: ProductRecentItem) {
    let key = root.fileReceiptKey(item, kind: kind), revision = ProductRoot.fileRevision(item)
    Task {
      let state = await receipts.verify(key, revision: revision)
      if case .available(let url) = state { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      else { problem = FileReceiptLedger.problem(state) ?? L10n.render("저장된 파일 없음") }
    }
  }
  private func receiveShared(_ file: ProductFile) { withSavedDestination(.shared(file)) }
  private var pickerHelp: String {
    service.canRequestPhoneFilePicker ? L10n.render(LocalizedContent(stringLiteral: PhoneFilePickerPresentation.requestHelp))
      : PhoneFilePickerPresentation.help(service.phoneFilePickerAvailability)
  }
  private func chooseOnPhone() {
    let device = service.status?.deviceID
    if service.canRequestPhoneFilePicker, !pickerBusy {
      pickerBusy = true; pickerNote = nil
      Task {
        let sent = (try? await service.requestPhoneFilePicker()) != nil
        pickerBusy = false
        guard service.status?.deviceID == device else { return }
        pickerNote = PhoneFilePickerPresentation.afterRequest(sent: sent)
      }
      return
    }
    guard !pickerBusy, service.phoneFilePickerAvailability.isAvailable else { return }
    pickerBusy = true; pickerNote = nil
    Task {
      let result = await service.chooseFileOnPhone()
      pickerBusy = false
      guard service.status?.deviceID == device else { return }
      pickerNote = PhoneFilePickerPresentation.afterClick(result, availability: service.phoneFilePickerAvailability)
    }
  }
  private var pendingFiles: [ProductFile] {
    let files = service.activeTransport == .mobileData ? mobile.files : (root.sharing?.files ?? []).map {
      ProductFile(id: $0.transferID, name: $0.name, size: $0.byteCount, sha256: $0.sha256, mime: $0.mimeType)
    }
    return files.filter { !photos || $0.mime.hasPrefix("image/") || $0.mime.hasPrefix("video/") }
  }
  private var pendingRows: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
        Text(L10n.render("폰에서 공유한 항목")).font(.headline)
        ForEach(pendingFiles) { file in
          HStack {
            Text(file.name).lineLimit(1)
            Spacer()
            Button(L10n.render("Mac에 받기")) { receiveShared(file) }
          }
        }
      }.padding(RelayMetrics.Spacing.xl)
    }.frame(idealWidth: RelayMetrics.Size.filePopoverWidth, idealHeight: RelayMetrics.Size.filePopoverHeight)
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
    self.root = root; self.photos = photos; recent = root.recentContent; saved = root.savedPhotos
  }
  var body: some View {
    ToolbarRefreshButton(label: photos ? L10n.render("사진 새로고침") : L10n.render("파일 새로고침"),
      busy: ToolbarRefreshBusy.recent(showsSaved: photos && showSaved, savedLoading: saved.isLoading, phoneBusy: recent.isBusy)) {
      if photos && showSaved {
        await root.savedPhotos.reloadAndWait(); await root.savedPhotos.refreshAvailability(); return
      }
      await ContentDownloadExecution.$userInitiated.withValue(true) {
        await recent.refresh(photos ? .photos : .files)
        if photos { await recent.warmAfterConnection() }
        guard !Task.isCancelled else { return }
        if root.service.activeTransport == .mobileData { await root.mobileData.refreshFiles(photos: photos) }
        else { root.sharing?.refreshFiles() }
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
