import AndroidRelayCore
import SwiftUI

struct AppsWorkspace: View {
    let root: ProductRoot
    @StateObject private var model: AppWorkspaceModel
    @Kept private var search: String
    @AppStorage("apps.favoritesOnly") private var favoritesOnly = false
    @AppStorage("app.favorites") private var favorites = ""
    @AppStorage(RecentAppHistory.storageKey) private var recentData = Data()
    @FocusState private var gridFocused: Bool
    @State private var inRecent = false

    init(root: ProductRoot) {
        self.root = root
        _search = Kept(wrappedValue: "", "apps.search", in: root.keptPlaces)
        _model = StateObject(wrappedValue: AppWorkspaceModel(root: root))
    }

    var body: some View {
        VStack(spacing: .zero) {
            if model.state == .content, model.launches.feedback.values.contains(where: { $0.phase == .opening }) {
                AppScreenBlockedNotice(root: root)
            }
            if model.refreshFailed {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Label(L10n.render("앱 목록을 새로 고치지 못했어요"), systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    Button(L10n.render("다시 시도")) { model.refresh(force: true) }.disabled(
                        model.isRefreshing || !model.access.canBrowse)
                }
                .padding(.horizontal, RelayMetrics.Spacing.xxxl).padding(.bottom, RelayMetrics.Spacing.l)
            }
            if model.state == .content, !model.access.isConnected {
                Label(L10n.render("폰과 연결되면 앱을 열 수 있어요"), systemImage: "iphone.slash")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, RelayMetrics.Spacing.xxxl).padding(.bottom, RelayMetrics.Spacing.l)
            }
            if model.state == .content { grid } else { unavailable.frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .navigationTitle(L10n.render("앱"))
        .modifier(
            WorkspaceToolbar(
                title: L10n.render("앱"), text: $search, prompt: L10n.render("앱 검색"),
                minimumWidth: 640
            ) { compact in
                if model.state == .content {
                    WorkspaceCount(text: L10n.render("\(RelayFormat.appCount(model.projection.items.count))개"))
                }
                WorkspaceToggle(
                    title: L10n.render("즐겨찾기"), systemImage: favoritesOnly ? "star.fill" : "star",
                    isOn: $favoritesOnly, iconOnly: compact
                )
                .help(L10n.render("즐겨찾는 앱만 보기")).accessibilityLabel(L10n.render("즐겨찾는 앱만 보기"))
                if model.state == .content && model.isRefreshing {
                    ProgressView().controlSize(.small).accessibilityLabel(L10n.render("앱 목록을 새로 고치는 중"))
                }
                ToolbarRefreshButton(
                    label: L10n.render("앱 목록 새로고침"),
                    busy: ToolbarRefreshBusy.apps(refreshing: model.isRefreshing, canBrowse: model.access.canBrowse)
                ) {
                    model.refresh(force: true)
                }
            }
        )
        .task {
            configure()
            model.activate()
        }
        .task(id: model.launches.nextExpiry) {
            guard let expiry = model.launches.nextExpiry else { return }
            repeat {
                do { try await Task.sleep(for: .seconds(max(0.1, expiry.timeIntervalSinceNow))) } catch { return }
            } while Date() < expiry
            guard !Task.isCancelled else { return }
            model.expireErrors()
        }
        .onChange(of: search) { _, _ in configure() }
        .onChange(of: favoritesOnly) { _, _ in configure() }
        .onChange(of: favorites) { _, _ in configure() }
        .onChange(of: recentData) { _, _ in configure() }
        .onChange(of: L10n.language) { _, _ in configure() }
        .onDisappear { model.deactivate() }
    }

    private var grid: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxl) {
                        if !model.projection.recent.isEmpty {
                            Text(L10n.render("최근 연 앱")).font(.headline)
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: AppGridLayout.spacing) {
                                    ForEach(model.projection.recent) { app in
                                        tile(app, recent: true).frame(width: RelayMetrics.Size.appTileMinimum).id(
                                            "recent-" + app.id)
                                    }
                                }
                            }.scrollIndicators(.hidden)
                            Divider()
                        }
                        LazyVGrid(
                            columns: AppGridLayout.columns, alignment: .leading, spacing: RelayMetrics.Spacing.xxl
                        ) {
                            ForEach(model.projection.items) { app in tile(app).id(app.id) }
                        }
                    }.padding(RelayMetrics.Spacing.xxxl)
                }
                .focusable().focused($gridFocused)
                .onKeyPress(keys: [.return]) { key in
                    guard key.modifiers.isEmpty, let app = model.selectedApp else { return .ignored }
                    open(app)
                    return .handled
                }
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { key in
                    guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
                    let direction: AppGridDirection =
                        switch key.key {
                        case .upArrow: .up
                        case .downArrow: .down
                        case .leftArrow: .left
                        default: .right
                        }
                    if inRecent, let id = model.projection.moveRecent(model.selected, direction: direction) {
                        model.selected = id
                        proxy.scrollTo("recent-" + id)
                        return .handled
                    }
                    model.selected = model.projection.move(
                        inRecent ? nil : model.selected, direction: direction,
                        columns: AppGridLayout.columnCount(width: geometry.size.width - RelayMetrics.Spacing.xxxl * 2))
                    inRecent = false
                    if let id = model.selected { proxy.scrollTo(id) }
                    return .handled
                }
            }
        }
    }

    private func tile(_ app: AndroidApplication, recent: Bool = false) -> some View {
        AppTile(
            app: app, collection: model.collection, deviceID: model.access.deviceID,
            isFavorite: model.favorites.contains(app.packageName),
            isSelected: model.selected == app.id && inRecent == recent,
            isFocused: gridFocused, isOpening: model.launches.feedback[app.packageName]?.phase == .opening,
            showsError: model.launches.showsError(app.packageName), canLaunch: model.access.canLaunch,
            developer: model.developer, isConnected: model.access.isConnected,
            failureDetail: AppWindowIssue.detail(root.appWindows.packageStates[app.packageName]),
            progressDetail: AppWindowIssue.progress(root.appWindows.packageStates[app.packageName]),
            select: {
                model.selected = app.id
                inRecent = recent
                gridFocused = true
            },
            open: {
                inRecent = recent
                open(app)
            },
            toggleFavorite: {
                var value = model.favorites
                if value.contains(app.packageName) {
                    value.remove(app.packageName)
                } else {
                    value.insert(app.packageName)
                }
                favorites = value.sorted().joined(separator: "|")
            })
    }

    @ViewBuilder private var unavailable: some View {
        if model.state == .loading {
            ProgressView(L10n.render("앱 목록을 읽는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: model.state == .disconnected ? "iphone" : "square.grid.2x2")
            } description: {
                if model.state == .permission {
                    Text(root.service.featureOffReason(.screen)?.detail ?? L10n.render("Mac과 폰에서 화면 공유를 허용해 주세요."))
                } else if model.state == .failed {
                    Text(L10n.render("폰 연결을 확인한 뒤 앱 목록을 다시 불러와 주세요."))
                }
            } actions: {
                switch model.state {
                case .disconnected:
                    PhoneConnectButton(service: root.service, pairings: root.pairings).buttonStyle(
                        RelayActionButtonStyle(prominent: true))
                case .permission:
                    FeatureOffActions(service: root.service, feature: .screen)
                case .noResults:
                    Button(L10n.render("검색 지우기")) { search = "" }
                case .noFavorites:
                    Button(L10n.render("모두 보기")) { favoritesOnly = false }
                default:
                    Button(L10n.render("새로고침")) { model.refresh(force: true) }.disabled(model.isRefreshing)
                }
            }
        }
    }

    private var emptyTitle: String {
        switch model.state {
        case .disconnected: root.service.missingPhoneTitle
        case .permission: L10n.render("화면 공유가 꺼져 있어요")
        case .failed: L10n.render("앱 목록을 불러오지 못했어요")
        case .noFavorites: L10n.render("즐겨찾는 앱이 없어요")
        case .noResults: L10n.render("검색 결과가 없어요")
        default: L10n.render("앱이 없어요")
        }
    }

    private func configure() {
        model.configure(
            favorites: favorites, recent: recentData, query: search,
            favoritesOnly: favoritesOnly, language: L10n.language)
    }

    private func open(_ app: AndroidApplication) {
        guard model.access.canLaunch, root.service.allows(.screen),
            root.service.status?.deviceID == model.access.deviceID
        else { return }
        let before = Set(root.applicationLaunchAttempts.attempts.map(\.id))
        model.beginLaunch(app)
        root.openApp(packageName: app.packageName, displayName: app.name, recordRecent: true)
        model.trackLaunch(of: app, since: before)
    }
}

private struct AppScreenBlockedNotice: View {
    let root: ProductRoot
    @ObservedObject private var mirror: MirroringController
    @ObservedObject private var mobile: MobileDataController
    init(root: ProductRoot) {
        self.root = root
        mirror = root.mirror
        mobile = root.mobileData
    }
    var body: some View {
        let host = MirrorHostPresentation.resolve(
            .current(
                root: root,
                state: MirrorPresentationState.resolve(state: mirror.state, recovering: false)))
        if mirror.wantsScreen, host.blocked {
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Text(L10n.render("폰 화면 연결에 문제가 있어 앱을 아직 열지 못했어요")).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(host.title).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                Spacer(minLength: RelayMetrics.Spacing.m)
                Button(L10n.render("다시 시도")) {
                    if host.retry == .tryPathAgain { root.retryScreenPath() } else { root.retryScreenRequest() }
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxxl).padding(.bottom, RelayMetrics.Spacing.l)
        }
    }
}
