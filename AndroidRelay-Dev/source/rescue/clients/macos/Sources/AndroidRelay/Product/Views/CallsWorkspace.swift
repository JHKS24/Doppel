import AndroidRelayCore
import AppKit
import SwiftUI

struct CallsWorkspace: View {
    @ObservedObject var bluetooth: BluetoothCallController
    @ObservedObject var model: ProductPhoneModel
    @ObservedObject var service: ProductService
    var root: ProductRoot? = nil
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
    @ObservedObject private var navigation = ShellNavigation.shared
    @State private var search = ""
    @State private var keypadChoice: Bool?
    private var keypad: Bool { keypadChoice ?? (toolbarWidth >= 720 && selection == nil && !showingContacts) }
    @State private var searchPopover = false
    @State private var audioSettings = false
    @State private var kind: RecentGroup.Kind?
    @State private var category = ContactListCategory.all
    @State private var selection: String?

    var body: some View {
        CommunicationsGate(
            service: service, feature: .calls, pairings: root?.pairings,
            hasCachedContent: !model.calls.isEmpty || !model.contacts.isEmpty
        ) {
            VStack(spacing: 0) {
                CallAudioHealthNotice(
                    bluetooth: bluetooth, service: service,
                    openPhoneBluetoothSettings: openPhoneBluetoothSettings)
                if let readiness {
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
                }
                if !keypad || model.callState.isRinging || model.callState.state == .active {
                    CallCommandStatusLine(
                        model: model,
                        insets: EdgeInsets(
                            top: RelayMetrics.Spacing.xs,
                            leading: RelayMetrics.Spacing.xl, bottom: RelayMetrics.Spacing.xs,
                            trailing: RelayMetrics.Spacing.xl))
                }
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
                    }.padding(.horizontal, 16).padding(.vertical, 8)
                }
                directory
            }
        }.navigationTitle(L10n.render("전화"))
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                toolbarWidth = $0
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: availableWidth >= 640 ? 12 : 6) {
                        if availableWidth >= 528 { Text(L10n.render("전화")).font(.headline) }
                        RelayViewChoice(
                            title: L10n.render("전화 목록"), choices: ["recent", "contacts"], selection: $callsTab
                        ) {
                            $0 == "recent" ? L10n.render("최근 기록") : L10n.render("연락처")
                        }
                        if !showingContacts { kindPicker }
                    }.padding(.leading, availableWidth >= 680 ? 20 : 4)
                }.productToolbarBackground()
                if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
                ToolbarItem {
                    HStack(spacing: availableWidth >= 640 ? 10 : 4) {
                        callActions
                        if availableWidth >= 508 {
                            ToolbarSearchField(text: $search, prompt: L10n.render("이름 또는 전화번호"))
                                .frame(width: availableWidth >= 750 ? 228 : availableWidth >= 596 ? 152 : 126)
                        } else {
                            Button {
                                searchPopover.toggle()
                            } label: {
                                Image(systemName: "magnifyingglass").frame(width: 28, height: 28)
                                    .background(
                                        search.isEmpty ? Color.clear : Color.accentColor.opacity(0.2),
                                        in: RoundedRectangle(cornerRadius: 7))
                            }.help(L10n.render("이름 또는 전화번호")).popover(isPresented: $searchPopover) {
                                ToolbarSearchField(text: $search, prompt: L10n.render("이름 또는 전화번호")).frame(width: 220)
                                    .padding(12)
                            }
                        }
                    }.buttonStyle(.plain).padding(.trailing, availableWidth >= 680 ? 24 : 4)
                }.productToolbarBackground()
            }
            .onChange(of: showingContacts) { _, _ in
                selection = nil
                keypadChoice = nil
                search = ""
            }
            .onChange(of: service.identityEpoch) { _, _ in
                selection = nil
                keypadChoice = nil
                search = ""
                model.contactEditorHint = nil
            }
            .onDisappear { model.contactEditorHint = nil }
            .onChange(of: kind) { _, _ in selection = nil }
            .onChange(of: category) { _, _ in selection = nil }
            .task(id: showingContacts) {
                if showingContacts { await model.refreshContacts() }
                guard !Task.isCancelled else { return }
                await model.refreshCalls()
                guard !Task.isCancelled && !showingContacts else { return }
                await model.refreshContacts()
                if !Task.isCancelled, service.allows(.messages) { await model.refreshMessages(includeHistory: false) }
            }
    }

    private var availableWidth: CGFloat { toolbarWidth - (navigation.sidebarVisible ? 0 : 180) }

    private var kindPicker: some View {
        Button {
            let options: [RecentGroup.Kind?] = [
                nil, .call(.incoming), .call(.outgoing), .call(.missed), .call(.rejected), .received, .sent,
            ]
            ChoicePopUpMenu.popUp(
                options.map { option in
                    .init(title: option?.title ?? L10n.render("전체"), checked: kind == option) { kind = option }
                })
        } label: {
            HStack(spacing: 10) {
                Text(kind?.title ?? L10n.render("전체"))
                Image(systemName: "arrowtriangle.down.fill").font(.system(size: 8)).foregroundStyle(.secondary)
            }.frame(minWidth: 54).contentShape(Rectangle())
        }
        .buttonStyle(RelayActionButtonStyle()).fixedSize()
        .help(L10n.render("기록 종류")).accessibilityLabel(L10n.render("기록 종류"))
        .accessibilityValue(kind?.title ?? L10n.render("전체"))
    }

    @ViewBuilder private var callActions: some View {
        Button {
            keypadChoice = !keypad
            if keypadChoice == true { selection = nil }
        } label: {
            Image(systemName: "circle.grid.3x3").frame(width: 28, height: 28)
                .background(
                    keypad ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(keypad ? .isSelected : [])
        .help(model.canEditNextDialNumber ? L10n.render("키패드") : L10n.render("통화 중 키패드는 폰에서 사용해 주세요"))
        .accessibilityLabel(L10n.render("키패드"))
        .disabled(!model.canEditNextDialNumber)
        Button {
            audioSettings.toggle()
        } label: {
            Image(systemName: "headphones").frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .help(L10n.render("Mac 통화 설정")).accessibilityLabel(L10n.render("Mac 통화 설정"))
        .popover(isPresented: $audioSettings) {
            CallAudioSettings(
                bluetooth: bluetooth, listen: model.overlayPreferences, root: root, service: service,
                openPhoneBluetoothSettings: openPhoneBluetoothSettings)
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

    private var directory: some View {
        let records = model.recentRecords(
            includeMessages: service.allows(.messages) && service.status?.messagesReady == true)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows: [RecentGroup] =
            showingContacts
            ? []
            : (kind == nil && query.isEmpty
                ? records : records.filter { (kind == nil || $0.kind == kind) && $0.matches(query) })
        let contacts = showingContacts ? model.visibleContacts(category: category, query: search) : []
        let group = selection.flatMap { id in rows.first { $0.id == id } }
        let contact = selection.flatMap { id in contacts.first { $0.id == id } }
        let live = model.callState.isRinging || model.callState.state == .active
        return GeometryReader { bounds in
            let split = bounds.size.width >= 720
            let detail = live || keypad || group != nil || contact != nil
            HStack(spacing: 0) {
                if split || !detail {
                    Group {
                        if showingContacts { contactList(contacts) } else { recentList(rows) }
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
                            }.buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        }
                        if live {
                            callBar
                        } else if keypad {
                            CallKeypad(model: model) { keypadChoice = false }
                        } else if let contact {
                            let key = PhoneRecipient.comparisonKey(
                                contact.number, identity: contact.phoneNumberIdentity,
                                countryISO: model.phoneNumberCountryISO)
                            CallDetails(
                                model: model, root: root, name: contact.name, number: contact.number,
                                display: RecentGroup.displayNumber(
                                    contact.number, country: model.phoneNumberCountryISO),
                                records: records.filter { $0.thread == nil && !key.isEmpty && $0.key == key },
                                thread: nil
                            ).id(contact.id)
                        } else if let group {
                            CallDetails(
                                model: model, root: root, name: group.name, number: group.number,
                                display: group.displayNumber,
                                records: group.key.isEmpty
                                    ? [group] : records.filter { $0.key == group.key && $0.thread == group.thread },
                                thread: group.thread
                            ).id(group.id)
                        } else {
                            ContentUnavailableView {
                                Label(L10n.render("통화"), systemImage: "phone")
                            } description: {
                                Text(L10n.render("연락처를 고르거나 키패드에서 번호를 입력해 주세요."))
                            } actions: {
                                Button(L10n.render("키패드")) { keypadChoice = true }.disabled(
                                    !model.canEditNextDialNumber)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
            }
        }
        .onChange(of: selection) { _, id in
            if id != nil { keypadChoice = nil }
            if let id, let row = rows.first(where: { $0.id == id }), row.kind == .call(.missed) {
                model.confirmMissed(row.events.map(\.id))
            }
        }
    }

    @ViewBuilder private func recentList(_ rows: [RecentGroup]) -> some View {
        if rows.isEmpty && model.calls.isEmpty && model.callsLoadState != .loaded {
            CallListStatus(state: model.callsLoadState, contacts: false) {
                Task { await model.refreshCalls(force: true) }
            }
        } else if rows.isEmpty {
            ContentUnavailableView(
                search.isEmpty ? L10n.render("최근 기록이 없어요") : L10n.render("검색 결과가 없어요"), systemImage: "phone")
        } else {
            VStack(spacing: 0) {
                if model.callsLoadState == .failed {
                    CallListRetry(contacts: false) { Task { await model.refreshCalls(force: true) } }
                }
                RecentRecordList(rows: rows, model: model, selection: $selection)
            }
        }
    }

    private var readiness: CallReadinessNotice? {
        CallReadinessNotice.current(
            callsAllowed: service.allows(.calls), state: model.callState,
            capabilities: service.status?.callCapabilities)
    }
    private var control: CallControlAvailability {
        CallControlAvailability.current(state: model.callState, capabilities: service.status?.callCapabilities)
    }
    private func readinessLabel(_ readiness: CallReadinessNotice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
            if readiness == .checking {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: readiness.symbol).accessibilityHidden(true)
            }
            Text(readiness.message).fixedSize(horizontal: false, vertical: true)
        }.font(.caption).foregroundStyle(.secondary).accessibilityElement(children: .combine)
    }
    private var callSettings: some View {
        Button(L10n.render("통화 설정")) { SettingsNavigator.open(.calls) }.fixedSize()
    }
    private var incomingPresentation: IncomingCallPresentation {
        IncomingCallPresentation(
            route: .incoming(
                decision: bluetooth.panelConnectionDecision,
                macAvailable: bluetooth.panelMacAudioAvailable,
                phoneHasHeadset: root?.connectedExternalPhoneHeadset == true),
            callsAllowed: service.allows(.calls), controlReady: model.callState.controlReady,
            preparingAudio: model.preparingMacAudio, actionPending: model.callActionPending)
    }
    private var callBar: some View {
        VStack(spacing: 24) {
            if model.callState.isRinging || model.currentCallNumber != nil {
                ContactAvatar(
                    name: model.callState.isRinging ? ringingHeadline.title : model.currentCallDisplayName, size: 72)
            } else {
                Image(systemName: "phone.fill").font(.title).foregroundStyle(RelayStatusColor.success)
            }
            callIdentity
            callControls
        }.padding(20)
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
                        Label(incomingPresentation.route.incomingLine, systemImage: incomingPresentation.route.symbol)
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
        HStack(spacing: RelayMetrics.Spacing.m) {
            if model.preparingMacAudio { ProgressView().controlSize(.small) }
            if model.callState.isRinging {
                if !control.hidesControls {
                    Button(incomingPresentation.route.answerLabel) { Task { await model.answerIncomingCall() } }
                        .buttonStyle(.borderedProminent).disabled(!incomingPresentation.canAnswer)
                    Button(L10n.render("거절"), role: .destructive) { Task { await model.rejectIncomingCall() } }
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
                        Button(L10n.render("Mac으로 오디오 이동")) { Task { await root.moveCallAudioToMac() } }
                            .disabled(model.callActionPending)
                    }
                }
                if !control.hidesControls {
                    Button(L10n.render("통화 종료"), role: .destructive) { Task { await model.endCall() } }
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
                    Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: .calls) }
                }
            } else if model.contacts.isEmpty && model.contactsLoadState != .loaded {
                CallListStatus(state: model.contactsLoadState, contacts: true) {
                    Task { await model.refreshContacts(force: true) }
                }
            } else if contacts.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? L10n.render("표시할 연락처가 없어요") : L10n.render("검색 결과가 없어요"),
                    systemImage: "person.crop.circle")
            } else {
                if model.contactsLoadState == .failed {
                    CallListRetry(contacts: true) { Task { await model.refreshContacts(force: true) } }
                }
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
                    }.padding(.vertical, RelayMetrics.Spacing.m).contentShape(Rectangle()).tag(contact.id)
                        .contextMenu { PhoneRowMenu(model: model, number: contact.number) }
                }.listStyle(.inset)
            }
        }
    }
}

struct RecentRecordList: View {
    let rows: [RecentGroup]
    let model: ProductPhoneModel
    @Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, group in
                VStack(alignment: .leading, spacing: 0) {
                    if index == 0
                        || !Calendar.current.isDate(rows[index - 1].latest.date, inSameDayAs: group.latest.date)
                    {
                        Text(MessageDateText.day(group.latest.time)).font(.headline).foregroundStyle(
                            RelayStatusColor.supporting
                        )
                        .padding(.vertical, 8).accessibilityAddTraits(.isHeader)
                    }
                    RecentRecordRow(group: group, model: model)
                }
                .tag(group.id).listRowSeparator(.hidden)
            }
        }.listStyle(.inset)
    }
}

private struct RecentRecordRow: View {
    let group: RecentGroup
    @ObservedObject var model: ProductPhoneModel
    private var unseen: Bool {
        guard group.kind == .call(.missed), let device = model.seenDevice else { return false }
        return group.events.contains { model.seenState.unseenMissed(id: $0.id, time: $0.time, device: device) }
    }

    var body: some View {
        let color = unseen ? RelayStatusColor.danger : RelayStatusColor.supporting
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                if let arrow = group.kind.messageDirection {
                    Image(systemName: "message").font(.system(size: 15, weight: .medium))
                    Image(systemName: arrow).font(.system(size: 12, weight: .bold))
                        .foregroundStyle(group.kind == .sent ? RelayStatusColor.success : color)
                } else {
                    Image(systemName: group.kind.symbol).font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(group.kind == .call(.outgoing) ? RelayStatusColor.success : color)
                }
            }.frame(width: 36).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                if !group.number.isEmpty, group.name != group.number, group.name != group.displayNumber {
                    Text(group.displayNumber).font(.callout).foregroundStyle(RelayStatusColor.metadata).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(RelayFormat.time(group.latest.date)).font(.callout.weight(.medium)).monospacedDigit()
                .foregroundStyle(color).fixedSize()
        }.frame(minHeight: 44).padding(.vertical, 2).contentShape(Rectangle())
            .contextMenu {
                if !group.number.isEmpty {
                    PhoneRowMenu(model: model, number: group.number)
                    if model.canAddContact(group.number) {
                        Button(L10n.render("연락처 추가")) { Task { await model.addContact(group.number) } }
                    }
                }
            }
            .help(group.kind.title).accessibilityElement(children: .combine)
            .accessibilityLabel(
                [group.kind.title, group.title, RelayFormat.time(group.latest.date)].joined(separator: ", "))
    }
}

private struct CallDetails: View {
    @ObservedObject var model: ProductPhoneModel
    let root: ProductRoot?
    let name: String
    let number: String
    let display: String
    let records: [RecentGroup]
    let thread: String?
    @State private var reminder: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ContactAvatar(name: name, size: 72)
                Text(name == number ? display : RecentGroup.displayNumber(name, country: model.phoneNumberCountryISO))
                    .font(.title2.bold()).textSelection(.enabled)
                if !number.isEmpty && name != number && name != display {
                    Text(display).foregroundStyle(.secondary).textSelection(.enabled)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions }.fixedSize()
                    VStack(spacing: 10) { actions }
                }
                if model.canAddContact(number) { AddContactButton(model: model, number: number) }
                if let reminder { Text(reminder).font(.callout).foregroundStyle(RelayStatusColor.supporting) }
                if !records.isEmpty {
                    HStack {
                        Text(L10n.render("최근 기록")).font(.headline)
                        Spacer()
                        if PhoneRecipient.validated(number, forMessage: false) != nil {
                            Menu {
                                ForEach([10, 30, 60], id: \.self) { minutes in
                                    Button(L10n.render("\(minutes)분 후")) { schedule(minutes) }
                                }
                            } label: {
                                Label(L10n.render("다시 알림"), systemImage: "clock.badge.checkmark")
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    }.padding(.top, 14)
                    LazyVStack(spacing: 0) {
                        ForEach(records) { group in
                            ForEach(group.events) { event in
                                HStack(spacing: 8) {
                                    Text(group.kind.title).foregroundStyle(
                                        group.kind == .call(.missed) ? RelayStatusColor.danger : Color.primary)
                                    Spacer(minLength: 4)
                                    if let seconds = event.seconds, seconds > 0 {
                                        Text(RelayFormat.duration(TimeInterval(seconds))).monospacedDigit()
                                    }
                                    Text(RelayFormat.dayAndTime(event.date)).foregroundStyle(.secondary)
                                }.font(.callout).padding(.horizontal, 14).frame(minHeight: 42)
                                if group.id != records.last?.id || event.id != group.events.last?.id {
                                    Divider().padding(.horizontal, 14)
                                }
                            }
                        }
                    }.background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                }
            }.padding(.horizontal, 24).padding(.vertical, 36)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var actions: some View {
        if PhoneRecipient.validated(number, forMessage: false) != nil {
            Button {
                Task { await model.dial(number: number) }
            } label: {
                Label(L10n.render("전화 걸기"), systemImage: "phone")
            }.buttonStyle(.borderedProminent)
                .disabled(model.callState.dialReady != true || model.callActionPending)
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

    private func schedule(_ minutes: Int) {
        guard let root else { return }
        Task {
            let scheduled = await root.localStatusNotifications.remindToCall(name, minutes: minutes)
            reminder = scheduled ? L10n.render("다시 알림을 예약했어요") : L10n.render("통화 알림을 예약하지 못했어요. 알림 설정을 확인해 주세요.")
            try? await Task.sleep(for: .seconds(4))
            reminder = nil
        }
    }
}

struct CallCommandStatusLine: View {
    @ObservedObject var model: ProductPhoneModel
    var insets = EdgeInsets()
    var showsProgress = true
    @State private var resultState: ProductCallState.State?
    @State private var checkedRequestID: String?
    @State private var checkingRequestID: String?

    private var requestID: String? { model.callCommandRequestID }
    private var operation: ProductPhoneModel.CallCommandOperation? { requestID.flatMap { model.callCommands[$0] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = CallCommandNotice.visible(
                model.callCommandOutcome, receipt: operation?.receiptResult,
                action: operation?.action, pending: model.callActionPending,
                checking: requestID != nil && checkingRequestID == requestID,
                checkedByUser: requestID != nil && checkedRequestID == requestID,
                resultState: resultState, currentState: model.callState.state),
                showsProgress || notice != .inProgress
            {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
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
                            .buttonStyle(.link).font(.caption)
                    }
                }
                .font(.caption).foregroundStyle(notice.isFailure ? RelayStatusColor.danger : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(insets)
                .accessibilityElement(children: .contain)
            }
        }
        .onAppear {
            guard resultState == nil, model.callCommandOutcome.isTerminal, let seen = model.callCommandResultSeen,
                seen.attempt == model.callCommandAttempt
            else { return }
            resultState = seen.state
        }
        .onChange(of: model.callCommandOutcome) { _, outcome in
            resultState = outcome.isTerminal ? model.callState.state : nil
            rememberResultState()
        }
        .onChange(of: model.callCommandAttempt) { _, _ in
            resultState = model.callCommandOutcome.isTerminal ? model.callState.state : nil
            rememberResultState()
        }
    }

    private func rememberResultState() {
        guard let resultState else { return }
        model.callCommandResultSeen = (model.callCommandAttempt, resultState)
    }

    private func check(_ requestID: String) {
        guard checkingRequestID == nil else { return }
        checkingRequestID = requestID
        checkedRequestID = requestID
        Task {
            _ = await model.checkCallCommandReceipt(requestID)
            if checkingRequestID == requestID { checkingRequestID = nil }
            if resultState == nil, model.callCommandOutcome.isTerminal { resultState = model.callState.state }
            rememberResultState()
        }
    }
}

private struct AddContactButton: View {
    let model: ProductPhoneModel
    let number: String
    var body: some View {
        Button {
            Task { await model.addContact(number) }
        } label: {
            Label(L10n.render("연락처 추가"), systemImage: "person.badge.plus")
        }.buttonStyle(.borderless).help(L10n.render("폰에서 도플 알림을 눌러 연락처를 저장해 주세요."))
    }
}

private struct PhoneRowMenu: View {
    @ObservedObject var model: ProductPhoneModel
    let number: String
    var body: some View {
        Button(L10n.render("전화 걸기")) { Task { await model.dial(number: number) } }
            .disabled(
                model.callState.dialReady != true || model.callActionPending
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
    @State private var confirm = false
    @State private var confirmedNumber = ""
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
            }.padding(.horizontal, 32).padding(.top, 24)
            GeometryReader { area in
                ScrollView {
                    VStack(spacing: 20) {
                        HStack(spacing: 8) {
                            TextField(L10n.render("전화번호"), text: $model.dialNumber)
                                .font(.system(size: 24, weight: .medium).monospacedDigit()).textFieldStyle(.plain)
                                .multilineTextAlignment(.center).focused($editing)
                                .onSubmit { verifyNumber() }.onChange(of: model.dialNumber) { _, _ in invalid = false }
                            Button {
                                model.dialNumber = String(model.dialNumber.dropLast())
                                editing = true
                            } label: {
                                Image(systemName: "delete.left")
                            }
                            .buttonStyle(RelayActionButtonStyle()).disabled(model.dialNumber.isEmpty)
                            .help(L10n.render("한 글자 지우기")).accessibilityLabel(L10n.render("한 글자 지우기"))
                        }
                        .padding(.horizontal, 10).frame(height: 52)
                        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.3)) }
                        Grid(horizontalSpacing: 12, verticalSpacing: 8) {
                            ForEach(0..<4, id: \.self) { row in
                                GridRow {
                                    ForEach(0..<3, id: \.self) { column in
                                        let i = row * 3 + column
                                        let digit = Self.digits[i]
                                        Button {
                                            model.dialNumber += digit
                                        } label: {
                                            VStack(spacing: 0) {
                                                Text(digit).font(.system(size: 22, weight: .regular))
                                                if !Self.letters[i].isEmpty {
                                                    Text(Self.letters[i]).font(.system(size: 10)).tracking(1)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .frame(maxWidth: .infinity).frame(height: 56).contentShape(Rectangle())
                                        }
                                        .buttonStyle(DialButtonStyle()).accessibilityLabel(digit)
                                        .contextMenu {
                                            if digit == "0" { Button("+") { model.dialNumber += "+" } }
                                        }
                                    }
                                }
                            }
                        }
                        HStack(spacing: 12) {
                            Button {
                                verifyNumber()
                            } label: {
                                Label(L10n.render("전화 걸기"), systemImage: "phone").frame(maxWidth: .infinity).frame(
                                    height: 42)
                            }.buttonStyle(DialButtonStyle(primary: true))
                                .disabled(
                                    model.callState.dialReady != true || model.callActionPending
                                        || model.dialNumber.isEmpty)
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
                        CallCommandStatusLine(model: model)
                    }
                    .disabled(!model.canEditNextDialNumber)
                    .frame(maxWidth: 288).padding(.horizontal, 16).padding(.vertical, 20)
                    .frame(maxWidth: .infinity, minHeight: max(0, area.size.height - 24))
                }
            }
        }
        .onAppear { editing = true }
        .confirmationDialog(L10n.render("\(confirmedNumber)로 전화할까요?"), isPresented: $confirm, titleVisibility: .visible)
        {
            Button(L10n.render("전화 걸기")) { Task { await model.dial(number: confirmedNumber) } }
            Button(L10n.render("취소"), role: .cancel) {}
        }
    }
    private func verifyNumber() {
        guard let number = PhoneRecipient.validated(model.dialNumber, forMessage: false) else {
            invalid = true
            return
        }
        guard model.callState.dialReady == true, !model.callActionPending else { return }
        confirmedNumber = number
        confirm = true
    }
}

private struct DialButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        configuration.label
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background(
                primary ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.16 : 0.07), in: shape
            )
            .overlay { shape.strokeBorder(Color.primary.opacity(primary ? 0 : 0.12)) }
            .contentShape(shape).opacity(!enabled ? 0.5 : configuration.isPressed ? 0.8 : 1)
    }
}
