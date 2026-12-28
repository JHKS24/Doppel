import AndroidRelayCore
import SwiftUI

struct NotificationListHeader<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollsWhenTall { VStack(spacing: 0) { content } }
    }
}

struct NotificationsPage: View {
    let root: ProductRoot
    private let collection: ProductCollections
    @StateObject private var observation: NotificationPageObservation
    @ObservedObject private var service: ProductService
    @ObservedObject private var notificationCenter: RelayUserNotifications
    @ObservedObject private var drafts: NotificationReplyDrafts
    @Kept private var search: String
    @AppStorage private var mode: NotificationListMode
    @Kept private var expandedApps: Set<String>
    @State private var replyTarget: String?
    @State private var autoDismissRule: NotificationAutoDismissRule?
    @State private var clearTargets: NotificationClearTargets?
    @State private var visible = false
    @State private var watchingCodes = false
    @State private var deletingArchived = Set<String>()
    @State private var archiveDeleteFailed = Set<String>()
    @State private var archivedToClear: [String] = []
    @State private var confirmingArchiveClear = false
    @State private var dateReference = Date()
    @State private var passingRoom: CGFloat = 0
    @State private var pointerInside = false
    @State private var order: NotificationListOrder?
    private struct TurnedOffApp {
        let id = UUID()
        let name: String
        let policy: NotificationAppPolicy
    }
    @State private var turnedOff: TurnedOffApp?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.controlActiveState) private var windowState

    init(root: ProductRoot, mode: NotificationListMode = .grouped) {
        _mode = AppStorage(wrappedValue: mode, "notifications.mode")
        _search = Kept(wrappedValue: "", "notifications.search", in: root.keptPlaces)
        _expandedApps = Kept(wrappedValue: [], "notifications.expandedApps", in: root.keptPlaces)
        self.root = root
        collection = root.collections
        drafts = root.collections.replyDrafts
        notificationCenter = root.localStatusNotifications
        _observation = StateObject(wrappedValue: NotificationPageObservation(root.collections))
        service = root.service
    }

    private var snapshot: NotificationListSnapshot {
        collection.notificationSnapshot(search: search)
    }

    private var archivedRows: [ArchivedNotificationPresentation] {
        collection.archivedNotifications(search: search).compactMap {
            try? ArchivedNotificationPresentation($0, collection: collection)
        }
    }

    private var phoneActionsAllowed: Bool {
        NotificationPhoneActions.allowed(
            notificationsAllowed: service.allows(.notifications),
            lock: notificationCenter.phoneActionLockState)
    }
    private var answering: Set<String> { drafts.answering(on: collection.notificationDeviceID) }
    private var receiptsAvailable: Bool { service.status?.actionReceiptsAvailable == true }

    private var codesNoticeWanted: Bool {
        service.preferences.isAuthority && service.isConnected && service.allows(.notifications)
            && (collection.notifications.contains { $0.hiddenByAndroid == true }
                || root.sensitiveCodes.noticeState != nil)
    }

    private func turnOff(_ item: AndroidNotificationSnapshot) {
        let policies = root.uiControls.notifications
        turnedOff = TurnedOffApp(
            name: item.applying(collection.customization(for: item)).appName,
            policy: policies.policy(for: item.packageName))
        Task { await policies.disableIntegration(for: item.packageName) }
    }

    private func undoTurningOff(_ app: TurnedOffApp) {
        turnedOff = nil
        Task {
            await root.uiControls.notifications.restore(app.policy)
            await collection.refreshNotifications()
        }
    }

    private func reveal(_ id: String) {
        if !snapshot.chronological.contains(where: { $0.id == id }), !archivedRows.contains(where: { $0.id == id }) {
            search = ""
        }
        if mode == .grouped,
            let group = collection.notificationSnapshot().groups.first(where: { $0.items.contains { $0.id == id } })
        {
            expandedApps.insert(group.id)
        }
        replyTarget = id
    }

    private func watchCodes(_ value: Bool) {
        guard value != watchingCodes else { return }
        watchingCodes = value
        root.sensitiveCodes.watch(value)
    }

    private var previewMenu: some View {
        Button {
            ChoicePopUpMenu.popUp(
                NotificationPreviewChoice.all.map { policy in
                    .init(
                        title: NotificationPreviewChoice.title(policy),
                        checked: observation.state.previewPolicy == policy
                    ) {
                        collection.setDefaultPreviewPolicy(policy)
                    }
                })
        } label: {
            WorkspaceMenuLabel(title: NotificationPreviewChoice.title(observation.state.previewPolicy))
        }
        .buttonStyle(RelayActionButtonStyle())
        .accessibilityLabel(L10n.render("알림 미리보기"))
        .accessibilityValue(NotificationPreviewChoice.title(observation.state.previewPolicy))
        .disabled(!root.preferences.isAuthority).help(NotificationPreviewChoice.help)
    }

    @ViewBuilder private var notificationActions: some View {
        Button {
            DoppActivityWindow.shared.open(root)
        } label: {
            Label(L10n.render("Dopp 알림"), systemImage: "tray.full")
        }.help(L10n.render("Dopp 알림"))
        ProductNotificationDeliveryMenu(collection: collection, destinations: root.uiControls.notifications)
    }

    var body: some View {
        let _ = observation.state
        let archived = archivedRows
        let empty = collection.notificationContentIsEmpty(search: search)
        let access = collection.notificationRowsAccess
        let live = access == .live
        let kept = access != .hidden && !collection.notifications.isEmpty
        let displayed = kept ? snapshot.held(order) : NotificationListSnapshot([])
        let refresh = NotificationRefreshState(
            available: live && !service.notificationUpdatesPaused,
            refreshing: collection.refreshingNotifications, failed: collection.notificationRefreshFailed)
        VStack(spacing: 0) {
            NotificationListHeader {
                NotificationHealthNotice(
                    collection: collection, hasRows: !displayed.isEmpty, refresh: refresh, center: notificationCenter,
                    codes: root.sensitiveCodes, copier: root.codeCopier, passing: false)
                NotificationListNotices(
                    collection: collection, notifications: notificationCenter, hasRows: !displayed.isEmpty)
                NotificationSavedReplies(
                    collection: collection, actionsAllowed: phoneActionsAllowed,
                    receiptsAvailable: receiptsAvailable, locked: notificationCenter.phoneActionLockState == .locked)
                if let retention = root.notificationPolicy.retentionController {
                    ArchivedNotificationNote(retention: retention)
                }
            }
            if !service.isConnected, !kept {
                ContentUnavailableView {
                    V4ConnectionReading(root: root) { state in
                        Label(
                            V4DeviceCard.stopMessage(state, hasItems: false) ?? service.missingPhoneTitle,
                            systemImage: "iphone.slash")
                    }
                } actions: {
                    PhoneConnectButton(service: service, pairings: root.pairings)
                        .buttonStyle(RelayActionButtonStyle(prominent: true))
                }
                .frame(maxHeight: archived.isEmpty ? .infinity : nil)
            } else if !live, !kept {
                ContentUnavailableView {
                    Label(L10n.render("알림을 사용할 수 없어요"), systemImage: "bell.slash")
                } description: {
                    if let reason = service.featureOffReason(.notifications),
                        reason
                            != NotificationHealthIssue.interruption(collection.notificationListenerHealth).map(
                                FeatureOffReason.notificationService)
                    {
                        Text(reason.detail)
                    }
                } actions: {
                    FeatureOffActions(service: service, feature: .notifications)
                }
                .frame(maxHeight: archived.isEmpty ? .infinity : nil)
            } else if empty, !search.isEmpty {
                ContentUnavailableView(L10n.render("검색 결과가 없어요"), systemImage: "magnifyingglass").frame(
                    maxHeight: .infinity)
            } else if empty, service.notificationUpdatesPaused {
                ContentUnavailableView(
                    L10n.render("이동통신망에서 알림 업데이트 멈춤"), systemImage: "pause.circle",
                    description: Text(L10n.render("Wi-Fi에 연결되면 다시 받아요. 폰 앱의 연결 탭에서 바꿀 수 있어요."))
                )
                .frame(maxHeight: .infinity)
            } else if empty, refresh == .loading {
                ProgressView(L10n.render("알림 업데이트 중")).frame(maxHeight: .infinity)
            } else if empty, refresh == .failed {
                ContentUnavailableView {
                    Label(L10n.render("알림을 새로고침하지 못했어요."), systemImage: "bell.badge")
                } actions: {
                    retryRefresh
                }.frame(maxHeight: .infinity)
            } else if empty {
                ContentUnavailableView(L10n.render("새 알림이 없어요"), systemImage: "bell").frame(maxHeight: .infinity)
            }
            if !displayed.isEmpty || !archived.isEmpty {
                ScrollViewReader { proxy in
                    notificationList(displayed, archived: archived, proxy: proxy)
                        .environment(\.notificationScroll, proxy)
                        .onChange(of: replyTarget, initial: true) { _, id in
                            guard let id else { return }
                            if mode == .grouped,
                                let group = displayed.groups.first(where: { $0.items.contains { $0.id == id } })
                            {
                                proxy.scrollTo(group.id, anchor: .top)
                                if !group.stacked { replyTarget = nil }
                            } else {
                                proxy.scrollTo(id, anchor: .center)
                                replyTarget = nil
                            }
                        }
                }
            }
        }
        .overlay(alignment: .bottom) {
            passingLines(refresh: refresh, hasRows: !displayed.isEmpty, empty: empty)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    passingRoom = max(passingRoom, $0)
                }
        }
        .transformPreference(ShellPageProblem.self) { $0 = refresh.pageProblem ?? $0 }
        .modifier(
            WorkspaceToolbar(
                title: L10n.render("알림"), text: $search, prompt: L10n.render("알림 검색"),
                minimumWidth: 824, compactWidth: L10n.language == .english ? 1120 : 872, menuWidth: 520
            ) { compact in
                WorkspaceViewChoice(
                    title: L10n.render("알림 보기"), choices: NotificationListMode.allCases, selection: $mode
                ) {
                    $0 == .grouped ? L10n.render("앱별") : L10n.render("시간순")
                }.controlSize(compact ? .small : .regular)
                if compact {
                    notificationActions.buttonStyle(RelayToolbarIconStyle())
                    WorkspaceMoreMenu {
                        Section(L10n.render("알림 미리보기")) {
                            ForEach(NotificationPreviewChoice.all, id: \.self) { policy in
                                Toggle(
                                    NotificationPreviewChoice.title(policy),
                                    isOn: Binding(
                                        get: { observation.state.previewPolicy == policy },
                                        set: { if $0 { collection.setDefaultPreviewPolicy(policy) } }))
                            }
                        }.disabled(!root.preferences.isAuthority)
                    }
                } else {
                    notificationActions.labelStyle(.titleAndIcon).buttonStyle(RelayActionButtonStyle())
                    previewMenu
                }
            }
        )
        .confirmationDialog(
            L10n.render("표시된 알림을 지울까요?"),
            isPresented: Binding(get: { clearTargets != nil }, set: { if !$0 { clearTargets = nil } }),
            titleVisibility: .visible, presenting: clearTargets
        ) { targets in
            Button(L10n.render("폰에서도 지우기"), role: .destructive) {
                Task { await collection.clearDisplayedNotifications(targets.rows, target: targets.device) }
            }.disabled(!phoneActionsAllowed)
            Button(L10n.render("취소"), role: .cancel) {}
        } message: { targets in
            Text(
                L10n.render("표시된 알림 중 \(targets.rows.count)개를 폰에서도 지워요. 내용이 바뀌었거나 일괄 삭제할 수 없는 알림은 남아요.")
                    + (targets.hiddenCount > 0 ? " " + L10n.render("접혀 있는 알림 \(targets.hiddenCount)개는 지우지 않아요.") : ""))
        }
        .confirmationDialog(
            L10n.render("폰에서 옮겨 온 알림을 지울까요?"), isPresented: $confirmingArchiveClear, titleVisibility: .visible
        ) {
            Button(L10n.render("지우기"), role: .destructive) { deleteArchived(archivedToClear) }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("알림 \(archivedToClear.count)개를 폰과 이 Mac에서 지워요."))
        }
        .onAppear {
            visible = true
            dateReference = Date()
            if scenePhase == .active { collection.markNotificationsViewed() }
        }
        .onReceive(collection.replyDraftRestore.restored) { reveal($0.notificationID) }
        .onReceive(collection.revealedNotification) { id in
            guard let id else { return }
            collection.revealedNotification.send(nil)
            reveal(id)
        }
        .task(id: turnedOff?.id) {
            guard turnedOff != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { turnedOff = nil }
        }
        .onChange(of: service.identityEpoch) { _, _ in
            replyTarget = nil
            turnedOff = nil
            clearTargets = nil
            archivedToClear = []
            confirmingArchiveClear = false
            Task { await collection.loadPendingReplies() }
        }
        .onDisappear {
            visible = false
            watchCodes(false)
        }
        .onChange(of: visible && codesNoticeWanted) { _, value in watchCodes(value) }
        .onChange(of: pointerInside && windowState != .inactive) { _, holds in
            order = holds ? NotificationListOrder(snapshot) : nil
        }
        .onChange(of: search) { _, _ in
            if order != nil { order = NotificationListOrder(snapshot) }
        }
        .onChange(of: observation.state.revision) { _, _ in
            if order != nil { order = NotificationListOrder(snapshot.held(order)) }
            expandedApps.formIntersection(collection.notificationSnapshot().groups.map(\.id))
            if visible, scenePhase == .active { collection.markNotificationsViewed() }
        }
        .onChange(of: collection.archivedNotificationRows) { _, _ in
            if visible, scenePhase == .active { collection.markNotificationsViewed() }
        }
        .onChange(of: scenePhase) { _, phase in
            if visible, phase == .active {
                dateReference = Date()
                collection.markNotificationsViewed()
                Task { await collection.loadPendingReplies() }
                if watchingCodes { Task { await root.sensitiveCodes.refresh() } }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in dateReference = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in dateReference = Date()
        }
        .task {
            await collection.loadPendingReplies()
            await collection.refreshNotifications()
        }
        .sheet(item: $autoDismissRule) { NotificationAutoDismissEditor(collection: collection, rule: $0) }
        .environmentObject(root.preferences)
    }

    private func passingLines(refresh: NotificationRefreshState, hasRows: Bool, empty: Bool) -> some View {
        VStack(spacing: 0) {
            if let turnedOff {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(L10n.render("\(turnedOff.name) 알림을 껐어요")).lineLimit(1)
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    Button(L10n.render("되돌리기")) { undoTurningOff(turnedOff) }.fixedSize()
                }
                .font(.callout).padding(.horizontal, RelayMetrics.Spacing.xxl).padding(
                    .vertical, RelayMetrics.Spacing.m)
            }
            if let message = collection.notificationStatusMessage {
                Text(message).font(.callout).foregroundStyle(RelayStatusColor.supporting)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.m)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            NotificationHealthNotice(
                collection: collection, hasRows: hasRows, refresh: refresh, center: notificationCenter,
                codes: root.sensitiveCodes, copier: root.codeCopier, passing: true,
                away: service.isConnected ? nil : root.connectionState(),
                connect: service.isConnected ? nil : PhoneConnectButton(service: service, pairings: root.pairings))
            if !empty, service.notificationUpdatesPaused {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Label(L10n.render("이동통신망에서 알림 업데이트 멈춤"), systemImage: "pause.circle")
                    Text(L10n.render("Wi-Fi에 연결되면 다시 받아요. 폰 앱의 연결 탭에서 바꿀 수 있어요.")).font(.caption)
                }
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.m)
            }
            if refresh.showsRetryBelowList(empty: empty, searching: !search.isEmpty) {
                HStack {
                    Text(L10n.render("알림을 새로고침하지 못했어요.")).foregroundStyle(.secondary)
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    retryRefresh
                }
                .font(.callout).padding(.horizontal, RelayMetrics.Spacing.xxl).padding(
                    .vertical, RelayMetrics.Spacing.m)
            }
        }
        .background(.bar)
    }

    private var retryRefresh: some View {
        Button(L10n.render("다시 시도")) { Task { await collection.refreshNotifications() } }
            .disabled(!phoneActionsAllowed)
    }

    private func notificationList(
        _ values: NotificationListSnapshot, archived: [ArchivedNotificationPresentation], proxy: ScrollViewProxy
    ) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                if !values.inProgress.isEmpty {
                    sectionTitle("진행 중", count: values.inProgress.count)
                    ForEach(values.inProgress) { item in row(item).relayCard(active: true) }
                }
                if !values.recent.isEmpty {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        sectionTitle("최근 알림", count: values.recent.count)
                        Spacer(minLength: 0)
                        if collection.isClearingNotifications
                            || (collection.refreshingNotifications && !collection.notificationsAreStale)
                        {
                            ProgressView().controlSize(.small).accessibilityLabel(L10n.render("알림 업데이트 중"))
                        }
                        if values.groups.contains(where: { $0.clearableCount > 0 }) {
                            Button(L10n.render("표시된 알림 지우기")) {
                                clearTargets = NotificationClearTargets(
                                    values, device: collection.notificationDeviceID,
                                    mode: mode, expanded: expandedApps, answering: answering)
                            }
                            .buttonStyle(RelayActionButtonStyle()).fixedSize()
                            .help(L10n.render("폰에서도 지워요"))
                            .disabled(
                                !phoneActionsAllowed || collection.isClearingNotifications
                                    || !values.groups.contains { group in
                                        canClear(
                                            mode == .chronological || expandedApps.contains(group.id)
                                                ? group.items
                                                : group.shown(expanded: false, answering: answering))
                                    })
                        }
                    }
                    .padding(.top, values.inProgress.isEmpty ? 0 : RelayMetrics.Spacing.m)
                }
                if mode == .grouped {
                    ForEach(values.groups) { group in
                        appStack(group).task(id: replyTarget) {
                            guard let id = replyTarget, group.items.contains(where: { $0.id == id }) else { return }
                            proxy.scrollTo(id, anchor: .center)
                            replyTarget = nil
                        }
                    }
                } else {
                    ForEach(values.recent) { item in row(item).relayCard() }
                }
                if !archived.isEmpty {
                    archivedHeader(archived)
                        .padding(.top, values.isEmpty ? 0 : RelayMetrics.Spacing.m)
                    ForEach(archived) { item in
                        ArchivedNotificationRow(
                            row: item, deleting: deletingArchived.contains(item.id),
                            deleteFailed: archiveDeleteFailed.contains(item.id), away: !service.isConnected,
                            delete: { deleteArchived([item.id]) })
                    }
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxl)
            .padding(.top, RelayMetrics.Spacing.l).padding(.bottom, RelayMetrics.Spacing.xxl + passingRoom)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .onHover { pointerInside = $0 }
        .onDisappear { pointerInside = false }
    }

    private func sectionTitle(_ title: LocalizedContent, count: Int) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(L10n.render(title)).font(.headline)
            Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func archivedHeader(_ archived: [ArchivedNotificationPresentation]) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            sectionTitle("폰에서 옮겨 온 알림", count: archived.count)
            Spacer(minLength: 0)
            Menu {
                ForEach([7, 30], id: \.self) { days in
                    let old = archived.filter { $0.postedAt < dateReference.addingTimeInterval(-86_400 * Double(days)) }
                    Button(L10n.render("\(days)일 지난 알림 \(old.count)개")) { askToClear(old) }.disabled(old.isEmpty)
                }
                Divider()
                ForEach(
                    Dictionary(grouping: archived, by: \.packageName).values
                        .sorted { $0[0].appName.localizedStandardCompare($1[0].appName) == .orderedAscending },
                    id: \.[0].packageName
                ) { rows in
                    Button("\(rows[0].appName) (\(rows.count))") { askToClear(rows) }
                }
            } label: {
                WorkspaceMenuLabel(title: L10n.render("지우기"))
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayActionButtonStyle()).fixedSize()
            .disabled(!service.isConnected || !deletingArchived.isEmpty)
        }
    }

    private func askToClear(_ rows: [ArchivedNotificationPresentation]) {
        archivedToClear = rows.map(\.id)
        confirmingArchiveClear = true
    }

    private func deleteArchived(_ ids: [String]) {
        let ids = Set(ids).subtracting(deletingArchived)
        let rows = collection.archivedNotificationRows.filter { ids.contains($0.id) }
        guard let retention = root.notificationPolicy.retentionController, !rows.isEmpty else { return }
        deletingArchived.formUnion(ids)
        archiveDeleteFailed.subtract(ids)
        Task {
            do { try await retention.delete(rows) } catch { archiveDeleteFailed.formUnion(ids) }
            deletingArchived.subtract(ids)
        }
    }

    private func appStack(_ group: NotificationAppGroup) -> some View {
        let expanded = expandedApps.contains(group.id)
        let stacked = group.stacked
        let disclosureWidth: CGFloat = 10
        let labelInset = disclosureWidth + RelayMetrics.Size.iconLarge + 2 * RelayMetrics.Spacing.m
        return LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            if stacked { stackHeader(group, expanded: expanded, disclosureWidth: disclosureWidth) }
            ForEach(group.shown(expanded: expanded, answering: answering)) { item in
                if stacked { Divider().padding(.leading, labelInset) }
                row(item, grouped: stacked).padding(.leading, stacked ? labelInset : 0)
            }
        }
        .padding(stacked ? RelayMetrics.Spacing.l : 0).relayCard()
    }

    private func canClear(_ items: [AndroidNotificationSnapshot]) -> Bool {
        items.contains {
            !NotificationListSnapshot.isRetainedStatus($0) && !collection.pendingNotificationActions.contains($0.id)
        }
    }

    private func stackHeader(_ group: NotificationAppGroup, expanded: Bool, disclosureWidth: CGFloat) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Button {
                if expanded { expandedApps.remove(group.id) } else { expandedApps.insert(group.id) }
            } label: {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    RelayDisclosureChevron(open: expanded).frame(width: disclosureWidth)
                    if let representative = group.items.first {
                        NotificationAppIcon(
                            item: representative, collection: collection, edge: RelayMetrics.Size.iconLarge)
                    }
                    Text(group.appName).font(.body.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                    Text(L10n.render("\(group.items.count)개")).font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.largeRow, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onKeyPress(.rightArrow) {
                expandedApps.insert(group.id)
                return .handled
            }
            .onKeyPress(.leftArrow) {
                expandedApps.remove(group.id)
                return .handled
            }
            .accessibilityAction(named: Text(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))) {
                if expanded { expandedApps.remove(group.id) } else { expandedApps.insert(group.id) }
            }
            .help(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))
            .accessibilityLabel(L10n.render("\(group.appName) 알림 \(group.items.count)개"))
            .accessibilityValue(L10n.render(expanded ? "펼침" : "접힘"))
            if group.items.first?.isSeparateProfileSource != true {
                Menu {
                    NotificationDeliveryContextMenu(
                        collection: collection, packageName: group.packageName, appName: group.appName)
                } label: {
                    Color.clear.frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                .overlay {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .background(RelayStatusColor.actionFill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                .overlay {
                    RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(Color.primary.opacity(0.2))
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .help(L10n.render("이 앱 알림"))
                .accessibilityLabel(L10n.render("이 앱 알림"))
            }
            if group.clearableCount > 0 {
                Button(L10n.render("모두 지우기")) {
                    guard let device = collection.notificationDeviceID else { return }
                    Task { await collection.clearDisplayedNotifications(group.items, target: device) }
                }
                .buttonStyle(RelayActionButtonStyle())
                .disabled(collection.isClearingNotifications || !phoneActionsAllowed || !canClear(group.items))
                .help(L10n.render("폰에서도 지워요"))
                .accessibilityLabel(L10n.render("이 앱 알림을 폰에서도 지우기"))
            }
        }
    }

    private func row(_ item: AndroidNotificationSnapshot, grouped: Bool = false) -> some View {
        NotificationItemRow(
            item: item, collection: collection, onOpen: { root.openNotificationTarget(item) },
            onOpenOnPhone: item.openAction != nil || service.allows(.screen)
                ? { root.openNotificationOnPhone(item) } : nil,
            onDisableIntegration: { turnOff(item) },
            referenceDate: dateReference, grouped: grouped,
            phoneActionsAllowed: phoneActionsAllowed, receiptsAvailable: receiptsAvailable,
            opensOnMac: NotificationRoute.resolve(item, threads: root.phone.threads).opensOnMac,
            onAutoDismiss: { autoDismissRule = $0 })
    }
}
