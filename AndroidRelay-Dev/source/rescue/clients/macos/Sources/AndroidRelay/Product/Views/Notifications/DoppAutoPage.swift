import AndroidRelayCore
import EventKit
import SwiftUI

enum DoppPage: Hashable { case auto, sorted, rules }

struct DoppAutoSwitch: View {
    @ObservedObject var settings: DoppAutoSettings
    let reminders: any DoppReminderStore
    @State private var busy = false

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
        VStack(alignment: .leading, spacing: 8) {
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
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.render("알림 알아서 챙기기"))
                    Text(L10n.render("이 Mac에서만 읽어요. 약속과 마감은 미리 알림에 넣고, 나머지는 종류별로 모아 둬요.")).font(.callout)
                        .foregroundStyle(.secondary)
                }
            }.toggleStyle(.switch).disabled(busy || (issue != nil && !settings.enabled))
            if let issue { Text(issue).font(.callout).foregroundStyle(RelayStatusColor.warning) }
            if settings.accessDenied {
                HStack(spacing: 8) {
                    Text(L10n.render("미리 알림 접근을 허용하지 않아 켜지 않았어요.")).font(.callout).foregroundStyle(
                        RelayStatusColor.warning)
                    Spacer()
                    Button(L10n.render("시스템 설정 열기")) { DoppAutoSettings.openReminderPrivacy() }
                }
            }
            Text(L10n.render("iCloud 미리 알림을 쓰면 Dopp 목록이 다른 Apple 기기에도 동기화돼요."))
                .font(.caption).foregroundStyle(.secondary)
            if settings.enabled {
                DatePicker(L10n.render("오늘 챙길 것 시각"), selection: digestTime, displayedComponents: .hourAndMinute)
                Toggle(L10n.render("소리로 읽기"), isOn: $settings.speak).toggleStyle(.switch)
                Toggle(L10n.render("나를 찾으면 바로 알리기"), isOn: $settings.callNow).toggleStyle(.switch)
            }
        }
    }
}

struct DoppPhoneSwitch: View {
    @ObservedObject var settings: DoppAutoSettings
    @ObservedObject var phone: DoppPhoneSync

    var body: some View {
        if settings.enabled {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $settings.phone) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.render("폰에서도 알리기"))
                        Text(L10n.render("챙긴 일을 폰으로 보내 그 시각에 폰에서도 알려요.")).font(.callout).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.switch)
                if settings.phone && phone.peer == .old {
                    Text(L10n.render("폰 앱을 새 버전으로 올리면 폰에서도 알려요.")).font(.callout).foregroundStyle(.secondary)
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
    @State private var tick = 0
    @State private var meeting: DoppSortedNotice?
    @State private var meetAt = Date()

    static func findsMe(_ state: DoppAutoState, now: Date, calendar: Calendar, open: (String) -> Bool)
        -> [DoppSortedNotice]
    {
        let entries = Dictionary(state.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let today = state.sorted.filter { r in
            calendar.isDate(r.date, inSameDayAs: now) && r.waitsForMe(r.entry.flatMap { entries[$0] })
        }
        return DoppSortedPage.ordered(today, entries: entries, now: now, open: open)
    }

    static func level(_ e: DoppAutoEntry, record: DoppSortedNotice?, now: Date, open: (String) -> Bool) -> DoppLevel {
        if let record { return DoppLevel.of(record.facts(entry: e, open: open), now: now) }
        let due = e.outcome == .added && !e.undone && e.reminder.map(open) == true ? e.due : nil
        return DoppLevel.of(.init(kind: e.kind, due: due), now: now)
    }

    static func ordered(_ list: [DoppAutoEntry], records: [UUID: DoppSortedNotice], now: Date, open: (String) -> Bool)
        -> [DoppAutoEntry]
    {
        DoppLevel.order(
            list, now: now, level: { level($0, record: records[$0.id], now: now, open: open) }, due: \.due, date: \.date
        )
    }

    var body: some View {
        let state = agent.auto
        let calendar = Calendar.current
        let now = agent.clock()
        let store = agent.reminders
        let isOpen: (String) -> Bool = { store.status($0) == .open }
        let records = Dictionary(
            state.sorted.compactMap { r in r.entry.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        let entriesByID = Dictionary(state.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = Self.findsMe(state, now: now, calendar: calendar, open: isOpen)
        let mineHigh = mine.contains {
            DoppLevel.of($0.facts(entry: $0.entry.flatMap { entriesByID[$0] }, open: isOpen), now: now) == .high
        }
        let live = state.entries.filter { !$0.undone }
        let open = live.filter { e in
            e.outcome == .added && e.due != nil && e.reminder.map { agent.reminders.status($0) == .open } == true
        }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        let today = Self.ordered(
            open.filter { calendar.isDateInToday($0.due ?? .distantPast) }, records: records, now: now, open: isOpen)
        let later = Self.ordered(
            open.filter { !calendar.isDateInToday($0.due ?? .distantPast) } + live.filter { $0.outcome == .listed },
            records: records, now: now, open: isOpen)
        let questions = Self.ordered(
            live.filter { $0.outcome == .question && onPhone($0.source) }, records: records, now: now, open: isOpen)
        return Form {
            if !settings.enabled { Section { DoppAutoSwitch(settings: settings, reminders: agent.reminders) } }
            if !mine.isEmpty {
                Section {
                    ForEach(mine) { r in
                        DoppRecordRow(
                            agent: agent, record: r, entry: r.entry.flatMap { entriesByID[$0] },
                            collections: collections, accent: accent,
                            now: now,
                            onMeet: { record in
                                meetAt = record.relatedDue ?? now
                                meeting = record
                            }, onSeen: { record in Task { await agent.seeRecord(record.id) } })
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
            Section {
                if questions.isEmpty { Text(L10n.render("답을 기다리는 대화가 없어요")).foregroundStyle(.secondary) }
                ForEach(questions) { row($0, record: records[$0.id], now: now, open: isOpen) }
            } header: {
                Text(L10n.render("답을 기다리는 대화"))
            } footer: {
                Text(L10n.render("읽은 알림 \(state.readCount)개, 넘긴 광고 \(state.promotions)개"))
            }
            if settings.enabled { Section { DoppAutoSwitch(settings: settings, reminders: agent.reminders) } }
        }
        .formStyle(.grouped)
        .sheet(item: $meeting) { r in DoppMeetSheet(agent: agent, record: r, at: $meetAt) { meeting = nil } }
        .id(tick)
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: RunLoop.main)) { _ in
            tick &+= 1
        }
    }

    private func row(_ e: DoppAutoEntry, record: DoppSortedNotice?, now: Date, open: (String) -> Bool) -> some View {
        var details = [e.due.map { DoppAutoWords.when($0, hasTime: e.hasTime) } ?? L10n.render("날짜를 찾지 못했어요")]
        if let joined = e.joined, !joined.isEmpty { details.append(joined) }
        let who = record?.who
        return DoppRow(
            level: Self.level(e, record: record, now: now, open: open), accent: accent, package: e.package, app: e.app,
            collections: collections, title: e.title, person: who, rest: who == nil || e.sender != who ? e.sender : "",
            details: details
        ) {
            if DoppDecider.canMoveToMorning(e) {
                Button(L10n.render("오전으로 바꾸기")) { Task { await agent.morningAuto(e.id) } }
            }
            if e.outcome == .question, let due = e.due, due > Date() {
                Button(L10n.render("미리 알림에 넣기")) { Task { await agent.remindAuto(e.id) } }
            }
            Button(e.outcome == .question ? L10n.render("지우기") : L10n.render("되돌리기")) {
                Task { await agent.undoAuto(e.id) }
            }
        }
    }
}

struct DoppReminderReceipt: View {
    let text: String
    let undo: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Label(text, systemImage: "checklist").font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let undo { Button(L10n.render("되돌리기"), action: undo).buttonStyle(.borderless) }
        }
    }
}

enum DoppChatShortcut {
    static func request(_ text: String, now: Date = Date()) -> DoppChatRequest? {
        guard !text.contains("일정"), let request = DoppChatRequest.parse(text, now: now) else { return nil }
        let lower = text.lowercased()
        let onlyTell = !["미리 알림", "리마인드", "리마인더", "까먹지", "remind"].contains(where: lower.contains)
        return onlyTell && !request.when.hasTime ? nil : request
    }

    @MainActor static func add(_ request: DoppChatRequest, agent: DoppAgent) async -> (
        line: String, undo: UUID?, done: Bool
    ) {
        receipt(await agent.chatReminder(request))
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
        case .noAccess: return (L10n.render("미리 알림 접근이 꺼져 있어요. 시스템 설정에서 켜 주세요."), nil, false)
        case .noPhone: return (L10n.render("폰을 한 번 연결한 뒤 다시 시도해 주세요."), nil, false)
        case .notSaved: return (L10n.render("미리 알림에 저장하지 못했어요. 다시 시도해 주세요."), nil, false)
        }
    }
}
