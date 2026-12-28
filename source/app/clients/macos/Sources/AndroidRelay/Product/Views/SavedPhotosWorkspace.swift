import AndroidRelayCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum SavedMediaFilter: String, CaseIterable {
    case all, photos, videos
    var title: String {
        switch self {
        case .all: L10n.render("전체")
        case .photos: L10n.render("사진")
        case .videos: L10n.render("동영상")
        }
    }
}

struct SavedPhotosWorkspace: View {
    @ObservedObject var library: SavedPhotoLibrary
    @ObservedObject var destination: ReceiveDestinationAction
    @AppStorage("gridView.photos") private var gridView = true
    @Kept var selection: FileSelectionState<UUID>
    @State private var dragSource = PhoneFileDragSource()
    @State private var previewID: UUID?
    @Binding var search: String
    @State private var projection = FileBrowserProjection<SavedPhoto>()
    @State private var folderProblem: String?
    @State private var clicks = FileClickOwner()
    @FocusState private var focused: Bool
    @AppStorage("photos.savedSortByName") private var byName = false
    @AppStorage("photos.savedDescending") private var descending = true
    @AppStorage("photos.savedMediaFilter") private var filterName = SavedMediaFilter.all.rawValue
    private static let destinationKey = "saved-photos-open-folder"

    private var snapshot: FileBrowserSnapshot<SavedPhoto> {
        projection.value(
            key: .init(
                revision: library.contentRevision, scope: filterName, search: search,
                sort: String(byName), descending: descending, language: L10n.language)
        ) {
            let filter = SavedMediaFilter(rawValue: filterName) ?? .all
            return library.items.filter { item in
                let matches: Bool =
                    switch filter {
                    case .all: true
                    case .photos: !item.isVideo
                    case .videos: item.isVideo
                    }
                return matches && (search.isEmpty || item.name.localizedStandardContains(search))
            }.sorted { first, second in
                let comparison: ComparisonResult =
                    byName ? first.name.localizedStandardCompare(second.name) : first.savedAt.compare(second.savedAt)
                if comparison == .orderedSame { return first.id.uuidString < second.id.uuidString }
                return comparison == (descending ? .orderedDescending : .orderedAscending)
            }
        }
    }
    private var ordered: [SavedPhoto] { snapshot.items }
    private var previewItem: SavedPhoto? { previewID.flatMap { snapshot.byID[$0] } }
    private var activeID: UUID? {
        if let id = selection.focused, selection.selected.contains(id), snapshot.byID[id] != nil { return id }
        return ordered.first { selection.selected.contains($0.id) }?.id
    }
    private var listSelection: Binding<Set<UUID>> {
        Binding(
            get: { selection.selected },
            set: { ids in
                guard ids != selection.selected, clicks.takes(.list) else { return }
                let click = FileClickInput.current()
                selection.updateFromList(ids, order: snapshot.order, extending: click.shift, command: click.command)
            })
    }
    private var needsFolder: Bool {
        ReceiveDestinationPresentation.needsSelection(
            destination.state, pending: destination.pendingItemID, key: Self.destinationKey)
    }
    private func unavailable(_ item: SavedPhoto) -> Bool {
        SavedMediaPresentation.canLocate(library.availability[item.id])
    }
    private func rowStatus(_ item: SavedPhoto) -> String {
        [
            SavedMediaPresentation.availabilityNote(library.availability[item.id], recordedBytes: item.size),
            SavedMediaPresentation.itemFailure(library.failures[item.id]),
        ].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                if gridView {
                    Picker(L10n.render("정렬"), selection: $byName) {
                        Text(L10n.render("저장 날짜")).tag(false)
                        Text(L10n.render("이름")).tag(true)
                    }.labelsHidden().fixedSize()
                }
                Picker(L10n.render("종류"), selection: $filterName) {
                    ForEach(SavedMediaFilter.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }.labelsHidden().fixedSize()
                if gridView {
                    Button {
                        descending.toggle()
                    } label: {
                        Image(systemName: descending ? "arrow.down" : "arrow.up")
                    }
                    .help(descending ? L10n.render("내림차순") : L10n.render("오름차순"))
                    .accessibilityLabel(L10n.render("정렬 방향 바꾸기"))
                }
                Button(L10n.render("저장 폴더 열기")) { openSaveFolder() }.disabled(destination.state == .resolving)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }.padding(.horizontal, RelayMetrics.Size.fileEdge).frame(minHeight: RelayMetrics.Size.fileBar)
            Divider()
            if library.isLoading && library.items.isEmpty {
                ProgressView(L10n.render("불러오는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if ordered.isEmpty {
                if library.items.isEmpty, let problem = library.problem {
                    ContentUnavailableView {
                        Label(L10n.render("저장 목록을 열 수 없어요"), systemImage: "folder.badge.questionmark")
                    } description: {
                        Text(problem)
                    } actions: {
                        Button(L10n.render("다시 시도")) { Task { await library.reloadAndWait() } }
                    }
                } else if !search.isEmpty || filterName != SavedMediaFilter.all.rawValue {
                    ContentUnavailableView {
                        Label(L10n.render("검색 결과가 없어요"), systemImage: "magnifyingglass")
                    } actions: {
                        Button(L10n.render("모두 보기")) {
                            search = ""
                            filterName = SavedMediaFilter.all.rawValue
                        }
                    }
                } else {
                    ContentUnavailableView(L10n.render("Mac에 받은 항목이 없어요"), systemImage: "photo.stack")
                }
            } else {
                GeometryReader { geometry in
                    let columns = FileBrowserGridLayout.columnCount(viewportWidth: geometry.size.width)
                    ScrollViewReader { proxy in
                        Group {
                            if gridView {
                                ScrollView {
                                    LazyVGrid(
                                        columns: FileBrowserGridLayout.items(columns: columns),
                                        spacing: RelayMetrics.Spacing.xl
                                    ) {
                                        ForEach(ordered) { item in
                                            cell(item, widths: nil)
                                        }
                                    }.accessibilityRepresentation {
                                        VStack(alignment: .leading) {
                                            ForEach(ordered) { item in
                                                Button(item.name) { select(item) }
                                                    .accessibilityAddTraits(
                                                        selection.selected.contains(item.id) ? .isSelected : []
                                                    )
                                                    .accessibilityValue(rowStatus(item))
                                                    .accessibilityAction(named: Text(L10n.render("미리보기"))) {
                                                        previewID = item.id
                                                    }
                                                    .accessibilityAction(named: Text(L10n.render("Finder에서 보기"))) {
                                                        library.showInFinder(item)
                                                    }
                                                    .modifier(
                                                        OptionalAccessibilityAction(
                                                            name: L10n.render("파일 다시 찾기"),
                                                            action: unavailable(item) ? { locate(item) } : nil)
                                                    )
                                                    .accessibilityAction(named: Text(L10n.render("목록에서 제거"))) {
                                                        forget([item])
                                                    }
                                            }
                                        }.accessibilityElement(children: .contain).accessibilityLabel(
                                            L10n.render("Mac에 받은 항목"))
                                    }.padding(.horizontal, FileBrowserGridLayout.horizontalPadding).padding(
                                        .vertical, RelayMetrics.Spacing.xl)
                                }
                                .onAppear { if let id = activeID { proxy.scrollTo(id, anchor: .center) } }
                            } else {
                                FileListTable(
                                    width: geometry.size.width, source: .savedPhotos,
                                    columnSort: byName ? .name : .modified,
                                    descending: descending,
                                    selectSort: { column in
                                        if byName == (column == .name) {
                                            descending.toggle()
                                        } else {
                                            byName = column == .name
                                        }
                                    }
                                ) { widths in
                                    List(selection: listSelection) {
                                        ForEach(ordered) { item in
                                            cell(item, widths: widths)
                                                .tag(item.id).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                                        }
                                    }.listStyle(.plain).contentMargins(.horizontal, 0, for: .scrollContent)
                                        .startsAt(self.activeID, in: proxy)
                                }
                            }
                        }
                        .focusable().focused($focused)
                        .modifier(
                            FileBrowserKeyboard(
                                selection: _selection, order: snapshot.order,
                                gridColumns: gridView ? columns : nil, proxy: proxy,
                                open: { previewID = $0 }, preview: { previewID = $0 }))
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                HStack {
                    Text(
                        selection.selected.isEmpty
                            ? L10n.render("\(ordered.count)개") : L10n.render("\(selection.selected.count)개 선택됨")
                    )
                    .font(.callout).foregroundStyle(.secondary)
                    if let problem = folderProblem
                        ?? (ordered.isEmpty ? nil : SavedMediaPresentation.footer(problem: library.problem))
                    {
                        Text(problem).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let id = activeID, selection.selected.count == 1, let item = snapshot.byID[id] {
                        if unavailable(item) {
                            Button(L10n.render("파일 다시 찾기")) { locate(item) }
                        } else {
                            Button(L10n.render("Finder에서 보기")) { library.showInFinder(item) }
                        }
                        Button(L10n.render("미리보기")) { previewID = id }
                            .help(L10n.render("미리보기 (스페이스바)"))
                    }
                }
                if needsFolder {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        Image(systemName: "folder.badge.questionmark").accessibilityHidden(true)
                        Text(L10n.render("저장 폴더에 접근할 수 없어요.")).lineLimit(2)
                        Button(L10n.render("다른 폴더 선택")) { chooseFolder() }.buttonStyle(RelayActionButtonStyle())
                        Button(L10n.render("취소")) { destination.cancel() }.buttonStyle(RelayActionButtonStyle())
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, RelayMetrics.Size.fileEdge).padding(.vertical, RelayMetrics.Spacing.m)
                .frame(minHeight: RelayMetrics.Size.fileFooter)
        }
        .onChange(of: library.isLoading ? nil : snapshot.order.ids, initial: true) { _, ids in
            guard let ids else { return }
            selection.reconcile(snapshot.order)
            if let previewID, !ids.contains(previewID) { self.previewID = nil }
        }
        .task(id: library.items) { await library.refreshAvailability() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await library.refreshAvailability() }
        }
        .onDisappear { if destination.pendingItemID == Self.destinationKey { destination.cancel() } }
        .sheet(isPresented: Binding(get: { previewID != nil }, set: { if !$0 { previewID = nil } })) {
            VStack(spacing: 0) {
                FilePreviewBar(
                    title: previewItem?.name ?? "", index: snapshot.order.ids.firstIndex { $0 == previewID },
                    count: ordered.count, move: move, dismiss: { previewID = nil },
                    closesWithSpace: previewItem?.isVideo == false)
                Divider()
                if let item = previewItem {
                    if unavailable(item) {
                        VStack(spacing: RelayMetrics.Spacing.l) {
                            Image(systemName: "questionmark.square.dashed").font(
                                .system(size: RelayMetrics.Size.filePreviewSymbol)
                            ).foregroundStyle(.secondary)
                            Text(
                                SavedMediaPresentation.availabilityNote(
                                    library.availability[item.id], recordedBytes: item.size) ?? ""
                            ).font(.headline)
                            if let failure = SavedMediaPresentation.itemFailure(library.failures[item.id]) {
                                Text(failure).font(.callout).foregroundStyle(.secondary)
                            }
                            HStack {
                                Button(L10n.render("파일 다시 찾기")) { locate(item) }
                                Button(L10n.render("목록에서 제거")) { forget([item]) }
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        QuickLookFileView(url: library.url(for: item))
                            .id(SavedPhotoQuickLookKey(item: item, availability: library.availability[item.id]))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Divider()
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            let note = rowStatus(item)
                            Text(
                                note.isEmpty
                                    ? RelayFormat.byteCount(item.currentSize(library.availability[item.id])) : note
                            )
                            .font(.callout).foregroundStyle(note.isEmpty ? Color.secondary : RelayStatusColor.warning)
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if !item.isVideo { Button(L10n.render("복사")) { library.copy(item) } }
                            Button(L10n.render("공유")) { FileSharingPresenter.show([library.url(for: item)]) }
                            Button(L10n.render("Finder에서 보기")) { library.showInFinder(item) }
                        }.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.l)
                    }
                }
            }.frame(
                minWidth: RelayMetrics.Size.filePreviewMinimumWidth, idealWidth: RelayMetrics.Size.filePreviewWidth,
                minHeight: RelayMetrics.Size.filePreviewMinimumHeight, idealHeight: RelayMetrics.Size.filePreviewHeight)
        }
    }
    @ViewBuilder private func cell(_ item: SavedPhoto, widths: FileListColumns?) -> some View {
        let tile = SavedPhotoTile(
            library: library, item: item, selected: selection.selected.contains(item.id),
            availability: library.availability[item.id], failure: library.failures[item.id],
            revision: library.contentRevision, widths: widths
        )
        .modifier(
            FileItemFocusRing(
                active: focused && selection.focused == item.id,
                onAccent: widths != nil && selection.selected.contains(item.id))
        )
        .id(item.id).contentShape(Rectangle())
        .simultaneousGesture(TapGesture(count: 2).onEnded { previewID = item.id })
        .contextMenu { contextMenu(item) }
        .accessibilityAction(named: Text(L10n.render("미리보기"))) { previewID = item.id }
        Group {
            if widths == nil {
                tile.simultaneousGesture(TapGesture().onEnded { select(item) })
            } else {
                tile.simultaneousGesture(TapGesture().onEnded { if clicks.takes(.row) { select(item) } })
            }
        }.simultaneousGesture(
            DragGesture(minimumDistance: 4).onChanged { _ in
                guard !unavailable(item) else { return }
                let photos = snapshot.dragged(item, selection: selection.selected).filter { !unavailable($0) }
                dragSource.beginSaved(photos.map { library.url(for: $0) })
            })
    }

    @ViewBuilder private func contextMenu(_ item: SavedPhoto) -> some View {
        let missing = unavailable(item)
        Button(L10n.render("미리보기")) { previewID = item.id }
        Button(L10n.render("열기")) { library.open(item) }.disabled(missing)
        if !item.isVideo { Button(L10n.render("복사")) { library.copy(item) }.disabled(missing) }
        Button(L10n.render("공유")) {
            let photos = snapshot.dragged(item, selection: selection.selected).filter { !unavailable($0) }
            FileSharingPresenter.show(photos.map { library.url(for: $0) })
        }.disabled(missing)
        Button(L10n.render("Finder에서 보기")) { library.showInFinder(item) }.disabled(missing)
        Divider()
        if missing { Button(L10n.render("파일 다시 찾기")) { locate(item) } }
        Button(L10n.render("목록에서 제거")) { forget(snapshot.dragged(item, selection: selection.selected)) }
    }
    private func select(_ item: SavedPhoto) {
        let click = FileClickInput.current()
        guard click.count == 1 else { return }
        selection.click(item.id, order: snapshot.order, shift: click.shift, command: click.command)
        focused = true
    }
    private func adjacent(_ offset: Int) -> UUID? {
        guard let previewID else { return nil }
        return FilePreviewNavigation.adjacent(to: previewID, offset: offset, in: snapshot.order.ids)
    }
    private func move(_ offset: Int) {
        if let next = adjacent(offset) {
            previewID = next
            if selection.selected.count <= 1 { selection.click(next, order: snapshot.order) }
        }
    }

    private func locate(_ item: SavedPhoto) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, .movie]
        panel.message = L10n.render("\(item.name) 파일을 찾아 선택해 주세요.")
        panel.prompt = L10n.render("선택")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do { try await library.relink(item.id, to: url) } catch {}
            }
        }
    }
    private func forget(_ items: [SavedPhoto]) {
        let ids = Set(items.map(\.id))
        Task {
            do {
                try await library.forget(ids)
                if let previewID, ids.contains(previewID) { self.previewID = nil }
            } catch {}
        }
    }
    private func openSaveFolder() {
        Task {
            if let url = await destination.directory(for: Self.destinationKey, purpose: .openFolder) {
                folderProblem = NSWorkspace.shared.open(url) ? nil : L10n.render("저장 폴더를 다시 선택해 주세요")
            }
        }
    }
    private func chooseFolder() {
        do {
            guard try ProductReceiveDestination.choose() != nil else {
                destination.cancel()
                return
            }
        } catch {
            folderProblem = L10n.render("저장 폴더를 다시 선택해 주세요")
            return
        }
        folderProblem = nil
        openSaveFolder()
    }
}

private struct SavedPhotoTile: View {
    let library: SavedPhotoLibrary
    let item: SavedPhoto
    let selected: Bool
    let availability: SavedMediaAvailability?
    let failure: SavedMediaFailure?
    let revision: UInt64
    let widths: FileListColumns?
    @State private var image: NSImage?
    @State private var duration: String?
    @State private var hovered = false
    private var unavailable: Bool { SavedMediaPresentation.canLocate(availability) }
    private var note: String? { SavedMediaPresentation.availabilityNote(availability, recordedBytes: item.size) }
    private var failureText: String? { SavedMediaPresentation.itemFailure(failure) }
    private var status: String? {
        let parts = [note, failureText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    private var gridItem: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            ZStack(alignment: .bottom) {
                Rectangle().fill(Color.secondary.opacity(0.06))
                if let image, !unavailable {
                    Image(nsImage: image).resizable().scaledToFit().padding(RelayMetrics.Spacing.xxs)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if unavailable {
                    VStack(spacing: RelayMetrics.Spacing.xs) {
                        Image(systemName: "questionmark.square.dashed").font(.title2).foregroundStyle(.secondary)
                        if let note {
                            Text(note).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                    }.padding(RelayMetrics.Spacing.m).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Image(systemName: item.isVideo ? "play.rectangle" : "photo").font(.largeTitle).foregroundStyle(
                        .secondary
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if hovered || selected {
                    Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                        .padding(RelayMetrics.Spacing.m).frame(maxWidth: .infinity).background(.regularMaterial)
                }
                if item.isVideo {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        Image(systemName: "video")
                        Text(RelayFormat.byteCount(item.currentSize(availability)))
                        if let duration, !unavailable { Text(duration).monospacedDigit() }
                    }.font(.caption2).foregroundStyle(.white).padding(RelayMetrics.Spacing.xs).background(
                        .black.opacity(0.7), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
                    )
                    .padding(RelayMetrics.Spacing.m).frame(
                        maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }.frame(height: RelayMetrics.Size.fileTileMinimum).clipShape(
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
            Text(RelayFormat.listDate(item.savedAt)).font(.caption).foregroundStyle(.secondary)
            if let failureText {
                Label(failureText, systemImage: "exclamationmark.circle").font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }.padding(RelayMetrics.Spacing.xs).background(
            selected ? Color.accentColor.opacity(0.12) : .clear,
            in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
        )
        .overlay(
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(
                selected ? Color.accentColor : .clear, lineWidth: 2)
        )
        .onHover { hovered = $0 }.help(status.map { item.name + ", " + $0 } ?? item.name)
    }
    var body: some View {
        Group {
            if let widths {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Group {
                            if let image, !unavailable {
                                Image(nsImage: image).resizable().scaledToFit()
                            } else {
                                Image(
                                    systemName: unavailable
                                        ? "questionmark.square.dashed" : item.isVideo ? "video" : "photo")
                            }
                        }.frame(width: 32, height: 32).clipShape(
                            RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                            Text(item.name).lineLimit(1).truncationMode(.middle)
                            if let status {
                                Text(status).font(.caption).lineLimit(2).foregroundStyle(
                                    selected ? Color.primary : RelayStatusColor.warning)
                            }
                        }
                    }.frame(width: widths.name, alignment: .leading)
                    Text(RelayFormat.listDate(item.savedAt))
                        .lineLimit(1).frame(width: widths.modified, alignment: .leading)
                    if widths.showsKind {
                        Text(FileDisplay.kind(mime: item.mime)).lineLimit(1).frame(
                            width: widths.kind, alignment: .leading)
                    }
                    Text(RelayFormat.byteCount(item.currentSize(availability))).monospacedDigit().lineLimit(1).frame(
                        width: widths.size, alignment: .trailing)
                }.frame(maxWidth: .infinity, minHeight: 44).help(status ?? item.name)
            } else {
                gridItem
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(item.name)
        .accessibilityValue(status ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: "\(item.id.uuidString)-\(revision)") {
            if unavailable {
                image = nil
                duration = nil
                return
            }
            let loaded = await library.thumbnail(item)
            guard !Task.isCancelled else { return }
            image = loaded
            guard widths == nil, item.isVideo else {
                duration = nil
                return
            }
            let seconds = await library.duration(item)
            guard !Task.isCancelled else { return }
            duration = FilePreviewNavigation.duration(seconds)
        }
    }
}

struct SavedPhotoQuickLookKey: Hashable {
    let id: UUID
    let path: String
    let version: SavedMediaVersion?
    init(item: SavedPhoto, availability: SavedMediaAvailability?) {
        id = item.id
        path = item.path
        if case .available(let value)? = availability { version = value } else { version = nil }
    }
}
