import AndroidRelayCore
import AppKit
import SwiftUI

struct V4ParentView: View {
  @ObservedObject private var root: ProductRoot
  private let service: ProductService
  @ObservedObject private var preferences: ProductPreferences
  @ObservedObject private var mobile: MobileDataController
  @ObservedObject private var pairings: PairedDeviceStore
  @ObservedObject private var phone: ProductPhoneModel
  @ObservedObject private var collections: ProductCollections
  @ObservedObject private var navigation = ShellNavigation.shared
  @ObservedObject private var links: ExternalPhoneLinks
  @AppStorage("ui.v4.phonePanel") private var showsPhonePanel = true
  @State private var callsTab = "recent"

  init(root: ProductRoot) {
    self.root = root; service = root.service; preferences = root.preferences
    mobile = root.mobileData; pairings = root.pairings; phone = root.phone; collections = root.collections
    links = root.externalPhoneLinks
  }

  private var visibility: Binding<NavigationSplitViewVisibility> {
    Binding(get: { navigation.sidebarVisible ? .all : .detailOnly },
      set: { navigation.sidebarVisible = $0 != .detailOnly })
  }

  var body: some View {
    NavigationSplitView(columnVisibility: visibility) {
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
        V4DeviceCardView(root: root).padding([.horizontal, .top], RelayMetrics.Spacing.m)
        V4OtherDevicesView(root: root)
        List(selection: $navigation.selection) {
          ForEach(V4Sidebar.groups) { group in
            if let title = group.title {
              Section(title) { ForEach(group.sections) { sectionRow($0) } }
            } else {
              Section { ForEach(group.sections) { sectionRow($0) } }
            }
          }
        }
        .listStyle(.sidebar)
        Divider()
        Button { SettingsNavigator.open(.connection) } label: {
          HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: "gearshape").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(L10n.render("설정"))
            Spacer(minLength: 0)
          }
          .padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.render("설정") + " (⌘,)")
        .accessibilityLabel(L10n.render("설정"))
      }
      .relaySidebarColumn(.main)
      .background { NativeMaterial(material: .sidebar).ignoresSafeArea() }
    } detail: {
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          StartupNoticeBanner(startup: root.startup)
          ShellProblemBanner(root: root)
          if pairings.isLoading && !pairings.isLoaded {
            ProgressView(L10n.render("기기 불러오는 중")).frame(maxWidth: .infinity, maxHeight: .infinity)
          } else if pairings.isLoaded && pairings.problem == nil && pairings.value.devices.isEmpty {
            ShellOnboarding()
          } else {
            detail
          }
        }
        .frame(minWidth: RelayMetrics.Size.shellDetailMinimum, maxWidth: .infinity, maxHeight: .infinity)
        Rectangle().fill(V4PanelLook.edge).frame(width: 1).accessibilityHidden(true)
        if showsPhonePanel {
          V4PhonePanel(root: root)
        } else {
          V4PhonePanelStrip(root: root)
        }
      }
      .background(AppVisibilityReporter())
      .navigationTitle(V4Sidebar.title(navigation.selection))
      .toolbar {
        if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
        ToolbarItem(placement: .primaryAction) { phonePanelToggle }
      }
    }
    .toolbar {
      ShellToolbar(root: root)
      if navigation.selection == .photos || navigation.selection == .files {
        ToolbarItem { RecentRefreshButton(root: root, photos: navigation.selection == .photos) }
      }

    }
    .background(WindowChromeConfigurator(opaqueToolbar: true))
    .environmentObject(preferences)
    .productAppearance(preferences.policy.appearance, accent: preferences.policy.accentColor)
    .v4Tint(preferences)
    .sheet(isPresented: $navigation.setupPresented) {
      DeviceSetupView(setup: root.deviceSetup, connection: root.connection, mobile: root.mobileData, service: root.service, keychainRecovery: root.keychainRecovery,
        relayEnrollment: root.isPhone ? nil : root.relayEnrollment,
        previouslyConnected: navigation.setupPreviouslyConnected,
        openScreen: { Task { await service.refresh(force: true); root.showPhoneScreen() } })
    }
    .sheet(isPresented: $navigation.shortcutsPresented) { ShellKeyboardShortcuts(section: navigation.selection) }
    .background(SettingsNavigationRegistration())
    .onOpenURL { root.route($0) }
    .environment(\.externalPhoneLinks, links)
    .onChange(of: links.pendingMessage) { _, pending in
      if pending != nil, phone.composeNumber == nil { phone.beginMessage(to: phone.newMessageRecipient) }
    }
    .onReceive(root.$phoneSection) { section in
      if section == "최근 통화" { callsTab = "recent" }
      else if section == "연락처" { callsTab = "contacts" }
    }
    .onChange(of: callsTab) { _, tab in
      if navigation.selection == .calls { root.phoneSection = tab == "contacts" ? "연락처" : "최근 통화" }
    }
    .onChange(of: phone.composeNumber) { _, number in
      if number != nil { navigation.select(.messages) }
    }
    .onChange(of: preferences.policy.enabled) { _, _ in
      if !preferences.policy.permits(.screen) { root.mirror.stop(); root.appWindows.stopAll() }
    }
    .task(id: preferences.policy.transportSelection) {
      if preferences.policy.automaticTransport || preferences.policy.connectionMode == .mobileData {
        await mobile.refresh()
      }
      await service.refresh(force: true)
    }
  }

  private var phonePanelToggle: some View {
    Button { showsPhonePanel.toggle() } label: {
      Image(systemName: showsPhonePanel ? "sidebar.trailing" : "sidebar.right")
    }
    .help(V4PanelLook.toggleTitle(shown: showsPhonePanel))
    .accessibilityLabel(V4PanelLook.toggleTitle(shown: showsPhonePanel))
  }

  private func sectionRow(_ section: ShellSection) -> some View {
    HStack {
      MacSidebarRow(title: V4Sidebar.title(section), systemImage: section.systemImage,
        color: .accentColor)
      if let count = badgeText(section) {
        Text(count).font(.callout).monospacedDigit()
          .foregroundStyle(section == .calls ? RelayStatusColor.danger : Color.secondary)
      }
    }
    .tag(section)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(V4Sidebar.title(section))
    .accessibilityValue(section == .messages ? messagesBadge.accessibilityValue : section.badgeAccessibilityValue(badgeCount(section)))
    .help(V4Sidebar.title(section) + " (⌘" + section.shortcut + ")")
  }

  private var messagesBadge: MessageUnseenBadge {
    MessageUnseenBadge(count: phone.macUnseenThreadCount, complete: phone.macUnseenThreadCountComplete)
  }
  private func badgeText(_ section: ShellSection) -> String? {
    section == .messages ? messagesBadge.text : ShellSection.badge(badgeCount(section))
  }
  private func badgeCount(_ section: ShellSection) -> Int {
    switch section {
    case .notifications: collections.unseenNotificationCount
    case .messages: phone.macUnseenThreadCount
    case .calls: phone.missedCallCount
    default: 0
    }
  }

  @ViewBuilder private var detail: some View {
    switch navigation.selection {
    case .home: V4TodayView(root: root)
    case .notifications: NotificationsPage(root: root)
    case .messages: MessagesWorkspace(model: phone, service: service, pairings: root.pairings)
    case .calls:
      VStack(spacing: 0) {
        Picker(L10n.render("전화"), selection: $callsTab) {
          Text(L10n.render("최근 통화")).tag("recent")
          Text(L10n.render("연락처")).tag("contacts")
        }.pickerStyle(.segmented).frame(maxWidth: RelayMetrics.Size.inspectorMinWidth)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
        if callsTab == "contacts" { ContactsWorkspace(root: root) }
        else { CallsWorkspace(bluetooth: root.prepareBluetooth(), model: phone, service: service, showsSegments: false, root: root) }
      }
      .onAppear { phone.setCallsVisible(true) }.onDisappear { phone.setCallsVisible(false) }
    case .apps: AppsWorkspace(root: root)
    case .photos, .files: RecentFilesWorkspace(root: root, photos: navigation.selection == .photos)
      .id(navigation.selection == .photos ? "photos" : "files")
    case .clipboard: V4ClipboardWorkspace(root: root, service: service, mobile: mobile)
    }
  }
}

struct V4TodayView: View {
  let root: ProductRoot
  private let service: ProductService
  @StateObject private var observation: V4TodayObservation
  @StateObject private var recent: HomeRecentModel
  @ObservedObject private var content: RecentContentController
  @State private var clipboardFeedback = ""
  @State private var clipboardBusy = false

  init(root: ProductRoot) {
    self.root = root; service = root.service; content = root.recentContent
    _observation = StateObject(wrappedValue: V4TodayObservation(service: root.service))
    _recent = StateObject(wrappedValue: HomeRecentModel(collections: root.collections, phone: root.phone, history: root.clipboardHistory))
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxxl) {
        HStack(spacing: RelayMetrics.Spacing.l) {
          Text(V4Sidebar.title(.home)).font(.system(size: 15, weight: .semibold))
          Button { root.showQuickAccess() } label: {
            Label(L10n.render("이름이나 번호로 전화 또는 문자"), systemImage: "phone")
              .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, RelayMetrics.Spacing.m).frame(minHeight: RelayMetrics.Size.control)
              .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).stroke(.quaternary))
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain).disabled(root.quickAction == nil)
          .accessibilityLabel(L10n.render("전화와 문자 빠른 걸기"))
        }
        V4EnableAllHomeRow(root: root)
        if !service.isConnected {
          Text(L10n.render("연결이 멈춘 동안에는 마지막으로 받은 내용을 보여 줘요."))
            .font(.callout).foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxxl) {
          card(L10n.render("새 알림"), link: L10n.render("모두 보기"), section: .notifications) {
            if recent.notifications.isEmpty {
              if service.isConnected && !service.allows(.notifications) {
                featureOff(.notifications, fallback: L10n.render("알림을 사용할 수 없어요. 설정과 폰 권한을 확인해 주세요."))
              } else {
                stateLine(.notifications(recent.notificationsLoad), card: .notifications, phoneRefresh: false) {
                  await root.collections.refreshNotifications()
                }
              }
            }
            ForEach(Array(recent.notifications.prefix(3))) { item in
              Button { root.showMainSection(.notifications) } label: {
                MenuBarNotificationRow(item: item, collection: root.collections, showBodies: true, identityEpoch: service.identityEpoch)
              }.buttonStyle(.plain)
            }
          }
          card(L10n.render("최근 통화"), link: L10n.render("전화 열기"), section: .calls) {
            switch V4TodayCalls.state(connected: service.isConnected, allowed: service.allows(.calls), rowCount: recent.calls.count,
              load: recent.callsLoad, refreshing: recent.isRefreshing) {
            case .rows:
              ForEach(Array(recent.calls.prefix(3))) { call in
                HomeCallRow(call: call, canDial: recent.canDial) { dialFromHome(call) }
              }
              if recent.callsLoad == .failed { stateLine(.failed, card: .calls) { await root.phone.refreshCalls(force: true) } }
            case .notConnected: empty(L10n.render("연결되면 최근 통화를 보여 줘요"))
            case .featureOff: featureOff(.calls, fallback: L10n.render("통화 기록을 사용할 수 없어요. 설정과 폰 권한을 확인해 주세요."))
            case .state(let state): stateLine(state, card: .calls) { await root.phone.refreshCalls(force: true) }
            }
          }
          card(L10n.render("최근 사진"), link: L10n.render("사진 열기"), section: .photos) {
            let previews = V4TodayPhotos.previews(content.pages[.photos]?.items ?? [], images: content.thumbnailImages)
            if previews.isEmpty {
              Text(L10n.render("최근 찍은 사진과 영상을 Mac으로 가져와요. 끌어서 Finder에 놓으면 원본을 받아요."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
              HStack(spacing: RelayMetrics.Spacing.m) {
                ForEach(previews, id: \.id) { preview in
                  Button { root.showMainSection(.photos) } label: {
                    Image(nsImage: preview.image).resizable().scaledToFill()
                      .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                  }
                  .buttonStyle(.plain).accessibilityLabel(preview.name)
                }
              }
            }
          }
          card(L10n.render("클립보드"), link: L10n.render("기록 보기"), section: .clipboard, trailing: AnyView(
            Button { sendClipboard() } label: { Label(L10n.render("폰으로 보내기"), systemImage: "doc.on.clipboard") }
              .controlSize(.small)
              .disabled(clipboardBusy || !MirrorClipboardActions.canSend(root))
              .accessibilityLabel(L10n.render("Mac 클립보드를 폰으로 보내기"))
          )) {
            if let item = recent.clipboard {
              if item.kind == .image { Label(L10n.render("이미지"), systemImage: "photo").foregroundStyle(.secondary) }
              else { Text(item.previewText ?? "").lineLimit(2) }
            } else {
              stateLine(.clipboard(recent.clipboardLoad), card: .clipboard, phoneRefresh: false) {
                try? await root.clipboardHistory.reload()
              }
            }
            if !clipboardFeedback.isEmpty { Text(clipboardFeedback).font(.callout).foregroundStyle(.secondary) }
          }
        }
        .opacity(service.isConnected ? 1 : 0.75)
      }
      .padding(RelayMetrics.Spacing.xxl)
    }
    .task(id: "\(service.isConnected)/\(service.status?.deviceID ?? "")") {
      let refreshID = recent.beginRefresh()
      defer { recent.finishRefresh(refreshID) }
      guard service.isConnected else { return }
      await root.collections.refreshNotifications()
      guard !Task.isCancelled else { return }
      await root.phone.refreshCalls()
    }
  }

  private func card<Content: View>(_ title: String, link: String, section: ShellSection,
    trailing: AnyView? = nil, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
      HStack(spacing: RelayMetrics.Spacing.xs) {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        Button { root.showMainSection(section) } label: {
          Image(systemName: "chevron.right").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(link).accessibilityLabel(title + ", " + link)
        Spacer(minLength: RelayMetrics.Spacing.m)
        trailing
      }
      content()
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private func empty(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }

  @ViewBuilder private func featureOff(_ feature: ProductFeature, fallback: String) -> some View {
    Text(service.featureOffReason(feature)?.detail ?? fallback).font(.callout).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    FeatureOffActions(service: service, feature: feature)
  }

  @ViewBuilder private func stateLine(_ state: HomeRecentListState, card: HomeRecentListState.Card,
    phoneRefresh: Bool = true, retry: @escaping @MainActor () async -> Void) -> some View {
    if state == .loading {
      ProgressView(state.text(card)).controlSize(.small)
    } else {
      HStack(spacing: RelayMetrics.Spacing.m) {
        Text(state.text(card)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if state.offersRetry {
          Button(L10n.render("다시 시도")) {
            Task {
              guard phoneRefresh else { await retry(); return }
              let refreshID = recent.beginRefresh()
              defer { recent.finishRefresh(refreshID) }
              await retry()
            }
          }.buttonStyle(.link).disabled(phoneRefresh && recent.isRefreshing)
        }
      }
    }
  }

  private func dialFromHome(_ call: CallHistoryPayload) {
    let epoch = service.identityEpoch
    root.incomingCallPanel.rememberOutgoing(name: call.displayName, number: call.number)
    Task { @MainActor in
      await root.phone.dial(number: call.number)
      guard service.identityEpoch == epoch else { return }
      if root.phone.callCommandOutcome != .unknown, root.phone.callActionError != nil {
        root.incomingCallPanel.clearOutgoing()
      }
    }
  }

  private func sendClipboard() {
    clipboardBusy = true
    Task {
      defer { clipboardBusy = false }
      clipboardFeedback = (await root.sendCurrentClipboard()).message
    }
  }
}

struct V4PhonePanel: View {
  let root: ProductRoot
  @ObservedObject private var service: ProductService
  @ObservedObject private var controls: RelayControlSurfaceModel
  @ObservedObject private var utilities: PhoneUtilities
  @ObservedObject private var protection: ScreenProtectionController
  @ObservedObject private var prefs: ProductPreferences
  @ObservedObject private var connection: ConnectionController
  @State private var dndFeedback = ""
  @State private var directEnableFailed = false
  @State private var directEnableReason: PhoneADBUserEnable.Reason?
  @State private var directEnableRequest: UUID?

  init(root: ProductRoot) {
    self.root = root; service = root.service; controls = root.uiControls.controls; utilities = root.phoneUtilities
    protection = root.mirror.protection; prefs = root.preferences; connection = root.connection
  }

  private var coverControl: CoverControl {
    let need = PhoneControlNeed.screenProtection(connected: service.isConnected, featureOn: protection.enabled,
      adb: service.adbFeatureStates[.screenCover], mirrorOpen: protection.hasOwners,
      enableFailed: protection.userADBEnableFailure != nil || directEnableFailed,
      enableFailure: protection.userADBEnableFailureReason ?? directEnableReason,
      macScreenOn: prefs.policy.permits(.screen), canEnablePhone: service.canEnablePhoneFeaturesForSetup,
      ipv6Only: connection.unsupportedADBNetwork, phase: protection.phase, usable: cover.isEnabled,
      failure: protection.failureCode, accessibilityOpened: protection.openedPhoneAccessibility)
    return CoverControl(releases: cover.releases, enabled: cover.isEnabled,
      busy: protection.phase == .preparing || protection.phase == .restoring, need: need)
  }
  private var coverNeed: PhoneControlNeed? { coverControl.need }

  private func toggleCover() { cover.perform(on: protection) }

  private var needs: [PhoneControlNeed] {
    if !service.isConnected { return [.offline] }
    var result: [PhoneControlNeed] = []
    if let coverNeed { result.append(coverNeed.fix == .openScreen ? PhoneControlNeed(reason: coverNeed.reason, detail: coverNeed.detail, fix: nil) : coverNeed) }
    if let mirror = PhoneControlNeed.mirrorADB(service.mirrorADBEnableFailure, macFeatureOn: prefs.policy.permits(.screen),
      canEnablePhone: service.canEnablePhoneFeaturesForSetup), !result.contains(where: { $0.reason == mirror.reason }) {
      result.append(mirror)
    }
    let named: [(RelayControlCommand, String)] = [(.volumeMute, L10n.render("음소거")), (.phoneAudioForwarding, L10n.render("Mac 출력")),
      (.volumeUp, L10n.render("소리"))]
    for (command, name) in named {
      if let need = PhoneControlNeed.control(controls.state(of: command).availability, name: name), !result.contains(need) { result.append(need) }
    }
    return result
  }

  private func finishDirectEnable(_ request: UUID, device: String, reason: PhoneADBUserEnable.Reason?) {
    guard request == directEnableRequest, device == service.mainDeviceID else { return }
    directEnableFailed = true; directEnableReason = reason
  }
  private func clearDirectEnable() { directEnableRequest = nil; directEnableFailed = false; directEnableReason = nil }

  private func perform(_ fix: PhoneControlNeed.Fix) {
    switch fix {
    case .reconnect: ConnectionControlsRunner.perform(.resume, service: service)
    case .turnOnProtection: ScreenCoverSwitch.turnOn(root.mirror)
    case .enableFeature: prefs.set(.screen, enabled: true)
    case .enablePhoneFeature:
      guard let device = service.mainDeviceID else { return }
      Task {
        do { try await service.requestPhoneFeatureEnable(.screen, deviceID: device) }
        catch { dndFeedback = L10n.render("폰에서 화면 기능을 켜지 못했어요. 폰의 \(ProductName.app) 앱에서 직접 켜 주세요.") }
      }
    case .requestADBEnable:
      if protection.hasOwners { protection.requestADBEnable() }
      else if let device = service.mainDeviceID {
        let request = UUID()
        clearDirectEnable(); directEnableRequest = request
        Task {
          do { try await service.requestADBForScreenCover(deviceID: device) }
          catch let failure as PhoneADBUserEnable.Failure { finishDirectEnable(request, device: device, reason: failure.knownReason) }
          catch { finishDirectEnable(request, device: device, reason: nil) }
        }
      }
    case .setUpADB: ShellNavigation.shared.connectPhone(previouslyConnected: true)
    case .openScreen: root.showPhoneScreen()
    case .recheckADB: Task { await connection.refresh() }
    case .requestMirrorADBEnable:
      guard let device = service.mainDeviceID else { return }
      Task { try? await service.requestADBForMirroring(deviceID: device) }
    }
  }

  private var cover: PhoneMenuGuardCommand {
    PhoneMenuGuardCommand(phase: protection.phase, enabled: protection.enabled, hasOwners: protection.hasOwners,
      adbRequestable: PhoneMenuGuardCommand.requestable(service.adbFeatureStates[.screenCover]),
      openingFailed: protection.openingFailure != nil)
  }
  private var dnd: DndPresentation { DndPresentation(state: utilities.dnd, legacy: service.status?.dnd) }
  private var findPresentation: FindPhonePresentation {
    FindPhonePresentation(state: utilities.finding, nowMilliseconds: Int64(Date().timeIntervalSince1970 * 1000))
  }
  private var finding: Bool { findPresentation.active }
  private var utilityLines: [(text: String, failure: Bool)] {
    var lines: [(text: String, failure: Bool)] = []
    if utilities.dndFailed { lines.append((L10n.render("방해 금지 요청을 처리하지 못했어요. 다시 시도해 주세요."), true)) }
    if utilities.findFailed { lines.append((L10n.render("폰 찾기 요청을 처리하지 못했어요. 다시 시도해 주세요."), true)) }
    else if findPresentation.requested, !findPresentation.active, let status = findPresentation.status { lines.append((status, false)) }
    return lines
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
        Text(L10n.render("폰 조작")).font(.headline)
        Button { root.showPhoneScreen() } label: { Text(L10n.render("폰 화면 열기")).frame(maxWidth: .infinity) }
          .buttonStyle(.borderedProminent).controlSize(.large).disabled(!service.allows(.screen))
        PhoneDebuggingControls(service: service, switches: true)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: RelayMetrics.Spacing.m), count: 3), spacing: RelayMetrics.Spacing.m) {
          tile(L10n.render("폰 화면 켜기"), symbol: "sun.max", on: false, enabled: service.allows(.screen) && !root.isWakingPhone) {
            Task { await root.wakePhoneScreen() }
          }
          tile(coverControl.releases ? L10n.render("가림 해제") : L10n.render("화면 가리기"), symbol: "eye.slash",
            on: coverControl.releases, enabled: coverControl.enabled, why: coverNeed?.reason) {
            toggleCover()
          }
          dndTile
          tile(L10n.render("폰 찾기"), symbol: "bell.and.waves.left.and.right", on: finding,
            enabled: service.isConnected && !utilities.findBusy) {
            let stop = findPresentation.stoppable
            Task { if stop { await utilities.stopFinding() } else { await utilities.find(.both) } }
          }
          tile(L10n.render("음소거"), symbol: "speaker.slash", on: controls.phoneMuted == true,
            enabled: controls.state(of: .volumeMute).isEnabled,
            why: PhoneControlNeed.control(controls.state(of: .volumeMute).availability)?.reason) { Task { await controls.perform(.volumeMute) } }
          tile(L10n.render("Mac 출력"), symbol: "speaker.wave.2", on: controls.forwardingPhoneAudio == true,
            enabled: controls.state(of: .phoneAudioForwarding).isEnabled,
            why: PhoneControlNeed.control(controls.state(of: .phoneAudioForwarding).availability)?.reason) {
            Task { await controls.perform(.phoneAudioForwarding) }
          }
        }
        ForEach(Array(needs.enumerated()), id: \.offset) { _, need in PhoneControlNeedRow(need: need, perform: perform) }
        if !dndFeedback.isEmpty {
          Text(dndFeedback).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(Array(utilityLines.enumerated()), id: \.offset) { _, line in
          Text(line.text).font(.callout).foregroundStyle(line.failure ? RelayStatusColor.danger : .secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        step(L10n.render("소리"), down: .volumeDown, up: .volumeUp, downSymbol: "speaker.minus", upSymbol: "speaker.plus")
        root.nowPlayingCard()
      }
      .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.xl)
    }
    .frame(minWidth: RelayMetrics.Size.inspectorMinWidth, idealWidth: RelayMetrics.Size.inspectorMinWidth,
      maxWidth: RelayMetrics.Size.inspectorMinWidth, maxHeight: .infinity)
    .background(V4PanelLook.fill.ignoresSafeArea())
    .task(id: dndFeedback) {
      guard !dndFeedback.isEmpty else { return }
      do { try await Task.sleep(for: MenuBarPolicy.feedbackDuration) } catch { return }
      dndFeedback = ""
    }
    .task(id: service.isConnected) {
      controls.device = service.isConnected ? .ready : .offline
      await controls.refresh()
    }
    .onChange(of: service.mainDeviceID) { _, _ in clearDirectEnable() }
    .onChange(of: service.adbFeatureStates[.screenCover]) { _, state in if state == .available { clearDirectEnable() } }
  }

  private func tile(_ title: String, symbol: String, on: Bool, enabled usable: Bool, why: String? = nil,
    action: @escaping () -> Void) -> some View {
    V4PanelTile(title: title, symbol: symbol, on: on, enabled: usable && service.isConnected,
      why: why ?? (service.isConnected ? nil : PhoneControlNeed.offline.reason), accent: prefs.policy.accentColor, action: action)
  }

  private var dndTile: some View {
    return tile(L10n.render("방해 금지"), symbol: "moon", on: dnd.isOn, enabled: service.isConnected && !utilities.dndBusy) {
      ChoicePopUpMenu.popUp(dndChoices)
    }
  }
  private var dndChoices: [ChoicePopUpMenu.Choice] {
    if case .granted(let mode, _) = dnd {
      return PhoneUtilities.DndMode.allCases.map { value in
        ChoicePopUpMenu.Choice(title: DndPresentation.title(value), checked: mode == value.rawValue) {
          Task { await utilities.setDnd(value) }
        }
      }
    }
    return [ChoicePopUpMenu.Choice(title: L10n.render("폰에서 방해 금지 권한 열기"), checked: false) {
      Task { if let message = await DndPermissionRequest.open(service) { dndFeedback = message } }
    }]
  }

  private func step(_ title: String, down: RelayControlCommand, up: RelayControlCommand, downSymbol: String, upSymbol: String) -> some View {
    HStack(spacing: RelayMetrics.Spacing.m) {
      Text(title).font(.body).frame(width: 36, alignment: .leading)
      Button { Task { await controls.perform(down) } } label: { Image(systemName: downSymbol).frame(maxWidth: .infinity, minHeight: 28) }
        .disabled(!controls.state(of: down).isEnabled).accessibilityLabel(title + ", " + L10n.render("낮추기"))
      Button { Task { await controls.perform(up) } } label: { Image(systemName: upSymbol).frame(maxWidth: .infinity, minHeight: 28) }
        .disabled(!controls.state(of: up).isEnabled).accessibilityLabel(title + ", " + L10n.render("높이기"))
    }
    .buttonStyle(.bordered)
  }
}

enum V4MacClipboard {
  static func text(from pasteboard: NSPasteboard = .relay) -> String { pasteboard.string(forType: .string) ?? "" }
}

enum V4TodayCalls {
  static func state(connected: Bool, allowed: Bool, rowCount: Int, load: CallListLoadState, refreshing: Bool) -> HomeCallPreviewState {
    rowCount > 0 && (allowed || !connected) ? .rows
      : HomeCallPreviewState.resolve(connected: connected, allowed: allowed, rowCount: rowCount, load: load, refreshing: refreshing)
  }
}

enum V4TodayPhotos {
  struct Preview { let id: String; let name: String; let image: NSImage }
  static func previews(_ items: [ProductRecentItem], images: [String: NSImage], limit: Int = 4) -> [Preview] {
    Array(items.compactMap { item in images[item.id].map { Preview(id: item.id, name: item.name, image: $0) } }.prefix(limit))
  }
}

private struct V4ClipboardWorkspace: View {
  let root: ProductRoot
  @ObservedObject var service: ProductService
  @ObservedObject var mobile: MobileDataController

  var body: some View {
    if service.activeTransport == .mobileData {
      ClipboardWorkspace(root: root, draft: $mobile.draft, isBusy: mobile.isBusy, isReceiving: mobile.isReceivingClipboard,
        phoneStatus: service.status, connected: service.isConnected,
        copyFromMac: { mobile.draft = V4MacClipboard.text() },
        receiveFromPhone: { await mobile.receiveClipboardCompletion() }, cancelReceive: mobile.cancelClipboardReceive)
    } else if let sharing = root.sharing {
      DirectClipboardWorkspace(root: root, service: service, controller: sharing)
    }
  }
}

struct V4PanelTile: View {
  let title: String
  let symbol: String
  let on: Bool
  let enabled: Bool
  let why: String?
  let accent: ProductAccentColor
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: RelayMetrics.Spacing.xs) {
        Image(systemName: symbol).font(.title3)
        Text(title).font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, minHeight: 56)
      .foregroundStyle(on ? Color.white : enabled ? Color.primary : Color.secondary)
      .background(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
        .fill(on ? AnyShapeStyle(V4MacColors.fill(accent)) : AnyShapeStyle(.background)))
      .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).stroke(on ? Color.clear : Color.secondary.opacity(0.25)))
      .contentShape(Rectangle())
    }
    .buttonStyle(V4PlainTileStyle())
    .disabled(!enabled)
    .help(enabled ? title : (why ?? title))
    .accessibilityLabel(title)
    .accessibilityHint(enabled ? "" : (why ?? ""))
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

struct V4PlainTileStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
  }
}

enum V4PanelLook {
  static let fill = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0x23 / 255.0, green: 0x26 / 255.0, blue: 0x2c / 255.0, alpha: 1)
      : NSColor(srgbRed: 0xee / 255.0, green: 0xf0 / 255.0, blue: 0xf4 / 255.0, alpha: 1)
  })
  static let edge = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      ? NSColor(srgbRed: 0x3a / 255.0, green: 0x3f / 255.0, blue: 0x49 / 255.0, alpha: 1)
      : NSColor(srgbRed: 0xc9 / 255.0, green: 0xce / 255.0, blue: 0xd8 / 255.0, alpha: 1)
  })
  static let stripWidth: CGFloat = 44

  static func toggleTitle(shown: Bool) -> String { shown ? L10n.render("폰 조작 접기") : L10n.render("폰 조작 펼치기") }
}

struct V4PhonePanelStrip: View {
  let root: ProductRoot
  @ObservedObject private var service: ProductService
  @ObservedObject private var controls: RelayControlSurfaceModel
  @ObservedObject private var protection: ScreenProtectionController
  @ObservedObject private var connection: ConnectionController

  init(root: ProductRoot) {
    self.root = root
    service = root.service; controls = root.uiControls.controls; protection = root.mirror.protection
    connection = root.connection
  }

  private var cover: PhoneMenuGuardCommand {
    PhoneMenuGuardCommand(phase: protection.phase, enabled: protection.enabled, hasOwners: protection.hasOwners,
      adbRequestable: PhoneMenuGuardCommand.requestable(service.adbFeatureStates[.screenCover]),
      openingFailed: protection.openingFailure != nil)
  }

  private var coverControl: CoverControl {
    let need = PhoneControlNeed.screenProtection(connected: service.isConnected, featureOn: protection.enabled,
      adb: service.adbFeatureStates[.screenCover], mirrorOpen: protection.hasOwners,
      enableFailed: protection.userADBEnableFailure != nil, enableFailure: protection.userADBEnableFailureReason,
      macScreenOn: root.preferences.policy.permits(.screen), canEnablePhone: service.canEnablePhoneFeaturesForSetup,
      ipv6Only: connection.unsupportedADBNetwork, phase: protection.phase, usable: cover.isEnabled,
      failure: protection.failureCode, accessibilityOpened: protection.openedPhoneAccessibility)
    return CoverControl(releases: cover.releases, enabled: cover.isEnabled,
      busy: protection.phase == .preparing || protection.phase == .restoring, need: need)
  }

  var body: some View {
    VStack(spacing: RelayMetrics.Spacing.m) {
      item(L10n.render("폰 화면 켜기"), symbol: "sun.max", enabled: service.allows(.screen) && !root.isWakingPhone) {
        Task { await root.wakePhoneScreen() }
      }
      item(coverControl.releases ? L10n.render("가림 해제") : L10n.render("화면 가리기"), symbol: "eye.slash",
        enabled: coverControl.enabled, why: coverControl.need?.reason) {
        cover.perform(on: protection)
      }
      item(L10n.render("음소거"), symbol: "speaker.slash", enabled: controls.state(of: .volumeMute).isEnabled,
        why: PhoneControlNeed.control(controls.state(of: .volumeMute).availability)?.reason) {
        Task { await controls.perform(.volumeMute) }
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, RelayMetrics.Spacing.l)
    .frame(width: V4PanelLook.stripWidth)
    .frame(maxHeight: .infinity)
    .background(V4PanelLook.fill.ignoresSafeArea())
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.render("폰 조작"))
  }

  private func item(_ title: String, symbol: String, enabled: Bool, why: String? = nil, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.title3).frame(width: 32, height: 32).contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .disabled(!enabled)
    .help(enabled ? title : title + ", " + (why ?? (service.isConnected ? L10n.render("지금은 쓸 수 없어요") : PhoneControlNeed.offline.reason)))
    .accessibilityLabel(title)
  }
}
