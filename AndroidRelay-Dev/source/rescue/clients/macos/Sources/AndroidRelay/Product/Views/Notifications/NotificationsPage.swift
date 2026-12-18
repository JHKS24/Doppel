import AndroidRelayCore
import SwiftUI

struct NotificationsPage: View {
    let root: ProductRoot
    private let collection: ProductCollections
    @StateObject private var observation: NotificationPageObservation
    @ObservedObject private var service: ProductService
    @ObservedObject private var notificationCenter: RelayUserNotifications
    @State private var search = ""
    @State private var mode: NotificationListMode
    @State private var expandedApps = Set<String>()
    @State private var confirmingClear = false
    @State private var clearTargets: [AndroidNotificationSnapshot] = []
    @State private var clearHiddenCount = 0
    @State private var visible = false
    @State private var deletingArchived = Set<String>()
    @State private var archiveDeleteFailed: String?
    @State private var dateReference = Date()
    @Environment(\.scenePhase) private var scenePhase

    init(root: ProductRoot, mode: NotificationListMode = .grouped) {
        _mode = State(initialValue: mode)
        self.root = root
        collection = root.collections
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
    private var receiptsAvailable: Bool { service.status?.actionReceiptsAvailable == true }

    var body: some View {
        let _ = observation.state
        let archived = archivedRows
        let empty = collection.notificationContentIsEmpty(search: search)
        let live = service.isConnected && service.allows(.notifications)
        let displayed = live ? snapshot : NotificationListSnapshot([])
        VStack(spacing: 0) {
            if let message = collection.notificationStatusMessage {
                Text(message).font(.callout).foregroundStyle(RelayStatusColor.supporting)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, RelayMetrics.Spacing.xxl)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            NotificationHealthNotice(
                collection: collection, hasRows: !snapshot.isEmpty, center: notificationCenter,
                codes: root.sensitiveCodes, authority: service.preferences.isAuthority,
                liveRows: live ? collection.notifications : [])
            NotificationListNotices(
                collection: collection, notifications: notificationCenter, hasRows: !snapshot.isEmpty)
            if !empty, service.notificationUpdatesPaused {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Label(L10n.render("이동통신망에서 알림 업데이트 멈춤"), systemImage: "pause.circle")
                    Text(L10n.render("Wi-Fi에 연결되면 다시 받아요. 폰 앱의 연결 탭에서 바꿀 수 있어요.")).font(.caption)
                }
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
            }
            if phoneActionsAllowed, collection.notificationRefreshFailed {
                HStack {
                    Text(L10n.render("알림을 새로고침하지 못했어요.")).foregroundStyle(.secondary)
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    Button(L10n.render("다시 시도")) { Task { await collection.refreshNotifications() } }
                        .disabled(collection.refreshingNotifications)
                }
                .font(.callout).padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
            }
            NotificationSavedReplies(
                collection: collection, actionsAllowed: phoneActionsAllowed,
                receiptsAvailable: receiptsAvailable, locked: notificationCenter.phoneActionLockState == .locked)
            if !service.isConnected {
                ContentUnavailableView {
                    Label(L10n.render("폰을 연결해 주세요"), systemImage: "iphone.slash")
                } actions: {
                    PhoneConnectButton(service: service, pairings: root.pairings)
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxHeight: archived.isEmpty ? .infinity : nil)
            } else if !service.allows(.notifications) {
                ContentUnavailableView {
                    Label(L10n.render("알림을 사용할 수 없어요"), systemImage: "bell.slash")
                } description: {
                    if let reason = service.featureOffReason(.notifications) { Text(reason.detail) }
                } actions: {
                    FeatureOffActions(service: service, feature: .notifications)
                }
                .frame(maxHeight: archived.isEmpty ? .infinity : nil)
            } else if empty, service.notificationUpdatesPaused {
                ContentUnavailableView(
                    L10n.render("이동통신망에서 알림 업데이트 멈춤"), systemImage: "pause.circle",
                    description: Text(L10n.render("Wi-Fi에 연결되면 다시 받아요. 폰 앱의 연결 탭에서 바꿀 수 있어요."))
                )
                .frame(maxHeight: .infinity)
            } else if empty, collection.refreshingNotifications {
                ProgressView(L10n.render("알림 업데이트 중")).frame(maxHeight: .infinity)
            } else if empty, collection.notificationRefreshFailed {
                ContentUnavailableView(L10n.render("알림을 새로고침하지 못했어요."), systemImage: "bell.badge")
                    .frame(maxHeight: .infinity)
            } else if empty {
                ContentUnavailableView(
                    search.isEmpty ? L10n.render("새 알림이 없어요") : L10n.render("검색 결과가 없어요"),
                    systemImage: search.isEmpty ? "bell" : "magnifyingglass"
                )
                .frame(maxHeight: .infinity)
            }
            if live ? !empty : !archived.isEmpty {
                notificationList(displayed, archived: archived)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    Text(L10n.render("알림")).font(.headline).foregroundStyle(.primary)
                    RelayViewChoice(
                        title: L10n.render("알림 보기"), choices: NotificationListMode.allCases, selection: $mode
                    ) {
                        $0 == .grouped ? L10n.render("앱별") : L10n.render("시간순")
                    }
                }.padding(.leading, RelayMetrics.Spacing.xxl)
            }.productToolbarBackground()
        }
        .toolbarSearch(text: $search, prompt: L10n.render("알림 검색"))
        .modifier(
            WorkspaceActions(minimumWidth: 884) {
                Button {
                    DoppActivityWindow.shared.open(root)
                } label: {
                    Label(L10n.render("Dopp 알림"), systemImage: "tray.full").labelStyle(.titleAndIcon)
                }
                ProductNotificationDeliveryMenu(collection: collection).labelStyle(.titleAndIcon)
                    .buttonStyle(RelayActionButtonStyle())
                Picker(
                    L10n.render("알림 미리보기"),
                    selection: Binding(
                        get: { observation.state.previewPolicy },
                        set: { collection.setDefaultPreviewPolicy($0) }
                    )
                ) {
                    ForEach(NotificationPreviewChoice.all, id: \.self) { policy in
                        Text(NotificationPreviewChoice.title(policy)).tag(policy)
                    }
                }.labelsHidden().pickerStyle(.menu).fixedSize()
                    .disabled(!root.preferences.isAuthority).help(NotificationPreviewChoice.help)
            }
        )
        .confirmationDialog(L10n.render("표시된 알림을 지울까요?"), isPresented: $confirmingClear, titleVisibility: .visible) {
            Button(L10n.render("폰에서도 지우기"), role: .destructive) {
                let targets = clearTargets
                Task { await collection.clearDisplayedNotifications(targets) }
            }.disabled(!phoneActionsAllowed)
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(
                L10n.render("표시된 알림 중 \(clearTargets.count)개를 폰에서도 지워요. 내용이 바뀌었거나 일괄 삭제할 수 없는 알림은 남아요.")
                    + (clearHiddenCount > 0 ? " " + L10n.render("접혀 있는 알림 \(clearHiddenCount)개는 지우지 않아요.") : ""))
        }
        .onAppear {
            visible = true
            dateReference = Date()
            if scenePhase == .active { collection.markNotificationsViewed() }
        }
        .onChange(of: service.identityEpoch) { _, _ in Task { await collection.loadPendingReplies() } }
        .onDisappear { visible = false }
        .onChange(of: observation.state.revision) { _, _ in
            expandedApps.formIntersection(collection.notificationSnapshot().groups.map(\.id))
            if visible, scenePhase == .active { collection.markNotificationsViewed() }
        }
        .onChange(of: scenePhase) { _, phase in
            if visible, phase == .active {
                dateReference = Date()
                collection.markNotificationsViewed()
                Task { await collection.loadPendingReplies() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in dateReference = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in dateReference = Date()
        }
        .task {
            await collection.loadPendingReplies()
            await collection.refreshNotifications()
        }
        .environmentObject(root.preferences)
    }

    private func notificationList(_ values: NotificationListSnapshot, archived: [ArchivedNotificationPresentation])
        -> some View
    {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                if !values.inProgress.isEmpty {
                    sectionTitle("진행 중", count: values.inProgress.count)
                    ForEach(values.inProgress) { item in row(item).notificationCard(active: true) }
                }
                if !values.recent.isEmpty {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        sectionTitle("최근 알림", count: values.recent.count)
                        Spacer(minLength: 0)
                        if collection.isClearingNotifications || collection.refreshingNotifications {
                            ProgressView().controlSize(.small).accessibilityLabel(L10n.render("알림 업데이트 중"))
                        }
                        if values.groups.contains(where: { $0.clearableCount > 0 }) {
                            Button(L10n.render("표시된 알림 지우기")) {
                                clearTargets = NotificationClearTargets.visible(
                                    values, mode: mode, expanded: expandedApps)
                                clearHiddenCount = NotificationClearTargets.hiddenCount(
                                    values, mode: mode, expanded: expandedApps)
                                confirmingClear = !clearTargets.isEmpty
                            }
                            .buttonStyle(RelayActionButtonStyle()).fixedSize()
                            .disabled(
                                !phoneActionsAllowed || collection.isClearingNotifications
                                    || !values.groups.contains { group in
                                        if mode == .chronological || expandedApps.contains(group.id) {
                                            return group.clearableCount > 0
                                        }
                                        return group.items.first.map { !NotificationListSnapshot.isRetainedStatus($0) }
                                            ?? false
                                    })
                        }
                    }
                    .padding(.top, values.inProgress.isEmpty ? 0 : RelayMetrics.Spacing.m)
                }
                if mode == .grouped {
                    ForEach(values.groups) { group in
                        if group.items.count == 1, let item = group.items.first {
                            row(item).notificationCard()
                        } else {
                            appStack(group)
                        }
                    }
                } else {
                    ForEach(values.recent) { item in row(item).notificationCard() }
                }
                if !archived.isEmpty {
                    sectionTitle("폰에서 옮겨 온 알림", count: archived.count)
                        .padding(.top, values.isEmpty ? 0 : RelayMetrics.Spacing.m)
                    if let retention = root.notificationPolicy.retentionController {
                        ArchivedNotificationLimitNote(retention: retention)
                    }
                    ForEach(archived) { item in
                        ArchivedNotificationRow(
                            row: item, deleting: deletingArchived.contains(item.id),
                            deleteFailed: archiveDeleteFailed == item.id,
                            delete: service.isConnected ? { deleteArchived(item.id) } : nil)
                    }
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxl)
            .padding(.top, RelayMetrics.Spacing.xs).padding(.bottom, RelayMetrics.Spacing.xxl)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private func sectionTitle(_ title: LocalizedContent, count: Int) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(L10n.render(title)).font(.headline)
            Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func deleteArchived(_ id: String) {
        guard let retention = root.notificationPolicy.retentionController, !deletingArchived.contains(id),
            let row = collection.archivedNotificationRows.first(where: { $0.id == id })
        else { return }
        deletingArchived.insert(id)
        archiveDeleteFailed = nil
        Task {
            do { try await retention.delete(row) } catch { archiveDeleteFailed = id }
            deletingArchived.remove(id)
        }
    }

    private func appStack(_ group: NotificationAppGroup) -> some View {
        let expanded = expandedApps.contains(group.id)
        let shown = expanded ? group.items[...] : group.items.prefix(1)
        let disclosureWidth: CGFloat = 10
        let labelInset = disclosureWidth + RelayMetrics.Size.iconLarge + 2 * RelayMetrics.Spacing.m
        return LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Button {
                    if expanded { expandedApps.remove(group.id) } else { expandedApps.insert(group.id) }
                } label: {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Image(systemName: expanded ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                            .font(.caption2).frame(width: disclosureWidth)
                        if let representative = group.items.first {
                            NotificationAppIcon(
                                item: representative, collection: collection, edge: RelayMetrics.Size.iconLarge)
                        }
                        Text(group.appName).font(.body.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                        Text(L10n.render("\(group.items.count)개")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize()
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
                    .background(
                        RelayStatusColor.actionFill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(
                            Color.primary.opacity(0.2)
                        ).allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .help(L10n.render("이 앱 알림"))
                    .accessibilityLabel(L10n.render("이 앱 알림"))
                }
                if group.clearableCount > 0 {
                    Button(L10n.render("모두 지우기")) {
                        Task {
                            await collection.dismissNotifications(
                                for: group.packageName, ids: Set(group.items.map(\.id)))
                        }
                    }
                    .buttonStyle(RelayActionButtonStyle())
                    .disabled(collection.isClearingNotifications || !phoneActionsAllowed)
                    .help(L10n.render("이 앱 알림을 폰에서도 지우기"))
                    .accessibilityLabel(L10n.render("이 앱 알림을 폰에서도 지우기"))
                }
            }
            ForEach(shown) { item in
                Divider().padding(.leading, labelInset)
                row(item, grouped: true).padding(.leading, labelInset)
            }
        }
        .padding(RelayMetrics.Spacing.l).notificationCard()
    }

    private func row(_ item: AndroidNotificationSnapshot, grouped: Bool = false) -> some View {
        NotificationItemRow(
            item: item, collection: collection, onOpen: { root.openNotificationTarget(item) },
            onOpenOnPhone: { root.openNotificationOnPhone(item) },
            onDisableIntegration: {
                Task { await root.uiControls.notifications.disableIntegration(for: item.packageName) }
            },
            referenceDate: dateReference, grouped: grouped,
            phoneActionsAllowed: phoneActionsAllowed, receiptsAvailable: receiptsAvailable)
    }
}

extension View {
    fileprivate func notificationCard(active: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: RelayMetrics.Radius.large)
        return background(active ? Color.accentColor.opacity(0.09) : Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(active ? Color.accentColor.opacity(0.25) : Color(nsColor: .separatorColor)) }
    }
}
