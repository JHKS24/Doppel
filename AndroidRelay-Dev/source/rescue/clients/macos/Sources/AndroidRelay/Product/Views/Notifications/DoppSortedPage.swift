import AndroidRelayCore
import SwiftUI

struct DoppSortedPage: View {
    @ObservedObject var agent: DoppAgent
    @ObservedObject var settings: DoppAutoSettings
    let collections: ProductCollections
    var accent: ProductAccentColor = .blue
    @State private var week = false
    @State private var whole: Set<DoppGroup> = []
    @State private var showMine = false
    @State private var meeting: DoppSortedNotice?
    @State private var meetAt = Date()

    static let shown = 8

    static func did(_ e: DoppAutoEntry?) -> String? {
        guard let e else { return nil }
        switch e.outcome {
        case .added: return e.undone ? nil : L10n.render("미리 알림에 넣음")
        case .moved: return L10n.render("시각을 옮김")
        case .completed: return L10n.render("완료로 바꿈")
        case .listed: return L10n.render("목록에만 둠")
        case .question: return nil
        }
    }

    static func grouped(
        _ records: [DoppSortedNotice], entries: [UUID: DoppAutoEntry] = [:], now: Date = Date(),
        open: (String) -> Bool = { _ in true }
    ) -> [(DoppGroup, [DoppSortedNotice])] {
        let by = Dictionary(grouping: records) { DoppGroup($0.kind) }
        return DoppGroup.allCases.compactMap { g in
            by[g].map { (g, ordered($0, entries: entries, now: now, open: open)) }
        }
    }

    static func ordered(
        _ records: [DoppSortedNotice], entries: [UUID: DoppAutoEntry], now: Date, open: (String) -> Bool
    )
        -> [DoppSortedNotice]
    {
        let facts = Dictionary(
            records.map { r in (r.id, r.facts(entry: r.entry.flatMap { entries[$0] }, open: open)) },
            uniquingKeysWith: { a, _ in a })
        return DoppLevel.order(
            records, now: now, level: { r in facts[r.id].map { DoppLevel.of($0, now: now) } ?? .low },
            due: { facts[$0.id]?.due }, date: \.date)
    }

    var body: some View {
        let calendar = Calendar.current
        let now = agent.clock()
        let since =
            week ? now.addingTimeInterval(-Double(DoppSortedNotice.days) * 86_400) : calendar.startOfDay(for: now)
        let scoped = agent.auto.sorted.filter { $0.date >= since }
        let entries = Dictionary(agent.auto.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let store = agent.reminders
        let open: (String) -> Bool = { store.status($0) == .open }
        let mine = Self.ordered(scoped.filter(\.findsMe), entries: entries, now: now, open: open)
        let mineHigh = mine.contains {
            DoppLevel.of($0.facts(entry: $0.entry.flatMap { entries[$0] }, open: open), now: now) == .high
        }
        let groups = Self.grouped(scoped.filter { !$0.findsMe }, entries: entries, now: now, open: open)
        return VStack(spacing: 0) {
            HStack {
                Picker(L10n.render("기간"), selection: $week) {
                    Text(L10n.render("오늘")).tag(false)
                    Text(L10n.render("지난 7일")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
            }.padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            if groups.isEmpty && mine.isEmpty {
                Form {
                    if !settings.enabled { Section { DoppAutoSwitch(settings: settings, reminders: agent.reminders) } }
                    Section { Text(L10n.render("알림이 오면 여기에 종류별로 모여요.")).foregroundStyle(.secondary) }
                }.formStyle(.grouped)
            } else {
                let folded = groups.filter { $0.0.folded }
                Form {
                    if !mine.isEmpty {
                        Section {
                            ForEach(showMine ? mine : Array(mine.prefix(Self.shown))) { r in
                                row(r, entry: r.entry.flatMap { entries[$0] }, now: now)
                            }
                            if mine.count > Self.shown && !showMine {
                                Button(L10n.render("모두 보기")) { showMine = true }.buttonStyle(.borderless)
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
        .sheet(item: $meeting) { r in DoppMeetSheet(agent: agent, record: r, at: $meetAt) { meeting = nil } }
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
            Button(L10n.render("모두 보기")) { whole.insert(group) }.buttonStyle(.borderless)
        }
    }

    private func foldRow(_ group: DoppGroup, count: Int) -> some View {
        let open = agent.opened.contains(group)
        return Button {
            if open { agent.opened.remove(group) } else { agent.opened.insert(group) }
        } label: {
            HStack(spacing: 8) {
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
            onMeet: { record in
                meetAt = record.relatedDue ?? now
                meeting = record
            })
    }
}
