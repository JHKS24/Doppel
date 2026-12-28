import AndroidRelayCore
import SwiftUI

struct DoppSortedPage: View {
    @ObservedObject var agent: DoppAgent
    @ObservedObject var settings: DoppAutoSettings
    let collections: ProductCollections
    var accent: ProductAccentColor = .blue
    let week: Bool
    @State private var whole: Set<DoppGroup> = []
    @State private var showMine = false
    @State private var choosing: DoppTimeChoice?
    @State private var meetAt = Date()
    @State private var offered = false

    static let shown = 8

    static func did(_ e: DoppAutoEntry?) -> String? {
        guard let e, !e.undone else { return nil }
        switch e.outcome {
        case .added: return L10n.render("미리 알림에 추가됨")
        case .moved: return L10n.render("시각 변경됨")
        case .completed: return L10n.render("완료됨")
        case .listed: return L10n.render("미리 알림 없음")
        case .question: return nil
        }
    }

    static func grouped(
        _ records: [DoppSortedNotice], entries: [UUID: DoppAutoEntry] = [:], memory: DoppMemory = DoppMemory(),
        now: Date = Date(),
        open: (String) -> Bool = { _ in true }
    ) -> [(DoppGroup, [DoppSortedNotice])] {
        let by = Dictionary(grouping: records) { DoppGroup($0.kind) }
        return DoppGroup.allCases.compactMap { g in
            by[g].map { (g, ordered($0, entries: entries, memory: memory, now: now, open: open)) }
        }
    }

    static func ordered(
        _ records: [DoppSortedNotice], entries: [UUID: DoppAutoEntry], memory: DoppMemory, now: Date,
        open: (String) -> Bool
    )
        -> [DoppSortedNotice]
    {
        let facts = Dictionary(
            records.map { r in (r.id, r.facts(entry: r.entry.flatMap { entries[$0] }, memory: memory, open: open)) },
            uniquingKeysWith: { a, _ in a })
        return DoppLevel.order(
            records, now: now, level: { r in facts[r.id].map { DoppLevel.of($0, now: now) } ?? .low },
            due: { facts[$0.id]?.due }, weight: { facts[$0.id]?.effectiveWeight ?? 0 }, date: \.date)
    }

    var body: some View {
        let calendar = agent.calendar
        let now = agent.clock()
        let since =
            week ? now.addingTimeInterval(-Double(DoppSortedNotice.days) * 86_400) : calendar.startOfDay(for: now)
        let memory = agent.auto.memory
        let scoped = agent.auto.visibleSorted(at: now, calendar: calendar).filter { $0.date >= since }
        let (state, alarms) = agent.auto.scheduled(agent.reminders.time)
        let entries = Dictionary(state.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let open: (String) -> Bool = { alarms[$0] != nil }
        let mine = Self.ordered(
            scoped.filter { $0.findsMe(in: memory) }, entries: entries, memory: memory, now: now, open: open)
        let mineHigh = mine.contains {
            DoppLevel.of($0.facts(entry: $0.entry.flatMap { entries[$0] }, memory: memory, open: open), now: now)
                == .high
        }
        let groups = Self.grouped(
            scoped.filter { !$0.findsMe(in: memory) }, entries: entries, memory: memory, now: now, open: open)
        let blank = groups.isEmpty && mine.isEmpty
        let offers = offered || (blank && !settings.enabled)
        return VStack(spacing: 0) {
            if blank {
                Form {
                    readingSection(offers)
                    Section { Text(L10n.render("알림이 오면 여기에 종류별로 모여요.")).foregroundStyle(.secondary) }
                }.formStyle(.grouped)
            } else {
                let folded = groups.filter { $0.0.folded }
                Form {
                    readingSection(offers)
                    if !mine.isEmpty {
                        Section {
                            ForEach(showMine ? mine : Array(mine.prefix(Self.shown))) { r in
                                row(r, entry: r.entry.flatMap { entries[$0] }, now: now)
                            }
                            if mine.count > Self.shown && !showMine {
                                Button(L10n.render("모두 보기")) { showMine = true }.buttonStyle(RelayActionButtonStyle())
                            }
                        } header: {
                            Text(verbatim: L10n.render("나를 찾는 것") + " " + String(mine.count))
                                .foregroundStyle(mineHigh ? AnyShapeStyle(DoppColors.high) : AnyShapeStyle(.secondary))
                        }
                    }
                    ForEach(groups.map(\.0).filter { !$0.folded }, id: \.self) { group in
                        let records = groups.first { $0.0 == group }?.1 ?? []
                        Section {
                            list(group, records, entries: entries, now: now)
                        } header: {
                            Text(verbatim: group.title + " " + String(records.count))
                        }
                    }
                    if !folded.isEmpty {
                        Section {}
                        Section {
                            ForEach(folded.map(\.0), id: \.self) { group in
                                let records = folded.first { $0.0 == group }?.1 ?? []
                                foldRow(group, count: records.count)
                                if agent.opened.contains(group) { list(group, records, entries: entries, now: now) }
                            }
                        }
                    }
                }.formStyle(.grouped)
            }
        }
        .onChange(of: offers, initial: true) { _, value in if value { offered = true } }
        .sheet(item: $choosing) { choice in DoppMeetSheet(agent: agent, choice: choice, at: $meetAt) { choosing = nil }
        }
    }

    @ViewBuilder private func readingSection(_ offers: Bool) -> some View {
        if offers {
            Section { DoppAutoSwitch(settings: settings, reminders: agent.reminders, collections: collections) }
        } else if let issue = agent.readingIssue {
            Section { Text(issue).font(.callout).foregroundStyle(RelayStatusColor.warning) }
        }
    }

    private func choose(_ choice: DoppTimeChoice) {
        meetAt = choice.start(now: agent.clock())
        choosing = choice
    }

    @ViewBuilder private func list(
        _ group: DoppGroup, _ records: [DoppSortedNotice], entries: [UUID: DoppAutoEntry], now: Date
    )
        -> some View
    {
        ForEach(whole.contains(group) ? records : Array(records.prefix(Self.shown))) { r in
            row(r, entry: r.entry.flatMap { entries[$0] }, now: now)
        }
        if records.count > Self.shown && !whole.contains(group) {
            Button(L10n.render("모두 보기")) { whole.insert(group) }.buttonStyle(RelayActionButtonStyle())
        }
    }

    private func foldRow(_ group: DoppGroup, count: Int) -> some View {
        let open = agent.opened.contains(group)
        return Button {
            if open { agent.opened.remove(group) } else { agent.opened.insert(group) }
        } label: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Text(verbatim: group.title)
                Spacer()
                Text(verbatim: String(count)).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: group.title + " " + String(count)))
        .accessibilityValue(open ? L10n.render("펼침") : L10n.render("접힘"))
    }

    private func row(_ r: DoppSortedNotice, entry: DoppAutoEntry?, now: Date) -> some View {
        DoppRecordRow(
            agent: agent, record: r, entry: entry, collections: collections, accent: accent, now: now,
            onMeet: { choose(.meet($0)) }, onTime: { choose(.remind($0)) })
    }
}
