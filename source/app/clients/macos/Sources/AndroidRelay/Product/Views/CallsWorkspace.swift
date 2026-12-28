import AndroidRelayCore
import AppKit
import SwiftUI

struct CallsWorkspace: View {
    @ObservedObject var bluetooth: BluetoothCallController
    @ObservedObject var model: ProductPhoneModel
    @ObservedObject private var overlay: CallOverlayPreferences
    @ObservedObject var service: ProductService
    let root: ProductRoot?
    private var openPhoneBluetoothSettings: (() async -> PhoneBluetoothSettingsResult)? {
        root.map { root in { await root.requestPhoneBluetoothSettings() } }
    }
    private var activeAudio: CallActiveAudio {
        CallActiveAudio.current(
            outcome: model.callAudioOutcome, macConfirmed: bluetooth.panelUsesMacAudio,
            externalPhoneAudio: root?.confirmedExternalPhoneAudio == true)
    }
    @Binding var callsTab: String
    private var showingContacts: Bool { callsTab == "contacts" }
    @State private var toolbarWidth: CGFloat = 0
    @State private var dateReference = Date()
    @Kept private var search: String
    @Kept private var keypadChoice: Bool?
    @State private var keypadTakesKeyboard = false
    private static let splitWidth: CGFloat = 720
    private var keypad: Bool {
        keypadChoice ?? (toolbarWidth >= Self.splitWidth && selection == nil && !showingContacts)
    }
    private var directorySearch: Binding<String> {
        Binding(
            get: { search },
            set: { text in
                guard text != search else { return }
                search = text
                if toolbarWidth < Self.splitWidth {
                    selection = nil
                    keypadChoice = nil
                }
            })
    }
    @State private var audioSettings = false
    @State private var commandShown = false
    @State private var passingRoom: CGFloat = 0
    @AppStorage("calls.kind") private var kind: RecentGroup.Kind?
    @AppStorage("calls.category") private var category = ContactListCategory.all
    @Kept private var selection: String?

    init(
        bluetooth: BluetoothCallController, model: ProductPhoneModel, service: ProductService, root: ProductRoot,
        callsTab: Binding<String>
    ) {
        self.bluetooth = bluetooth
        self.model = model
        self.service = service
        self.root = root
        overlay = model.overlayPreferences
        _callsTab = callsTab
        _search = Kept(wrappedValue: "", "calls.search", in: root.keptPlaces)
        _keypadChoice = Kept(wrappedValue: nil, "calls.keypad", in: root.keptPlaces)
        _selection = Kept(wrappedValue: nil, "calls.selection", in: root.keptPlaces)
    }

    var body: some View {
        CommunicationsGate(
            service: service, feature: .calls, pairings: root?.pairings,
            hasCachedContent: !model.calls.isEmpty || !model.contacts.isEmpty
        ) {
            directory
        }.navigationTitle(L10n.render("전화"))
            .trackListDate($dateReference)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                toolbarWidth = $0
            }
            .modifier(
                WorkspaceToolbar(
                    title: L10n.render("전화"), text: directorySearch, prompt: L10n.render("이름 또는 전화번호"),
                    minimumWidth: 780
                ) { compact in
                    if compact {
                        WorkspaceChoiceMenu(
                            title: L10n.render("전화 목록"), choices: ["recent", "contacts"], selection: $callsTab
                        ) {
                            $0 == "recent" ? L10n.render("최근 기록") : L10n.render("연락처")
                        }
                    } else {
                        RelayViewChoice(
                            title: L10n.render("전화 목록"), choices: ["recent", "contacts"], selection: $callsTab
                        ) {
                            $0 == "recent" ? L10n.render("최근 기록") : L10n.render("연락처")
                        }
                    }
                    if !showingContacts && !compact { kindPicker }
                    callActions
                    if !showingContacts && compact {
                        WorkspaceMoreMenu {
                            Section(L10n.render("기록 종류")) {
                                ForEach(Array(kindOptions.enumerated()), id: \.offset) { _, option in
                                    Toggle(
                                        option?.title ?? L10n.render("전체"),
                                        isOn: Binding(get: { kind == option }, set: { if $0 { kind = option } }))
                                }
                            }
                        }
                    }
                }
            )
            .onChange(of: showingContacts) { _, _ in
                selection = nil
                keypadChoice = nil
                search = ""
                revealCaller()
                revealContact()
            }
            .onChange(of: model.revealedCaller, initial: true) { _, _ in revealCaller() }
            .onChange(of: model.revealedContact, initial: true) { _, _ in revealContact() }
            .onChange(of: model.contactsLoadState) { _, _ in revealContact() }
            .onChange(of: model.revealsMissedCalls, initial: true) { _, _ in revealMissed() }
            .onChange(of: service.identityEpoch) { _, _ in
                selection = nil
                keypadChoice = nil
                search = ""
                model.contactEditorHint = nil
            }
            .onDisappear {
                model.contactEditorHint = nil
                model.revealedContact = nil
            }
            .onChange(of: kind) { _, _ in
                selection = nil
                revealCaller()
            }
            .onChange(of: category) { _, _ in
                selection = nil
                revealContact()
            }
            .task(id: showingContacts) {
                if showingContacts { await model.refreshContacts() }
                guard !Task.isCancelled else { return }
                await model.refreshCalls()
                guard !Task.isCancelled && !showingContacts else { return }
                await model.refreshContacts()
                if !Task.isCancelled, service.allows(.messages) { await model.refreshMessages(includeHistory: false) }
            }
    }

    private var kindOptions: [RecentGroup.Kind?] {
        [nil, .call(.incoming), .call(.outgoing), .call(.missed), .call(.rejected), .received, .sent]
    }

    private var kindPicker: some View {
        Button {
            ChoicePopUpMenu.popUp(
                kindOptions.map { option in
                    .init(title: option?.title ?? L10n.render("전체"), checked: kind == option) { kind = option }
                })
        } label: {
            WorkspaceMenuLabel(title: kind?.title ?? L10n.render("전체")).contentShape(Rectangle())
        }
        .buttonStyle(RelayActionButtonStyle()).fixedSize()
        .help(L10n.render("기록 종류")).accessibilityLabel(L10n.render("기록 종류"))
        .accessibilityValue(kind?.title ?? L10n.render("전체"))
    }

    private var includeMessages: Bool {
        let access = CommunicationsAccess(service, feature: .messages)
        return access.allowed || (!access.connected && access.permitsCache)
    }

    private func revealCaller() {
        guard let number = model.revealedCaller else { return }
        guard !showingContacts else {
            callsTab = "recent"
            return
        }
        guard kind == nil else {
            kind = nil
            return
        }
        model.revealedCaller = nil
        search = ""
        keypadChoice = nil
        selection = model.recentCallID(for: number, includeMessages: includeMessages)
        if selection == nil {
            model.dialNumber = number
            openKeypad()
        }
    }

    private func revealContact() {
        guard let number = model.revealedContact else { return }
        guard showingContacts else {
            callsTab = "contacts"
            return
        }
        guard category == .all else {
            category = .all
            return
        }
        guard let contact = model.contact(for: number) else {
            if model.contactsLoadState == .loaded { model.revealedContact = nil }
            return
        }
        model.revealedContact = nil
        search = ""
        keypadChoice = nil
        selection = contact.id
    }

    private func revealMissed() {
        guard model.revealsMissedCalls else { return }
        model.revealsMissedCalls = false
        callsTab = "recent"
        search = ""
        keypadChoice = nil
        selection = nil
        if kind != nil, kind != .call(.missed) { kind = nil }
    }

    private func openKeypad() {
        keypadTakesKeyboard = true
        keypadChoice = true
    }

    @ViewBuilder private var callActions: some View {
        Button {
            if keypad {
                keypadChoice = false
            } else {
                openKeypad()
                selection = nil
            }
        } label: {
            Image(systemName: keypad ? "circle.grid.3x3.fill" : "circle.grid.3x3")
        }
        .accessibilityAddTraits(keypad ? .isSelected : [])
        .help(model.canEditNextDialNumber ? L10n.render("키패드") : L10n.render("통화 중 키패드는 폰에서 사용해 주세요"))
        .accessibilityLabel(L10n.render("키패드"))
        .disabled(!model.canEditNextDialNumber)
        Button {
            audioSettings.toggle()
        } label: {
            Image(systemName: "headphones")
        }
        .help(L10n.render("Mac 통화 설정")).accessibilityLabel(L10n.render("Mac 통화 설정"))
        .popover(isPresented: $audioSettings) {
            CallAudioSettings(
                bluetooth: bluetooth, listen: model.overlayPreferences, root: root, service: service,
                openPhoneBluetoothSettings: openPhoneBluetoothSettings
            ).buttonStyle(RelayActionButtonStyle())
        }
        if showingContacts {
            ToolbarRefreshButton(
                label: L10n.render("새로고침"),
                busy: ToolbarRefreshBusy.calls(calls: model.callsLoadState, contacts: model.contactsLoadState)
            ) {
                await model.refreshContacts(force: true)
                await model.refreshCalls(force: true)
            }
        } else {
            ToolbarRefreshButton(
                label: L10n.render("새로고침"),
                busy: ToolbarRefreshBusy.calls(calls: model.callsLoadState, contacts: model.contactsLoadState)
            ) {
                await model.refreshCalls(force: true)
                await model.refreshContacts(force: true)
                if service.allows(.messages) { await model.refreshMessages(includeHistory: false, force: true) }
            }
        }
    }

    private func passingLine(_ notice: RecentCallNotice) -> some View {
        VStack(spacing: 0) {
            CallCommandStatusLine(
                model: model,
                insets: EdgeInsets(
                    top: RelayMetrics.Spacing.m,
                    leading: RelayMetrics.Spacing.xl, bottom: RelayMetrics.Spacing.m, trailing: RelayMetrics.Spacing.xl)
            )
            .onGeometryChange(for: Bool.self) {
                $0.size.height > 0
            } action: {
                commandShown = $0
            }
            if !commandShown {
                if let hint = model.contactEditorHint {
                    HStack {
                        Text(hint).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button {
                            model.contactEditorHint = nil
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.plain).accessibilityLabel(L10n.render("닫기"))
                    }.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
                } else if notice == .retry {
                    CallListRetry(contacts: false) { Task { await model.refreshCalls(force: true) } }
                } else if notice == .permission {
                    HStack {
                        Text(L10n.render("통화 기록 권한을 허용해 주세요")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        PhonePermissionOpenButton(service: service, permission: .calls)
                    }.padding(RelayMetrics.Spacing.l)
                } else if CallAudioIssue.current(bluetooth, service) != nil {
                    CallAudioHealthNotice(
                        bluetooth: bluetooth, service: service,
                        openPhoneBluetoothSettings: openPhoneBluetoothSettings)
                } else if let readiness {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            readinessLabel(readiness)
                            Spacer()
                            if readiness.offersSettings { callSettings }
                        }
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                            readinessLabel(readiness)
                            if readiness.offersSettings { callSettings }
                        }
                    }.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
                } else if showingContacts, model.contactsLoadState == .failed, !model.contacts.isEmpty {
                    CallListRetry(contacts: true) { Task { await model.refreshContacts(force: true) } }
                }
            }
        }
        .frame(maxWidth: .infinity).background(Color(nsColor: .windowBackgroundColor))
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            passingRoom = max(passingRoom, $0)
        }
    }

    private var directory: some View {
        let records = model.recentRecords(includeMessages: includeMessages)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows: [RecentGroup] =
            showingContacts
            ? []
            : (kind == nil && query.isEmpty
                ? records : records.filter { (kind == nil || $0.kind == kind) && $0.matches(query) })
        let contacts = showingContacts ? model.visibleContacts(category: category, query: search) : []
        let notice =
            showingContacts
            ? RecentCallNotice.none
            : .resolve(
                model.callsLoadState,
                hasCalls: !model.calls.isEmpty, hasRows: !rows.isEmpty, kind: kind)
        let group = selection.flatMap { id in rows.first { $0.id == id } ?? rows.first { $0.holds(id) } }
        let contact = selection.flatMap { id in contacts.first { $0.id == id } }
        let live = model.callState.isRinging || model.callState.state == .active
        return GeometryReader { bounds in
            let split = bounds.size.width >= Self.splitWidth
            let detail = live || keypad || group != nil || contact != nil
            HStack(spacing: 0) {
                if split || !detail {
                    Group {
                        if showingContacts {
                            contactList(contacts)
                        } else {
                            recentList(rows, selected: group?.id, notice: notice)
                        }
                    }
                    .frame(width: split ? floor(bounds.size.width * 0.48) : bounds.size.width)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                if split { Divider() }
                if split || detail {
                    VStack(spacing: 0) {
                        if !split && !live && !keypad {
                            Button {
                                selection = nil
                            } label: {
                                Label(
                                    showingContacts ? L10n.render("연락처") : L10n.render("최근 기록"),
                                    systemImage: "arrow.left")
                            }.buttonStyle(RelayActionButtonStyle()).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(
                                    .vertical, RelayMetrics.Spacing.xl)
                        }
                        if live {
                            callBar
                        } else if keypad {
                            CallKeypad(model: model, takesKeyboard: $keypadTakesKeyboard) { keypadChoice = false }
                        } else if let contact {
                            let key =
                                PhoneRecipient.validated(contact.number, forMessage: false) == nil
                                ? ""
                                : PhoneRecipient.comparisonKey(
                                    contact.number, identity: contact.phoneNumberIdentity,
                                    countryISO: model.phoneNumberCountryISO)
                            CallDetails(
                                model: model, root: root, dateReference: dateReference, name: contact.name,
                                number: contact.number,
                                display: RecentGroup.displayNumber(
                                    contact.number, country: model.phoneNumberCountryISO),
                                records: records.filter { $0.thread == nil && !key.isEmpty && $0.key == key },
                                thread: nil
                            ).id(contact.id)
                        } else if let group {
                            CallDetails(
                                model: model, root: root, dateReference: dateReference, name: group.name,
                                number: group.number, display: group.displayNumber,
                                records: group.key.isEmpty
                                    ? [group] : records.filter { $0.key == group.key && $0.thread == group.thread },
                                thread: group.thread
                            ).id(selection)
                                .onChange(of: group.missedIDs, initial: true) { _, ids in
                                    if !ids.isEmpty { model.confirmMissed(ids) }
                                }
                        } else {
                            ContentUnavailableView {
                                Label(L10n.render("통화"), systemImage: "phone")
                            } description: {
                                Text(L10n.render("연락처를 고르거나 키패드에서 번호를 입력해 주세요."))
                            } actions: {
                                Button(L10n.render("키패드"), action: openKeypad).disabled(!model.canEditNextDialNumber)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
            }
        }
        .contentMargins(.bottom, passingRoom, for: .scrollContent)
        .overlay(alignment: .bottom) { passingLine(notice) }
        .onChange(of: selection) { _, id in
            if id != nil { keypadChoice = nil }
        }
    }

    @ViewBuilder private func recentList(_ rows: [RecentGroup], selected: String?, notice: RecentCallNotice)
        -> some View
    {
        if notice == .emptyList {
            CallListStatus(state: model.callsLoadState, contacts: false, service: service) {
                Task { await model.refreshCalls(force: true) }
            }
        } else if rows.isEmpty && kind?.messageDirection != nil {
            CommunicationsGate(
                service: service, feature: .messages, pairings: root?.pairings, hasCachedContent: !model.threads.isEmpty
            ) {
                if model.threadsLoadState == .failed {
                    ContentUnavailableView {
                        Label(L10n.render("문자 목록을 불러오지 못했어요"), systemImage: "exclamationmark.bubble")
                    } actions: {
                        Button(L10n.render("다시 시도")) {
                            Task { await model.refreshMessages(includeHistory: false, force: true) }
                        }
                    }
                } else if model.threadsLoadState == .loading {
                    ProgressView(L10n.render("문자 목록 불러오는 중"))
                } else {
                    ContentUnavailableView(L10n.render("검색 결과가 없어요"), systemImage: "message")
                }
            }
        } else if rows.isEmpty {
            ContentUnavailableView {
                Label(narrowed ? L10n.render("검색 결과가 없어요") : L10n.render("최근 기록이 없어요"), systemImage: "phone")
            } description: {
                if let reach = historyReach { Text(reach) }
            }
        } else {
            RecentRecordList(
                rows: rows, model: model, dateReference: dateReference, reach: historyReach,
                selection: Binding(get: { selected }, set: { selection = $0 })
            )
            .safeAreaPadding(.bottom, passingRoom)
        }
    }

    private var narrowed: Bool { kind != nil || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var historyReach: String? {
        guard kind != .received, kind != .sent else { return nil }
        return CallHistoryReach.note(calls: model.calls.count, narrowed: narrowed)
    }

    private var readiness: CallReadinessNotice? {
        CallReadinessNotice.current(
            callsAllowed: service.allows(.calls), state: model.callState,
            capabilities: service.status?.callCapabilities)
    }
    private var control: CallControlAvailability {
        CallControlAvailability.current(state: model.callState, capabilities: service.status?.callCapabilities)
    }
    @ViewBuilder private func readinessLabel(_ readiness: CallReadinessNotice) -> some View {
        if let message = readiness.footerMessage(during: model.callState.state) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                if readiness == .checking {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: readiness.symbol).accessibilityHidden(true)
                }
                Text(message).fixedSize(horizontal: false, vertical: true)
            }.font(.caption).foregroundStyle(.secondary).accessibilityElement(children: .combine)
        }
    }
    private var callSettings: some View {
        Button(L10n.render("통화 설정")) { SettingsNavigator.open(.calls) }.buttonStyle(RelayActionButtonStyle())
            .fixedSize()
    }
    private var incomingPresentation: IncomingCallPresentation {
        let moveAudio = root?.willMoveIncomingCallAudio == true
        return IncomingCallPresentation(
            route: .incoming(
                decision: bluetooth.panelConnectionDecision,
                macAvailable: moveAudio && bluetooth.panelMacAudioAvailable,
                phoneHasHeadset: root?.connectedExternalPhoneHeadset == true),
            callsAllowed: service.allows(.calls), controlReady: model.callState.controlReady,
            listenOnMac: moveAudio, preparingAudio: model.preparingMacAudio, actionPending: model.callActionPending)
    }
    private var callBar: some View {
        VStack(spacing: RelayMetrics.Spacing.xxxl) {
            if model.callState.isRinging || model.currentCallNumber != nil {
                ContactAvatar(
                    name: model.callState.isRinging ? ringingHeadline.avatarName : model.currentCallDisplayName,
                    size: 72)
            } else {
                Image(systemName: "phone.fill").font(.title).foregroundStyle(RelayStatusColor.success)
            }
            callIdentity
            callControls
        }.padding(RelayMetrics.Spacing.xxl)
    }
    private var sim: CallSimPresentation {
        CallSimPresentation.resolve(
            subscriptionID: model.callState.fieldsV2?.subscriptionID,
            roster: model.subscriptionRosterState, subscriptions: model.subscriptions)
    }
    private var ringingHeadline: CallHeadline {
        let number = model.callState.incomingNumber
        return CallHeadline.incoming(
            name: number.flatMap { model.contactName(for: $0) }, number: number,
            fields: model.callState.fieldsV2, simLabel: sim.label)
    }
    private var callIdentity: some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            VStack(spacing: RelayMetrics.Spacing.xs) {
                if model.callState.isRinging {
                    let headline = ringingHeadline
                    Text(headline.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                    Text(headline.detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                    if let note = sim.note {
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    if let reason = control.reason {
                        Label(reason, systemImage: "iphone").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label(incomingPresentation.incomingLine, systemImage: incomingPresentation.route.symbol)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(model.currentCallDisplayName).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                    if let start = model.activeCallStartedAt {
                        TimelineView(.periodic(from: start, by: CallPanelTiming.elapsedInterval)) { tick in
                            Text(CallPanelSession.elapsed(since: start, now: tick.date)).monospacedDigit()
                                .foregroundStyle(RelayStatusColor.success).accessibilityLabel(L10n.render("통화 시간"))
                                .accessibilityValue(CallPanelSession.elapsed(since: start, now: tick.date))
                        }
                    }
                    if let reason = control.reason {
                        Label(reason, systemImage: "iphone").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Label(activeAudio.line, systemImage: activeAudio.symbol).font(.caption).foregroundStyle(.secondary)
                    if let failure = model.callAudioFailure {
                        Text(failure.userMessage).font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(
                            horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
    private var callControls: some View {
        VStack(spacing: RelayMetrics.Spacing.m) {
            callButtons
            if model.callState.isRinging,
                let reason = incomingPresentation.reasonUnderButtons(
                    said: control.reason,
                    controlsHidden: control.hidesControls)
            {
                Text(reason).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var callButtons: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            if model.preparingMacAudio { ProgressView().controlSize(.small) }
            if model.callState.isRinging {
                if !control.hidesControls {
                    Button(incomingPresentation.route.answerLabel) {
                        model.onSamePhone { await model.answerIncomingCall() }
                    }
                    .buttonStyle(RelayActionButtonStyle(prominent: true)).disabled(!incomingPresentation.canAnswer)
                    Button(L10n.render("거절"), role: .destructive) {
                        model.onSamePhone { await model.rejectIncomingCall() }
                    }
                    .disabled(!incomingPresentation.canReject)
                }
            } else {
                if let root, model.callState.state == .active {
                    if activeAudio.involvesMac {
                        Button(L10n.render("폰으로 오디오 이동")) { root.moveCallAudioToPhone() }
                            .disabled(activeAudio == .requestingMac && model.callActionPending)
                    } else if bluetooth.automaticConnectionEnabled, bluetooth.selectedPhoneID != nil,
                        bluetooth.quarantineReason == nil,
                        activeAudio != .returningToPhone
                    {
                        Button(L10n.render("Mac으로 오디오 이동")) { model.onSamePhone { await root.moveCallAudioToMac() } }
                            .disabled(model.callActionPending)
                    }
                }
                if !control.hidesControls {
                    Button(L10n.render("통화 종료"), role: .destructive) { model.onSamePhone { await model.endCall() } }
                        .disabled(!model.callState.controlReady || model.callActionPending)
                }
            }
        }.fixedSize()
    }

    private func contactList(_ contacts: [ProductContact]) -> some View {
        VStack(spacing: 0) {
            Picker(L10n.render("연락처 목록"), selection: $category) {
                Text(L10n.render("전체")).tag(ContactListCategory.all)
                Text(L10n.render("즐겨찾기")).tag(ContactListCategory.favorites)
                Text(L10n.render("자주 통화")).tag(ContactListCategory.frequent)
            }.pickerStyle(.segmented).fixedSize(horizontal: false, vertical: true).frame(
                maxWidth: RelayMetrics.Size.callCategoryWidth
            )
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, RelayMetrics.Spacing.xl).padding(
                .vertical, RelayMetrics.Spacing.m)
            if model.contactsLoadState == .permissionRequired
                || (service.isConnected
                    && (service.status?.contactsReady == false
                        || service.status?.callCapabilities?.contacts == false))
            {
                ContentUnavailableView {
                    Label(L10n.render("연락처 권한을 허용해 주세요"), systemImage: "person.crop.circle")
                } description: {
                    Text(L10n.render("연락처 권한 없이도 통화를 사용할 수 있어요"))
                } actions: {
                    PhonePermissionOpenButton(service: service, permission: .contacts)
                }
            } else if model.contacts.isEmpty && model.contactsLoadState != .loaded {
                CallListStatus(state: model.contactsLoadState, contacts: true, service: service) {
                    Task { await model.refreshContacts(force: true) }
                }
            } else if contacts.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? L10n.render("표시할 연락처가 없어요") : L10n.render("검색 결과가 없어요"),
                    systemImage: "person.crop.circle")
            } else {
                List(contacts, selection: $selection) { contact in
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        ContactAvatar(name: contact.name)
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                            HStack(spacing: RelayMetrics.Spacing.xs) {
                                Text(contact.name).fontWeight(.semibold)
                                if contact.starred == true {
                                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary)
                                        .accessibilityLabel(L10n.render("즐겨찾기"))
                                }
                            }
                            Text(RecentGroup.displayNumber(contact.number, country: model.phoneNumberCountryISO))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.relayPageListRow().padding(.vertical, RelayMetrics.Spacing.m).contentShape(Rectangle()).tag(
                        contact.id
                    )
                    .contextMenu { PhoneRowMenu(model: model, number: contact.number) }
                }.listStyle(.inset).startsAt(selection).safeAreaPadding(.bottom, passingRoom)
            }
        }
    }
}

struct RecentRecordList: View {
    let rows: [RecentGroup]
    let model: ProductPhoneModel
    var dateReference = Date()
    var reach: String? = nil
    @Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, group in
                VStack(alignment: .leading, spacing: 0) {
                    if index == 0
                        || !Calendar.current.isDate(rows[index - 1].latest.date, inSameDayAs: group.latest.date)
                    {
                        Text(RelayFormat.listDate(group.latest.date, now: dateReference, heading: true)).font(.headline)
                            .foregroundStyle(RelayStatusColor.supporting)
                            .help(MessageDateText.day(group.latest.time, now: dateReference))
                            .padding(.vertical, RelayMetrics.Spacing.m).accessibilityAddTraits(.isHeader)
                    }
                    RecentRecordRow(group: group, model: model)
                        .background {
                            if selection == group.id {
                                RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(.selection)
                                    .padding(.horizontal, -RelayMetrics.Spacing.m)
                                    .background(RecentRecordSelectionStyle())
                            }
                        }
                }
                .tag(group.id).relayPageListRow()
            }
            if let reach {
                Text(reach).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    .padding(.vertical, RelayMetrics.Spacing.m).relayPageListRow().selectionDisabled()
            }
        }.listStyle(.inset).startsAt(selection)
    }
}

private struct RecentRecordSelectionStyle: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let table = enclosingScrollView?.documentView as? NSTableView else { return }
            table.selectionHighlightStyle = .none
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

private struct RecentRecordRow: View {
    let group: RecentGroup
    @ObservedObject var model: ProductPhoneModel
    private var unseen: Bool {
        guard group.kind == .call(.missed), let device = model.messageContentDevice else { return false }
        return group.events.contains { model.seenState.unseenMissed(id: $0.id, time: $0.time, device: device) }
    }
    private var number: String? {
        group.number.isEmpty || group.name == group.number || group.name == group.displayNumber
            ? nil : group.displayNumber
    }

    var body: some View {
        let color = unseen ? RelayStatusColor.danger : RelayStatusColor.supporting
        HStack(spacing: RelayMetrics.Spacing.l) {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                if let arrow = group.kind.messageDirection {
                    Image(systemName: "message").font(.system(size: RelayMetrics.Size.symbolMedium, weight: .medium))
                    Image(systemName: arrow).font(.system(size: RelayMetrics.Size.symbolSmall, weight: .bold))
                        .foregroundStyle(group.kind == .sent ? RelayStatusColor.success : color)
                } else {
                    Image(systemName: group.kind.symbol).font(
                        .system(size: RelayMetrics.Size.symbolMedium, weight: .semibold)
                    )
                    .foregroundStyle(group.kind == .call(.outgoing) ? RelayStatusColor.success : color)
                }
            }.frame(width: 36, alignment: .leading).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(group.title).font(.body.weight(.semibold)).lineLimit(1)
                if let number {
                    Text(number).font(.callout).foregroundStyle(RelayStatusColor.metadata).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(RelayFormat.time(group.latest.date)).font(.callout.weight(.medium)).monospacedDigit()
                .help(RelayFormat.dayAndTime(group.latest.date))
                .foregroundStyle(color).fixedSize()
        }.frame(minHeight: 44).padding(.vertical, RelayMetrics.Spacing.xxs).contentShape(Rectangle())
            .contextMenu {
                if !group.number.isEmpty {
                    PhoneRowMenu(model: model, number: group.number)
                    if model.canAddContact(group.number) {
                        Button(L10n.render("연락처 추가"), systemImage: "plus") {
                            model.onSamePhone { await model.addContact(group.number) }
                        }
                    }
                }
            }
            .help(group.kind.title).accessibilityElement(children: .combine)
            .accessibilityLabel(
                [
                    group.kind.title, unseen ? L10n.render("확인 안 함") : nil, group.title, number,
                    RelayFormat.dayAndTime(group.latest.date),
                ].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct CallDetails: View {
    @ObservedObject var model: ProductPhoneModel
    let root: ProductRoot?
    let dateReference: Date
    let name: String
    let number: String
    let display: String
    let records: [RecentGroup]
    let thread: String?
    @State private var reminderFailure: String?
    @State private var reminderDue: Date?
    @State private var schedulingReminder = false
    private var dialable: String? { PhoneRecipient.validated(number, forMessage: false) }
    private var reminderKey: String? { dialable.map(model.callReminderKey) }

    var body: some View {
        ScrollView {
            VStack(spacing: RelayMetrics.Spacing.l) {
                ContactAvatar(name: name, size: 72)
                Text(name == number ? display : RecentGroup.displayNumber(name, country: model.phoneNumberCountryISO))
                    .font(.title2.bold()).textSelection(.enabled)
                if !number.isEmpty && name != number && name != display {
                    Text(display).foregroundStyle(.secondary).textSelection(.enabled)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RelayMetrics.Spacing.m) { actions }.fixedSize()
                    VStack(spacing: RelayMetrics.Spacing.m) { actions }
                }
                if model.canAddContact(number) { AddContactButton(model: model, number: number) }
                if let reminderFailure {
                    Text(reminderFailure).font(.callout).foregroundStyle(RelayStatusColor.supporting)
                }
                if !records.isEmpty || reminderDue != nil {
                    HStack {
                        Text(L10n.render("최근 기록")).font(.headline)
                        Spacer()
                        if let dialable, let reminderKey {
                            Menu {
                                ForEach([10, 30, 60], id: \.self) { minutes in
                                    Button(L10n.render("\(minutes)분 후")) {
                                        schedule(minutes, dialable, key: reminderKey)
                                    }
                                }
                                if reminderDue != nil {
                                    Divider()
                                    Button(L10n.render("다시 알림 취소")) {
                                        root?.localStatusNotifications.cancelCallReminder(reminderKey)
                                        reminderDue = nil
                                    }
                                }
                            } label: {
                                Label {
                                    WorkspaceMenuLabel(
                                        title: reminderDue.map { L10n.render("\(RelayFormat.time($0))에 다시 알림") }
                                            ?? L10n.render("다시 알림"))
                                } icon: {
                                    Image(systemName: "clock.badge.checkmark")
                                }
                                .labelStyle(RelayButtonLabelStyle()).foregroundStyle(.tint)
                                .frame(minHeight: RelayMetrics.Size.compactRow).contentShape(Rectangle())
                            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().disabled(
                                schedulingReminder)
                        }
                    }.padding(.top, RelayMetrics.Spacing.xl)
                    LazyVStack(spacing: 0) {
                        ForEach(records) { group in
                            ForEach(group.events) { event in
                                HStack(spacing: RelayMetrics.Spacing.m) {
                                    Text(group.kind.title).foregroundStyle(
                                        group.kind == .call(.missed) ? RelayStatusColor.danger : Color.primary)
                                    Spacer(minLength: 4)
                                    if let seconds = event.seconds, seconds > 0 {
                                        Text(RelayFormat.duration(TimeInterval(seconds))).monospacedDigit()
                                    }
                                    Text(RelayFormat.listDate(event.date, now: dateReference)).foregroundStyle(
                                        .secondary
                                    ).help(RelayFormat.dayAndTime(event.date))
                                }.font(.callout).padding(.horizontal, RelayMetrics.Spacing.xl).frame(minHeight: 42)
                                if group.id != records.last?.id || event.id != group.events.last?.id {
                                    Divider().padding(.horizontal, RelayMetrics.Spacing.xl)
                                }
                            }
                        }
                    }.relayCard()
                }
            }.padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.xxxxl)
                .frame(maxWidth: .infinity)
        }
        .task(id: reminderKey) {
            reminderDue = nil
            guard let reminderKey, let due = await root?.localStatusNotifications.callReminder(reminderKey),
                !Task.isCancelled
            else { return }
            reminderDue = due
        }
        .task(id: reminderFailure) {
            guard reminderFailure != nil else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            reminderFailure = nil
        }
        .task(id: reminderDue) {
            guard let due = reminderDue else { return }
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            if !Task.isCancelled { reminderDue = nil }
        }
    }

    @ViewBuilder private var actions: some View {
        if dialable != nil {
            Button {
                model.onSamePhone { await model.dial(number: number) }
            } label: {
                Label(L10n.render("전화 걸기"), systemImage: "phone")
            }.buttonStyle(RelayActionButtonStyle(prominent: model.callState.canDial))
                .disabled(!model.callState.canDial || model.callActionPending)
        }
        if let thread {
            Button {
                root?.showMainSection(.messages)
                Task { await model.select(thread) }
            } label: {
                Label(L10n.render("문자 보기"), systemImage: "message")
            }
        } else {
            Button {
                model.beginMessage(to: number)
            } label: {
                Label(L10n.render("문자 보내기"), systemImage: "message")
            }.disabled(PhoneRecipient.validated(number) == nil)
        }
        if !number.isEmpty {
            Button {
                copyPhoneNumber(number)
            } label: {
                Label(L10n.render("번호 복사"), systemImage: "doc.on.doc")
            }
        }
    }

    private func schedule(_ minutes: Int, _ target: String, key: String) {
        guard let root, !schedulingReminder else { return }
        schedulingReminder = true
        reminderFailure = nil
        Task {
            defer { schedulingReminder = false }
            let scheduled = await root.localStatusNotifications.remindToCall(
                name, number: target,
                key: key, minutes: minutes)
            let due = await root.localStatusNotifications.callReminder(key)
            guard reminderKey == key else { return }
            reminderDue = due
            guard !scheduled else { return }
            reminderFailure = L10n.render("통화 알림을 예약하지 못했어요. 알림 설정을 확인해 주세요.")
        }
    }
}

struct CallCommandStatusLine: View {
    @ObservedObject var model: ProductPhoneModel
    var insets = EdgeInsets()
    var showsProgress = true
    var fallback: String?
    private var resultState: ProductCallState.State? { model.callCommandResultSeen?.state }
    @State private var checkedRequestID: String?
    @State private var checkingRequestID: String?

    private var requestID: String? { model.callCommandRequestID }
    private var operation: ProductPhoneModel.CallCommandOperation? { requestID.flatMap { model.callCommands[$0] } }

    var notice: CallCommandNotice? {
        let value = CallCommandNotice.visible(
            model.callCommandOutcome, receipt: operation?.receiptResult,
            action: operation?.action, pending: model.callActionPending,
            checking: resultState != nil && requestID != nil && checkingRequestID == requestID,
            checkedByUser: requestID != nil && checkedRequestID == requestID,
            resultState: resultState, currentState: model.callState.state)
        return showsProgress || value != .inProgress ? value : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                    if notice.isProgress {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: notice.symbol).accessibilityHidden(true)
                    }
                    Text(notice.message).fixedSize(horizontal: false, vertical: true)
                    if notice == .unconfirmed, let requestID,
                        CallCommandNotice.canCheck(
                            outcome: model.callCommandOutcome,
                            receipt: operation?.receiptResult, requestID: requestID,
                            receiptsAvailable: model.service.status?.actionReceiptsAvailable)
                    {
                        Button(L10n.render("결과 확인")) { check(requestID) }
                            .buttonStyle(RelayActionButtonStyle())
                    }
                }
                .font(.caption).foregroundStyle(notice.isFailure ? RelayStatusColor.danger : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(insets)
                .accessibilityElement(children: .contain)
            } else if let fallback {
                Text(fallback).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: model.callCommandAttempt) { _, _ in
            checkedRequestID = nil
            checkingRequestID = nil
        }
    }

    private func check(_ requestID: String) {
        guard checkingRequestID == nil else { return }
        checkingRequestID = requestID
        checkedRequestID = requestID
        Task {
            _ = await model.checkCallCommandReceipt(requestID)
            if checkingRequestID == requestID { checkingRequestID = nil }
        }
    }
}

struct DialResultLine: View {
    @ObservedObject var model: ProductPhoneModel
    let place: ProductPhoneModel.DialPlace
    var insets = EdgeInsets()

    var body: some View {
        if model.dialPlace == place { CallCommandStatusLine(model: model, insets: insets) }
    }
}

private struct AddContactButton: View {
    let model: ProductPhoneModel
    let number: String
    var body: some View {
        Button {
            model.onSamePhone { await model.addContact(number) }
        } label: {
            Label(L10n.render("연락처 추가"), systemImage: "plus")
        }.buttonStyle(RelayActionButtonStyle()).help(L10n.render("폰에서 1분 안에 도플 알림을 눌러 연락처를 저장해 주세요."))
    }
}

private struct PhoneRowMenu: View {
    @ObservedObject var model: ProductPhoneModel
    let number: String
    var body: some View {
        Button(L10n.render("전화 걸기")) { model.onSamePhone { await model.dial(number: number) } }
            .disabled(
                !model.callState.canDial || model.callActionPending
                    || PhoneRecipient.validated(number, forMessage: false) == nil)
        Button(L10n.render("문자 보내기")) { model.beginMessage(to: number) }.disabled(
            PhoneRecipient.validated(number) == nil)
        Button(L10n.render("번호 복사")) { copyPhoneNumber(number) }.disabled(number.isEmpty)
    }
}
@MainActor private func copyPhoneNumber(_ number: String) {
    NSPasteboard.relay.clearContents()
    NSPasteboard.relay.setString(number, forType: .string)
}

struct CallKeypad: View {
    @ObservedObject var model: ProductPhoneModel
    var takesKeyboard = Binding.constant(false)
    @State private var invalid = false
    let close: () -> Void
    @FocusState private var editing: Bool
    private static let digits = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"]
    private static let letters = ["", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.render("키패드")).font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(RelayActionButtonStyle()).help(L10n.render("닫기"))
                    .accessibilityLabel(L10n.render("키패드 닫기")).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, RelayMetrics.Spacing.xxxxl).padding(.top, RelayMetrics.Spacing.xxxl)
            GeometryReader { area in
                ScrollView {
                    VStack(spacing: RelayMetrics.Spacing.xxl) {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            TextField(L10n.render("전화번호"), text: $model.dialNumber)
                                .font(.system(size: RelayMetrics.Size.dialPadField, weight: .medium).monospacedDigit())
                                .textFieldStyle(.plain)
                                .multilineTextAlignment(.center).focused($editing)
                                .onSubmit { dial() }.onChange(of: model.dialNumber) { _, _ in invalid = false }
                            Button {
                                editNumber(nil)
                            } label: {
                                Image(systemName: "delete.left")
                            }
                            .buttonStyle(RelayActionButtonStyle()).disabled(model.dialNumber.isEmpty)
                            .help(L10n.render("한 글자 지우기")).accessibilityLabel(L10n.render("한 글자 지우기"))
                        }
                        .padding(.horizontal, RelayMetrics.Spacing.l).frame(height: 52)
                        .overlay {
                            RoundedRectangle(cornerRadius: RelayMetrics.Radius.card).strokeBorder(
                                Color.primary.opacity(0.3))
                        }
                        Grid(horizontalSpacing: RelayMetrics.Spacing.l, verticalSpacing: RelayMetrics.Spacing.m) {
                            ForEach(0..<4, id: \.self) { row in
                                GridRow {
                                    ForEach(0..<3, id: \.self) { column in
                                        let i = row * 3 + column
                                        let digit = Self.digits[i]
                                        Button {
                                            editNumber(digit)
                                        } label: {
                                            VStack(spacing: 0) {
                                                Text(digit).font(
                                                    .system(size: RelayMetrics.Size.dialPadDigit, weight: .regular))
                                                if !Self.letters[i].isEmpty {
                                                    Text(Self.letters[i]).font(
                                                        .system(size: RelayMetrics.Size.dialPadLetters)
                                                    ).tracking(1).foregroundStyle(.secondary)
                                                }
                                            }
                                            .frame(maxWidth: .infinity).frame(height: 56).contentShape(Rectangle())
                                        }
                                        .buttonStyle(DialButtonStyle()).accessibilityLabel(digit)
                                        .contextMenu {
                                            if digit == "0" { Button("+") { editNumber("+") } }
                                        }
                                    }
                                }
                            }
                        }
                        HStack(spacing: RelayMetrics.Spacing.l) {
                            Button {
                                dial()
                            } label: {
                                Label(L10n.render("전화 걸기"), systemImage: "phone").frame(maxWidth: .infinity).frame(
                                    height: 42)
                            }.buttonStyle(DialButtonStyle(primary: true))
                                .disabled(
                                    !model.callState.canDial || model.callActionPending || model.dialNumber.isEmpty)
                            Button {
                                model.beginMessage(to: model.dialNumber)
                            } label: {
                                Label(L10n.render("문자 보내기"), systemImage: "message").frame(maxWidth: .infinity).frame(
                                    height: 42)
                            }.buttonStyle(DialButtonStyle()).disabled(PhoneRecipient.validated(model.dialNumber) == nil)
                        }.lineLimit(1)
                        if model.canAddContact(model.dialNumber) {
                            AddContactButton(model: model, number: model.dialNumber)
                        }
                        if invalid {
                            Text(L10n.render("올바른 전화번호를 입력해 주세요.")).font(.caption).foregroundStyle(
                                RelayStatusColor.danger)
                        }
                    }
                    .disabled(!model.canEditNextDialNumber)
                    .frame(maxWidth: 288).padding(.horizontal, RelayMetrics.Spacing.xl).padding(
                        .vertical, RelayMetrics.Spacing.xxl
                    )
                    .frame(maxWidth: .infinity, minHeight: max(0, area.size.height - 24))
                }
            }
        }
        .onAppear {
            if takesKeyboard.wrappedValue {
                editing = true
                takesKeyboard.wrappedValue = false
            }
        }
    }
    private func editNumber(_ digit: String?) {
        if editing, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
            editor.string == model.dialNumber
        {
            if let digit {
                editor.insertText(digit, replacementRange: editor.selectedRange())
            } else {
                editor.deleteBackward(nil)
            }
        } else if let digit {
            model.dialNumber += digit
        } else {
            model.dialNumber = String(model.dialNumber.dropLast())
            editing = true
        }
    }

    private func dial() {
        guard let number = CallDialGrammar.normalize(model.dialNumber) else {
            invalid = true
            return
        }
        guard model.callState.canDial, !model.callActionPending else { return }
        model.onSamePhone { await model.dial(number: number) }
    }
}

private struct DialButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: RelayMetrics.Radius.card)
        configuration.label
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background(
                primary ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.16 : 0.07), in: shape
            )
            .overlay { shape.strokeBorder(Color.primary.opacity(primary ? 0 : 0.12)) }
            .contentShape(shape).opacity(!enabled ? 0.5 : configuration.isPressed ? 0.8 : 1)
    }
}
