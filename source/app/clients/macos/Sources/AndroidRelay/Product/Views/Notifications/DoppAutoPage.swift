import AndroidRelayCore
import Combine
import SwiftUI

enum DoppPage: Hashable { case auto, sorted, rules }

enum DoppAutoNotice: Equatable {
    case previewHidden, macOff, macNotAsked

    static func current(preview: NotificationPreviewPolicy, mac: RelayUserNotifications.AuthorizationState) -> [Self] {
        var notices: [Self] = preview == .showContent ? [] : [.previewHidden]
        switch mac {
        case .denied, .alertsDisabled: notices.append(.macOff)
        case .notDetermined: notices.append(.macNotAsked)
        case .enabled, .deliveryFailed, .unknown: break
        }
        return notices
    }

    var message: String {
        switch self {
        case .previewHidden: L10n.render("알림 미리보기에서 숨긴 내용은 Dopp가 읽지 못해요.")
        case .macOff: L10n.render("Mac 알림이 꺼져 있어서 Dopp 알림이 뜨지 않아요.")
        case .macNotAsked: L10n.render("Dopp 알림을 Mac에서 받으려면 알림을 허용해 주세요.")
        }
    }
}

struct DoppAutoSwitch: View {
    @ObservedObject var settings: DoppAutoSettings
    let reminders: any DoppReminderStore
    var collections: ProductCollections?
    @State private var busy = false
    @State private var preview: NotificationPreviewPolicy?
    @State private var mac: RelayUserNotifications.AuthorizationState?

    private var digestTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: settings.digestMinute / 60, minute: settings.digestMinute % 60, second: 0, of: Date()
                ) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                settings.digestMinute = (parts.hour ?? 8) * 60 + (parts.minute ?? 30)
            })
    }

    var body: some View {
        let issue = DoppSummaryMethod.deviceIssue
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Toggle(
                isOn: Binding(
                    get: { settings.enabled },
                    set: { on in
                        busy = true
                        Task {
                            await settings.turn(on, store: reminders)
                            busy = false
                        }
                    })
            ) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(L10n.render("알림 알아서 챙기기"))
                    Text(L10n.render("이 Mac에서만 읽어요. 약속과 마감은 미리 알림에 넣고, 나머지는 종류별로 모아 둬요.")).font(.caption)
                        .foregroundStyle(.secondary)
                    Text(L10n.render("iCloud 미리 알림을 쓰면 Dopp 목록이 다른 Apple 기기에도 동기화돼요.")).font(.caption).foregroundStyle(
                        .secondary)
                }
            }.settingsSwitch().disabled(busy || (issue != nil && !settings.enabled))
            if let issue {
                Text(DoppNoticeFailure.model.message(issue)).font(.callout).foregroundStyle(RelayStatusColor.warning)
            }
            if !reminders.authorized && (settings.enabled || settings.accessDenied) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(DoppNoticeFailure.access.message(L10n.render("미리 알림 접근이 꺼져 있어요. 시스템 설정에서 켜 주세요."))).font(
                        .callout
                    ).foregroundStyle(RelayStatusColor.warning)
                    Spacer()
                    Button(L10n.render("시스템 설정 열기")) { DoppAutoSettings.openReminderPrivacy() }
                }
            }
            if settings.enabled, let collections {
                ForEach(
                    DoppAutoNotice.current(
                        preview: preview ?? collections.defaultPreviewPolicy,
                        mac: mac ?? collections.macNotificationHealth), id: \.self
                ) { notice in
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Text(notice.message).font(.callout).foregroundStyle(RelayStatusColor.warning)
                        Spacer()
                        action(notice, collections: collections).buttonStyle(RelayActionButtonStyle())
                    }
                }
            }
            if settings.enabled {
                Divider()
                DoppRingRows(settings: settings)
                Divider()
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(L10n.render("하루 요약")).accessibilityHidden(true)
                    Spacer()
                    if settings.digest {
                        DatePicker(L10n.render("하루 요약 시각"), selection: digestTime, displayedComponents: .hourAndMinute)
                            .labelsHidden().fixedSize()
                    }
                    Toggle(L10n.render("하루 요약"), isOn: $settings.digest).labelsHidden().settingsSwitch()
                }
                Divider()
                Toggle(L10n.render("소리로 읽기"), isOn: $settings.speak).settingsSwitch()
                Divider()
                Toggle(L10n.render("나를 찾으면 바로 알리기"), isOn: $settings.callNow).settingsSwitch()
            }
        }
        .onReceive(collections?.$macNotificationHealth ?? Empty().eraseToAnyPublisher()) { mac = $0 }
        .onReceive(collections?.previewPolicyChanges ?? Empty().eraseToAnyPublisher()) { _ in
            preview = collections?.defaultPreviewPolicy
        }
    }

    @ViewBuilder private func action(_ notice: DoppAutoNotice, collections: ProductCollections) -> some View {
        switch notice {
        case .previewHidden:
            Button(L10n.render("받은 내용 표시로 바꾸기")) {
                collections.setDefaultPreviewPolicy(.showContent)
                preview = .showContent
            }
        case .macOff:
            Button(L10n.render("시스템 설정 열기")) { NotificationHealthNotice.openSystemSettings() }
        case .macNotAsked:
            Button(L10n.render("알림 허용")) { Task { await collections.allowMacNotifications() } }
        }
    }
}

struct DoppRingRows: View {
    @ObservedObject var settings: DoppAutoSettings

    static func summary(_ chosen: Set<DoppRingChoice>, order: [DoppRingChoice]) -> String {
        let picked = order.filter(chosen.contains)
        return picked.isEmpty ? L10n.render("정각") : picked.map(\.title).joined(separator: ", ")
    }

    private func menu(_ title: String, order: [DoppRingChoice], value: Binding<Set<DoppRingChoice>>) -> some View {
        LabeledContent(title) {
            Menu {
                ForEach(order, id: \.self) { choice in
                    Toggle(
                        choice.title,
                        isOn: Binding(
                            get: { value.wrappedValue.contains(choice) },
                            set: { on in
                                if on { value.wrappedValue.insert(choice) } else { value.wrappedValue.remove(choice) }
                            }))
                }
            } label: {
                RelayPopUpLabel(value: Self.summary(value.wrappedValue, order: order))
            }.relayPopUpMenu()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            menu(L10n.render("약속 전에 알리기"), order: DoppRingChoice.appointmentChoices, value: $settings.appointmentRings)
            Divider()
            menu(L10n.render("마감 전에 알리기"), order: DoppRingChoice.deadlineChoices, value: $settings.deadlineRings)
            Divider()
            LabeledContent(L10n.render("알림 방식")) {
                Picker(L10n.render("알림 방식"), selection: $settings.macSound) {
                    Text(L10n.render("소리")).tag(true)
                    Text(L10n.render("무음")).tag(false)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
        }
    }
}

struct DoppTravelMenu: View {
    let travel: Int?
    let last: Int?
    let choose: (Int) -> Void
    @State private var typing = false
    @State private var typed = ""

    static func choices(last: Int?) -> [Int] {
        guard let last, last > 0 else { return DoppRings.travelChoices }
        return [last] + DoppRings.travelChoices.filter { $0 != last }
    }

    var body: some View {
        Menu {
            Button(L10n.render("안 정함")) { choose(0) }
            Divider()
            ForEach(Self.choices(last: last), id: \.self) { minutes in
                Button(DoppRings.travelTitle(minutes)) { choose(minutes) }
            }
            Divider()
            Button(L10n.render("직접 입력")) {
                typed = travel.map(String.init) ?? ""
                typing = true
            }
        } label: {
            WorkspaceMenuLabel(
                title: travel.map { L10n.render("가는 데 \(DoppRings.travelTitle($0))") } ?? L10n.render("가는 데 걸리는 시간"))
        }
        .menuStyle(.button).menuIndicator(.hidden).fixedSize()
        .sheet(isPresented: $typing) {
            DoppTravelSheet(
                minutes: $typed,
                done: { value in
                    typing = false
                    if let value { choose(value) }
                })
        }
    }
}

struct DoppTravelSheet: View {
    @Binding var minutes: String
    let done: (Int?) -> Void

    private var value: Int? {
        Int(minutes.trimmingCharacters(in: .whitespaces)).flatMap { (1...1440).contains($0) ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(L10n.render("가는 데 걸리는 시간")).font(.headline)
            HStack {
                TextField(L10n.render("분"), text: $minutes).frame(width: 80).onSubmit { if let value { done(value) } }
                Text(L10n.render("분"))
            }
            HStack {
                Spacer()
                Button(L10n.render("취소")) { done(nil) }.relayCancelAction()
                Button(L10n.render("저장")) { done(value) }.relayDefaultAction().disabled(value == nil)
            }
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(width: 280)
        .staysWhenChanged(minutes)
    }
}

struct DoppPhoneSwitch: View {
    @ObservedObject var settings: DoppAutoSettings
    @ObservedObject var phone: DoppPhoneSync

    var body: some View {
        if settings.enabled {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                Toggle(isOn: $settings.phone) {
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                        Text(L10n.render("폰에서도 알리기"))
                        Text(L10n.render("챙긴 일과 앱 설정을 폰에 보내요. 미리 알림은 폰에서도 울려요.")).font(.caption).foregroundStyle(
                            .secondary)
                    }
                }.settingsSwitch()
                if settings.phone && phone.peer == .old {
                    Text(L10n.render("폰 앱을 새 버전으로 올리면 폰에서도 알려요.")).font(.caption).foregroundStyle(.secondary)
                }
                if phone.silent {
                    Text(L10n.render("폰 알림이 꺼져 있어서 미리 알림이 울리지 않아요. 폰의 Dopp 알림에서 켜 주세요.")).font(.callout)
                        .foregroundStyle(RelayStatusColor.warning).fixedSize(horizontal: false, vertical: true)
                        .task {
                            while !Task.isCancelled {
                                phone.nudge()
                                try? await Task.sleep(for: .seconds(15))
                            }
                        }
                }
            }
        }
    }
}

struct DoppAutoPage: View {
    @ObservedObject var agent: DoppAgent
    @ObservedObject var settings: DoppAutoSettings
    let onPhone: (String) -> Bool
    let collections: ProductCollections
    var accent: ProductAccentColor = .blue
    @State private var choosing: DoppTimeChoice?
    @State private var meetAt = Date()
    @State private var switchOnTop: Bool?

    static func findsMe(_ state: DoppAutoState, now: Date, calendar: Calendar, open: (String) -> Bool)
        -> [DoppSortedNotice]
    {
        let entries = Dictionary(state.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let today = state.visibleSorted.filter { r in
            calendar.isDate(r.date, inSameDayAs: now)
                && r.waitsForMe(r.entry.flatMap { entries[$0] }, memory: state.memory)
        }
        return DoppSortedPage.ordered(today, entries: entries, memory: state.memory, now: now, open: open)
    }

    var body: some View {
        let (state, alarms) = agent.auto.scheduled(agent.reminders.time)
        let calendar = agent.calendar
        let now = agent.clock()
        let isOpen: (String) -> Bool = { alarms[$0] != nil }
        let records = Dictionary(
            state.visibleSorted.compactMap { r in r.entry.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        let entriesByID = Dictionary(state.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = Self.findsMe(state, now: now, calendar: calendar, open: isOpen)
        let mineHigh = mine.contains {
            DoppLevel.of(
                $0.facts(entry: $0.entry.flatMap { entriesByID[$0] }, memory: state.memory, open: isOpen), now: now)
                == .high
        }
        let live = state.visibleEntries
        let scheduled = live.filter { e in
            e.outcome == .listed || (e.outcome == .added && e.reminder.map(isOpen) == true)
        }
        let byDay = Dictionary(grouping: scheduled) {
            calendar.compare($0.due ?? .distantFuture, to: now, toGranularity: .day)
        }
        func ordered(_ list: [DoppAutoEntry]) -> [DoppAutoEntry] {
            let facts = Dictionary(
                uniqueKeysWithValues: list.map {
                    ($0.id, $0.facts(record: records[$0.id], memory: state.memory, open: isOpen))
                })
            return DoppLevel.order(
                list, now: now, level: { e in facts[e.id].map { DoppLevel.of($0, now: now) } ?? .low },
                due: \.due, weight: { facts[$0.id]?.effectiveWeight ?? 0 }, date: \.date)
        }
        let today = ordered(byDay[.orderedSame] ?? [])
        let past = ordered(byDay[.orderedAscending] ?? [])
        let later = ordered(byDay[.orderedDescending] ?? [])
        let questions = ordered(live.filter { $0.outcome == .question && onPhone($0.source) })
        let onTop = switchOnTop ?? !settings.enabled
        return Form {
            if onTop {
                Section { DoppAutoSwitch(settings: settings, reminders: agent.reminders, collections: collections) }
            }
            if !mine.isEmpty {
                Section {
                    ForEach(mine) { r in
                        DoppRecordRow(
                            agent: agent, record: r, entry: r.entry.flatMap { entriesByID[$0] },
                            collections: collections, accent: accent,
                            now: now, onMeet: { choose(.meet($0)) }, onTime: { choose(.remind($0)) },
                            onSeen: { record in Task { await agent.seeRecord(record.id) } })
                    }
                } header: {
                    Text(verbatim: L10n.render("나를 찾는 것") + " " + String(mine.count))
                        .foregroundStyle(mineHigh ? AnyShapeStyle(DoppColors.high) : AnyShapeStyle(.secondary))
                }
            }
            Section(L10n.render("오늘")) {
                if today.isEmpty { Text(L10n.render("오늘 챙길 일이 없어요")).foregroundStyle(.secondary) }
                ForEach(today) { row($0, record: records[$0.id], now: now, open: isOpen) }
            }
            Section(L10n.render("다가오는 일")) {
                if later.isEmpty { Text(L10n.render("다가오는 일이 없어요")).foregroundStyle(.secondary) }
                ForEach(later) { row($0, record: records[$0.id], now: now, open: isOpen) }
            }
            if !past.isEmpty {
                Section(L10n.render("지난 일")) {
                    ForEach(past) { row($0, record: records[$0.id], now: now, open: isOpen) }
                }
            }
            Section {
                if questions.isEmpty { Text(L10n.render("답을 기다리는 대화가 없어요")).foregroundStyle(.secondary) }
                ForEach(questions) { row($0, record: records[$0.id], now: now, open: isOpen) }
            } header: {
                Text(L10n.render("답을 기다리는 대화"))
            }
            if !onTop {
                Section {}
                Section { DoppAutoSwitch(settings: settings, reminders: agent.reminders, collections: collections) }
            }
        }
        .formStyle(.grouped)
        .onAppear { switchOnTop = !settings.enabled }
        .sheet(item: $choosing) { choice in DoppMeetSheet(agent: agent, choice: choice, at: $meetAt) { choosing = nil }
        }
        .modifier(DoppReveal(agent: agent))
    }

    private func choose(_ choice: DoppTimeChoice) {
        meetAt = choice.start(now: agent.clock())
        choosing = choice
    }

    private func row(_ e: DoppAutoEntry, record: DoppSortedNotice?, now: Date, open: (String) -> Bool) -> some View {
        var details = [String]()
        if let due = e.due {
            details.append(DoppAutoWords.when(due, hasTime: e.hasTime))
        } else if e.outcome != .question {
            details.append(L10n.render("날짜를 찾지 못했어요"))
        }
        if e.outcome == .listed { details.append(L10n.render("미리 알림 없음")) }
        if let joined = e.joined, !joined.isEmpty { details.append(joined) }
        let who = record?.displayWho(in: agent.auto.memory)
        let leaves =
            e.outcome == .added && e.hasTime && DoppRings.appointmentLike(e.kind)
            && e.package != DoppDecider.chatPackage
            && (e.due ?? .distantPast) > now
        let row = DoppRow(
            level: DoppLevel.of(e.facts(record: record, memory: agent.auto.memory, open: open), now: now),
            accent: accent, package: e.package, app: e.app, profile: e.profile, isCurrent: e.isCurrent,
            collections: collections, title: e.title, person: who, rest: e.sender, details: details
        ) {
            if let other = DoppDecider.otherHalf(e, now: now, calendar: agent.calendar) {
                Button(
                    agent.calendar.component(.hour, from: other) < 12 ? L10n.render("오전으로 바꾸기") : L10n.render("오후로 바꾸기")
                ) {
                    Task { await agent.turnAuto(e.id) }
                }
            }
            if e.canRemind(at: now) {
                Button(L10n.render("미리 알림 추가"), systemImage: "plus") { Task { await agent.remindAuto(e.id) } }
            } else if e.takesTime {
                Button(L10n.render("미리 알림 추가"), systemImage: "plus") { choose(.remind(e)) }
            }
            if leaves {
                DoppTravelMenu(travel: e.travel, last: agent.auto.lastTravel) { minutes in
                    Task { await agent.setTravel(e.id, minutes: minutes) }
                }
            }
            Button(L10n.render(e.outcome.undoTitle)) { Task { await agent.undoAuto(e.id) } }
        }
        return row.contextMenu {
            if let record { DoppRecordMenu(agent: agent, record: record, collections: collections) }
        }
        .background { if agent.openNotice == e.id { FoundRowMark() } }
        .id(e.id)
    }
}

struct DoppReveal: ViewModifier {
    @ObservedObject var agent: DoppAgent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.task(id: agent.openNotice) {
                guard let id = agent.openNotice else { return }
                await Task.yield()
                proxy.scrollTo(id, anchor: .center)
                guard (try? await Task.sleep(for: .seconds(2))) != nil, agent.openNotice == id else { return }
                withAnimation(reduceMotion ? nil : .default) { agent.openNotice = nil }
            }
        }
    }
}

struct DoppReminderReceipt: View {
    let text: String
    let undo: (() -> Void)?

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Label(text, systemImage: "checklist").font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let undo { Button(L10n.render("되돌리기"), action: undo).buttonStyle(RelayActionButtonStyle()) }
        }
    }
}

enum DoppChatShortcut {
    static func request(_ text: String, now: Date = Date()) -> DoppChatRequest? {
        let lower = text.lowercased()
        let reminder = #"(?:미리\s*알림|리마인드|리마인더)"#
        let edit =
            reminder
            + #".*(?:지워|지우|삭제|취소|바꿔|변경|옮겨|수정)|\b(?:delete|remove|cancel|move|change|edit|reschedule)\b.*\breminders?\b"#
        let status = reminder + #"[이가은는]?\s*(?:(?:설정|등록|추가)\s*(?:돼|되|됐|해\s*(?:놨|뒀))|있|없)"#
        if lower.range(of: DoppChatRequest.addition, options: .regularExpression) == nil,
            lower.range(of: edit, options: .regularExpression) != nil
                || lower.range(of: status, options: .regularExpression) != nil
        {
            return nil
        }
        guard let request = DoppChatRequest.parse(text, now: now) else { return nil }
        let onlyTell = !["미리 알림", "리마인드", "리마인더", "까먹지", "remind"].contains(where: lower.contains)
        return onlyTell && (text.contains("일정") || !request.when.hasTime) ? nil : request
    }

    @MainActor static func add(_ request: DoppChatRequest, agent: DoppAgent) async -> (
        line: String, undo: UUID?, done: Bool
    ) {
        receipt(await agent.chatReminder(request))
    }

    @MainActor static func undo(_ id: UUID, agent: DoppAgent?) async -> (text: String, id: UUID?) {
        guard let agent else { return (receipt(.noPhone).line, id) }
        if await agent.undoAuto(id) { return (L10n.render("미리 알림을 되돌렸어요."), nil) }
        return (
            agent.book == nil
                ? receipt(.noPhone).line
                : agent.deliveryIssue ?? DoppNoticeFailure.remove.message(DoppAgent.undoFailure), id
        )
    }

    static func receipt(_ result: DoppChatResult, calendar: Calendar = .current) -> (
        line: String, undo: UUID?, done: Bool
    ) {
        func stamp(_ e: DoppAutoEntry) -> String {
            e.title + (e.due.map { ", " + DoppAutoWords.when($0, hasTime: e.hasTime, calendar: calendar) } ?? "")
        }
        switch result {
        case .added(let made): return (stamp(made), made.id, true)
        case .existing(let there): return (L10n.render("이미 있어요: \(stamp(there))"), nil, true)
        case .noAccess:
            return (DoppNoticeFailure.access.message(L10n.render("미리 알림 접근이 꺼져 있어요. 시스템 설정에서 켜 주세요.")), nil, false)
        case .noPhone: return (DoppNoticeFailure.noPhone.message(L10n.render("폰을 한 번 연결한 뒤 다시 시도해 주세요.")), nil, false)
        case .notSaved: return (DoppNoticeFailure.add.message(L10n.render("미리 알림에 저장하지 못했어요. 다시 시도해 주세요.")), nil, false)
        }
    }
}
