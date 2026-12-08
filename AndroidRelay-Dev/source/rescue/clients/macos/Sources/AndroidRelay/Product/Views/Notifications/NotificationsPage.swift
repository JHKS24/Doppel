import AndroidRelayCore
import SwiftUI

struct NotificationsPage: View {
  let root: ProductRoot
  private let collection: ProductCollections
  @StateObject private var observation: NotificationPageObservation
  @ObservedObject private var service: ProductService
  @ObservedObject private var notificationCenter = RelayUserNotifications.shared
  @State private var search = ""
  @State private var mode = NotificationListMode.grouped
  @State private var expandedApps = Set<String>()
  @State private var ongoingExpanded = false
  @State private var confirmingClear = false
  @State private var clearTargets: [AndroidNotificationSnapshot] = []
  @State private var clearHiddenCount = 0
  @State private var visible = false
  @State private var deletingArchived = Set<String>()
  @State private var archiveDeleteFailed: String?
  @State private var dateReference = Date()
  @Environment(\.scenePhase) private var scenePhase

  init(root: ProductRoot) {
    self.root = root
    collection = root.collections
    _observation = StateObject(wrappedValue: NotificationPageObservation(root.collections))
    service = root.service
  }

  private var snapshot: NotificationListSnapshot {
    collection.notificationSnapshot(search: search)
  }

  private var archivedRows: [ArchivedNotificationPresentation] {
    collection.archivedNotifications(search: search).compactMap { try? ArchivedNotificationPresentation($0, collection: collection) }
  }

  private var phoneActionsAllowed: Bool {
    NotificationPhoneActions.allowed(notificationsAllowed: service.allows(.notifications),
      lock: notificationCenter.phoneActionLockState)
  }
  private var receiptsAvailable: Bool { service.status?.actionReceiptsAvailable == true }

  private var countLine: String {
    let total = L10n.render("알림 \(collection.dismissibleNotificationCount + collection.retainedNotificationCount)개")
    guard collection.retainedNotificationCount > 0 else { return total }
    return total + L10n.render(", 진행 중 \(collection.retainedNotificationCount)개")
  }

  var body: some View {
    let _ = observation.state
    let archived = archivedRows
    let empty = collection.notificationContentIsEmpty(search: search)
    let live = service.isConnected && service.allows(.notifications)
    VStack(spacing: 0) {
      HStack {
        Text(countLine)
          .font(.callout).foregroundStyle(.secondary)
        Spacer()
        if collection.isClearingNotifications || collection.refreshingNotifications {
          ProgressView().controlSize(.small).accessibilityLabel(L10n.render("알림 업데이트 중"))
        }
      }
      .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.l)
      NotificationHealthNotice(collection: collection, hasRows: !snapshot.isEmpty)
      NotificationListNotices(collection: collection, notifications: .shared, hasRows: !snapshot.isEmpty)
      if let summary = NotificationClearSummary.text(collection.notificationClearResults) {
        Text(summary).font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
      }
      if let message = collection.notificationStatusMessage {
        Text(message).font(.callout).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
          .accessibilityAddTraits(.updatesFrequently)
      }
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
      NotificationSavedReplies(collection: collection, actionsAllowed: phoneActionsAllowed,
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
        ContentUnavailableView(L10n.render("이동통신망에서 알림 업데이트 멈춤"), systemImage: "pause.circle",
          description: Text(L10n.render("Wi-Fi에 연결되면 다시 받아요. 폰 앱의 연결 탭에서 바꿀 수 있어요.")))
          .frame(maxHeight: .infinity)
      } else if empty, collection.refreshingNotifications {
        ProgressView(L10n.render("알림 업데이트 중")).frame(maxHeight: .infinity)
      } else if empty, collection.notificationRefreshFailed {
        ContentUnavailableView(L10n.render("알림을 새로고침하지 못했어요."), systemImage: "bell.badge")
          .frame(maxHeight: .infinity)
      } else if empty {
        ContentUnavailableView(search.isEmpty ? L10n.render("새 알림이 없어요") : L10n.render("검색 결과가 없어요"),
          systemImage: search.isEmpty ? "bell" : "magnifyingglass")
          .frame(maxHeight: .infinity)
      }
      if live ? !empty : !archived.isEmpty {
        notificationList(live ? snapshot : NotificationListSnapshot([]), archived: archived)
      }
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .searchable(text: $search, placement: .toolbar, prompt: L10n.render("알림 검색"))
    .toolbar {
      ToolbarItemGroup {
        Picker(L10n.render("알림 보기"), selection: $mode) {
          Text(L10n.render("묶기")).tag(NotificationListMode.grouped)
          Text(L10n.render("시간순")).tag(NotificationListMode.chronological)
        }
        .pickerStyle(.segmented).fixedSize()
        ProductNotificationDeliveryMenu(collection: collection).labelStyle(.titleAndIcon)
        Button(L10n.render("표시된 알림 지우기")) {
          let current = snapshot
          clearTargets = NotificationClearTargets.visible(current, mode: mode, expanded: expandedApps)
          clearHiddenCount = NotificationClearTargets.hiddenCount(current, mode: mode, expanded: expandedApps)
          confirmingClear = !clearTargets.isEmpty
        }
          .disabled(!phoneActionsAllowed || collection.isClearingNotifications
            || collection.dismissibleNotificationCount == 0)
      }
    }
    .confirmationDialog(L10n.render("표시된 알림을 지울까요?"), isPresented: $confirmingClear, titleVisibility: .visible) {
      Button(L10n.render("폰에서도 지우기"), role: .destructive) {
        let targets = clearTargets
        Task { await collection.clearDisplayedNotifications(targets) }
      }.disabled(!phoneActionsAllowed)
      Button(L10n.render("취소"), role: .cancel) {}
    } message: {
      Text(L10n.render("지금 보이는 알림 \(clearTargets.count)개를 폰에서도 지워요. 그사이 새 내용이 온 알림과 진행 중, 미디어 알림은 남아요.")
        + (clearHiddenCount > 0 ? " " + L10n.render("접혀 있는 알림 \(clearHiddenCount)개는 지우지 않아요.") : ""))
    }
    .onAppear {
      visible = true; dateReference = Date()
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
        dateReference = Date(); collection.markNotificationsViewed()
        Task { await collection.loadPendingReplies() }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in dateReference = Date() }
    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in dateReference = Date() }
    .task {
      await collection.loadPendingReplies()
      await collection.refreshNotifications()
    }
    .environmentObject(root.preferences)
  }

  private func notificationList(_ values: NotificationListSnapshot, archived: [ArchivedNotificationPresentation]) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
        ForEach(values.ongoingWithActions) { item in row(item).padding(RelayMetrics.Spacing.l).notificationCard() }
        if !values.ongoingFolded.isEmpty {
          VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup(isExpanded: $ongoingExpanded) {
              LazyVStack(spacing: 0) {
                ForEach(values.ongoingFolded) { item in
                  Divider().padding(.vertical, RelayMetrics.Spacing.m)
                  row(item)
                }
              }
            } label: {
              Label(L10n.render("진행 중 \(values.ongoingFolded.count)개"), systemImage: "ellipsis.circle")
                .font(.body.weight(.medium))
            }
            .tint(.secondary)
          }
          .padding(RelayMetrics.Spacing.l).notificationCard()
        }
        if mode == .grouped {
          ForEach(values.groups) { group in appStack(group) }
        } else {
          ForEach(values.chronological) { item in row(item).padding(RelayMetrics.Spacing.l).notificationCard() }
        }
        if !archived.isEmpty {
          Text(L10n.render("폰에서 옮겨 온 알림")).font(.callout).foregroundStyle(.secondary)
            .padding(.top, values.isEmpty ? 0 : RelayMetrics.Spacing.m)
          if let retention = root.notificationPolicy.retentionController { ArchivedNotificationLimitNote(retention: retention) }
          ForEach(archived) { item in
            ArchivedNotificationRow(row: item, deleting: deletingArchived.contains(item.id),
              deleteFailed: archiveDeleteFailed == item.id,
              delete: service.isConnected ? { deleteArchived(item.id) } : nil)
          }
        }
      }
      .padding(RelayMetrics.Spacing.xxl).frame(maxWidth: RelayMetrics.Size.notificationContentMax)
      .frame(maxWidth: .infinity, alignment: .top)
    }
  }

  private func deleteArchived(_ id: String) {
    guard let retention = root.notificationPolicy.retentionController, !deletingArchived.contains(id),
      let row = collection.archivedNotificationRows.first(where: { $0.id == id }) else { return }
    deletingArchived.insert(id); archiveDeleteFailed = nil
    Task {
      do { try await retention.delete(row) } catch { archiveDeleteFailed = id }
      deletingArchived.remove(id)
    }
  }

  private func appStack(_ group: NotificationAppGroup) -> some View {
    let expanded = expandedApps.contains(group.id)
    return LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
      HStack(spacing: RelayMetrics.Spacing.m) {
        Button {
          if expanded { expandedApps.remove(group.id) } else { expandedApps.insert(group.id) }
        } label: {
          HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption)
            if let representative = group.items.first {
              NotificationAppIcon(item: representative, collection: collection, edge: RelayMetrics.Size.iconLarge)
            }
            Text(group.appName).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(L10n.render("\(group.items.count)개")).font(.caption).foregroundStyle(.secondary)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onKeyPress(.rightArrow) { expandedApps.insert(group.id); return .handled }
        .onKeyPress(.leftArrow) { expandedApps.remove(group.id); return .handled }
        .accessibilityAction(named: Text(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))) {
          if expanded { expandedApps.remove(group.id) } else { expandedApps.insert(group.id) }
        }
        .help(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))
        .accessibilityLabel(L10n.render("\(group.appName) 알림 \(group.items.count)개"))
        .accessibilityValue(L10n.render(expanded ? "펼침" : "접힘"))
        Spacer(minLength: RelayMetrics.Spacing.m)
        Menu {
          if group.items.first?.isSeparateProfileSource != true {
            NotificationDeliveryContextMenu(collection: collection, packageName: group.packageName, appName: group.appName)
          }
          Button(L10n.render("이 앱 알림을 폰에서도 지우기"), role: .destructive) {
            Task { await collection.dismissNotifications(for: group.packageName, ids: Set(group.items.map(\.id))) }
          }.disabled(group.clearableCount == 0 || collection.isClearingNotifications || !phoneActionsAllowed)
        } label: { Image(systemName: "ellipsis") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L10n.render("이 앱 알림"))
        .accessibilityLabel(L10n.render("이 앱 알림"))
        Button {
          Task { await collection.dismissNotifications(for: group.packageName, ids: Set(group.items.map(\.id))) }
        } label: { Image(systemName: "xmark") }
        .buttonStyle(.borderless)
        .disabled(group.clearableCount == 0 || collection.isClearingNotifications || !phoneActionsAllowed)
        .help(L10n.render("이 앱 알림을 폰에서도 지우기"))
        .accessibilityLabel(L10n.render("이 앱 알림을 폰에서도 지우기"))
      }
      ForEach(expanded ? group.items : Array(group.items.prefix(1))) { item in
        Divider()
        row(item)
      }
      if !expanded, group.items.count > 1 {
        Button(L10n.render("\(group.items.count - 1)개 더 보기")) { expandedApps.insert(group.id) }
          .buttonStyle(.link).font(.caption)
      }
    }
    .padding(RelayMetrics.Spacing.l).notificationCard()
  }

  private func row(_ item: AndroidNotificationSnapshot) -> some View {
    NotificationItemRow(item: item, collection: collection, onOpen: { root.openNotificationTarget(item) },
      onOpenOnPhone: { root.openNotificationOnPhone(item) },
      onDisableIntegration: { Task { await root.uiControls.notifications.disableIntegration(for: item.packageName) } },
      referenceDate: dateReference,
      phoneActionsAllowed: phoneActionsAllowed, receiptsAvailable: receiptsAvailable)
  }
}

private extension View {
  func notificationCard() -> some View {
    background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.large))
      .overlay { RoundedRectangle(cornerRadius: RelayMetrics.Radius.large).strokeBorder(Color(nsColor: .separatorColor)) }
  }
}
